--!strict
--!optimize 2

--[=[
	LZ4: pure-Luau LZ4 block compressor and decompressor.

	Compress / Decompress use a 4-byte little-endian uncompressed-size header
	followed by a standard LZ4 block so Decompress needs only the compressed
	buffer. CompressBlock / DecompressBlock operate on raw headerless LZ4 blocks
	for external interoperability.

	The 16 KB hash table (4,096 u32 slots) is allocated lazily on first
	compression and released by ClearCaches. Hashing stays purely in the uint32
	domain with single-instruction ARM64 masks (0x3FFC). Short literal runs are
	moved as one 8-byte word: MF_LIMIT and LAST_LITERALS leave 8 more bytes in
	both buffers after any run that has a match.

	Return type: { Compress, Decompress, CompressBlock, DecompressBlock, MaxCompressedSize, ClearCaches }
	Example usage:
		local Compressed = LZ4.Compress(PayloadBuffer)
		local Restored = LZ4.Decompress(Compressed)
--]=]

local Lazy = require("../Lazy")

local HASH_SLOTS = 4096
local HASH_BYTES = HASH_SLOTS * 4
local HASH_MASK = 0x3FFC
local MIN_MATCH = 4
local LAST_LITERALS = 5
local MF_LIMIT = 12
local MAX_DISTANCE = 65535
local MAX_CACHED_OUT = 65536
local DEFAULT_MAX_DECOMPRESS = 64 * 1024 * 1024

local CachedHashTable: buffer? = nil
local CachedOutScratch: buffer? = nil

local function GetHashTable(): buffer
	local Table = CachedHashTable
	if Table then
		buffer.fill(Table, 0, 0)
		return Table
	end
	local Built = buffer.create(HASH_BYTES)
	CachedHashTable = Built
	return Built
end

local function GetOutScratch(Size: number): buffer
	local Scratch = CachedOutScratch
	if Scratch and buffer.len(Scratch) >= Size then
		return Scratch
	end
	local Built = buffer.create(Size)
	if Size <= MAX_CACHED_OUT then
		CachedOutScratch = Built
	end
	return Built
end

local function MaxCompressedSize(InputLength: number): number
	if InputLength < 0 then
		return 0
	end
	return InputLength + math.floor(InputLength / 255) + 16
end

@native
local function CopyShort(Dst: buffer, DstOff: number, Src: buffer, SrcOff: number, Len: number): ()
	if Len >= 64 then
		buffer.copy(Dst, DstOff, Src, SrcOff, Len)
		return
	end
	local Offset = 0
	local Stop8 = Len - 8
	while Offset <= Stop8 do
		buffer.writef64(Dst, DstOff + Offset, buffer.readf64(Src, SrcOff + Offset))
		Offset += 8
	end
	if Offset <= Len - 4 then
		buffer.writeu32(Dst, DstOff + Offset, buffer.readu32(Src, SrcOff + Offset))
		Offset += 4
	end
	while Offset < Len do
		buffer.writeu8(Dst, DstOff + Offset, buffer.readu8(Src, SrcOff + Offset))
		Offset += 1
	end
end

@native
local function CompressBlockCore(
	Src: buffer,
	SrcLen: number,
	Dst: buffer,
	DstStart: number,
	HashTable: buffer
): number
	local OutPos = DstStart

	if SrcLen < MF_LIMIT then
		local LitLen = SrcLen
		if LitLen >= 15 then
			buffer.writeu8(Dst, OutPos, 0xF0)
			OutPos += 1
			local Rem = LitLen - 15
			while Rem >= 255 do
				buffer.writeu8(Dst, OutPos, 255)
				OutPos += 1
				Rem -= 255
			end
			buffer.writeu8(Dst, OutPos, Rem)
			OutPos += 1
		else
			buffer.writeu8(Dst, OutPos, bit32.lshift(LitLen, 4))
			OutPos += 1
		end
		if LitLen > 0 then
			CopyShort(Dst, OutPos, Src, 0, LitLen)
			OutPos += LitLen
		end
		return OutPos
	end

	local Anchor = 0
	local Ip = 1
	local MfLimit = SrcLen - MF_LIMIT
	local MatchLimit = SrcLen - LAST_LITERALS

	do
		local W0 = buffer.readu32(Src, 0)
		local H0 = bit32.bxor(W0, bit32.rshift(W0, 16))
		H0 = bit32.bxor(H0, bit32.lrotate(H0, 9))
		buffer.writeu32(HashTable, bit32.band(bit32.rshift(H0, 10), HASH_MASK), 1)
	end

	while Ip <= MfLimit do
		local SearchStep = 64
		local Ref = -1

		while true do
			local W = buffer.readu32(Src, Ip)
			local H = bit32.bxor(W, bit32.rshift(W, 16))
			H = bit32.bxor(H, bit32.lrotate(H, 9))
			local Slot = bit32.band(bit32.rshift(H, 10), HASH_MASK)
			local Candidate = buffer.readu32(HashTable, Slot) - 1
			buffer.writeu32(HashTable, Slot, Ip + 1)

			if Candidate >= 0 and Ip - Candidate <= MAX_DISTANCE and buffer.readu32(Src, Candidate) == W then
				Ref = Candidate
				break
			end

			local Step = bit32.rshift(SearchStep, 6)
			SearchStep += 1
			Ip += Step
			if Ip > MfLimit then
				break
			end
		end

		if Ref < 0 then
			break
		end

		while Ip > Anchor and Ref > 0 and buffer.readu8(Src, Ip - 1) == buffer.readu8(Src, Ref - 1) do
			Ip -= 1
			Ref -= 1
		end

		local LitLen = Ip - Anchor
		local TokenPos = OutPos
		OutPos += 1
		local Token = bit32.lshift(math.min(LitLen, 15), 4)

		if LitLen >= 15 then
			local Rem = LitLen - 15
			while Rem >= 255 do
				buffer.writeu8(Dst, OutPos, 255)
				OutPos += 1
				Rem -= 255
			end
			buffer.writeu8(Dst, OutPos, Rem)
			OutPos += 1
		end

		if LitLen <= 8 then
			buffer.writef64(Dst, OutPos, buffer.readf64(Src, Anchor))
		else
			CopyShort(Dst, OutPos, Src, Anchor, LitLen)
		end
		OutPos += LitLen

		buffer.writeu16(Dst, OutPos, Ip - Ref)
		OutPos += 2

		local MatchStart = Ip
		Ip += MIN_MATCH
		Ref += MIN_MATCH

		local FastLimit = MatchLimit - 4
		while Ip <= FastLimit do
			local Diff = bit32.bxor(buffer.readu32(Src, Ip), buffer.readu32(Src, Ref))
			if Diff ~= 0 then
				Ip += bit32.rshift(bit32.countrz(Diff), 3)
				break
			end
			Ip += 4
			Ref += 4
		end
		if Ip > FastLimit then
			while Ip < MatchLimit and buffer.readu8(Src, Ip) == buffer.readu8(Src, Ref) do
				Ip += 1
				Ref += 1
			end
		end

		local MatchLen = (Ip - MatchStart) - MIN_MATCH
		if MatchLen >= 15 then
			buffer.writeu8(Dst, TokenPos, Token + 15)
			local Rem = MatchLen - 15
			while Rem >= 255 do
				buffer.writeu8(Dst, OutPos, 255)
				OutPos += 1
				Rem -= 255
			end
			buffer.writeu8(Dst, OutPos, Rem)
			OutPos += 1
		else
			buffer.writeu8(Dst, TokenPos, Token + MatchLen)
		end

		Anchor = Ip
		if Ip > MfLimit then
			break
		end

		do
			local PrevPos = Ip - 2
			local Wp = buffer.readu32(Src, PrevPos)
			local Hp = bit32.bxor(Wp, bit32.rshift(Wp, 16))
			Hp = bit32.bxor(Hp, bit32.lrotate(Hp, 9))
			buffer.writeu32(HashTable, bit32.band(bit32.rshift(Hp, 10), HASH_MASK), PrevPos + 1)
		end
	end

	local LastLit = SrcLen - Anchor
	if LastLit >= 15 then
		buffer.writeu8(Dst, OutPos, 0xF0)
		OutPos += 1
		local Rem = LastLit - 15
		while Rem >= 255 do
			buffer.writeu8(Dst, OutPos, 255)
			OutPos += 1
			Rem -= 255
		end
		buffer.writeu8(Dst, OutPos, Rem)
		OutPos += 1
	else
		buffer.writeu8(Dst, OutPos, bit32.lshift(LastLit, 4))
		OutPos += 1
	end

	if LastLit > 0 then
		CopyShort(Dst, OutPos, Src, Anchor, LastLit)
		OutPos += LastLit
	end

	return OutPos
end

@native
local function DecompressBlockCore(
	Src: buffer,
	SrcStart: number,
	SrcEnd: number,
	Dst: buffer,
	DstLen: number
): number
	local Ip = SrcStart
	local Op = 0

	while Ip < SrcEnd do
		local Token = buffer.readu8(Src, Ip)
		Ip += 1

		local LitLen = bit32.rshift(Token, 4)
		if LitLen == 15 then
			while true do
				if Ip >= SrcEnd then
					return -1
				end
				local Extra = buffer.readu8(Src, Ip)
				Ip += 1
				LitLen += Extra
				if Extra ~= 255 then
					break
				end
			end
		end

		if LitLen <= 8 and Ip + 8 <= SrcEnd and Op + 8 <= DstLen then
			buffer.writef64(Dst, Op, buffer.readf64(Src, Ip))
		elseif Ip + LitLen > SrcEnd or Op + LitLen > DstLen then
			return -1
		elseif LitLen > 0 then
			CopyShort(Dst, Op, Src, Ip, LitLen)
		end
		Ip += LitLen
		Op += LitLen

		if Ip + 2 > SrcEnd then
			return if Ip >= SrcEnd then Op else -1
		end
		local Offset = buffer.readu16(Src, Ip)
		Ip += 2
		if Offset == 0 or Offset > Op then
			return -1
		end

		local MatchLen = bit32.band(Token, 0x0F) + MIN_MATCH
		if MatchLen == 19 then
			while true do
				if Ip >= SrcEnd then
					return -1
				end
				local Extra = buffer.readu8(Src, Ip)
				Ip += 1
				MatchLen += Extra
				if Extra ~= 255 then
					break
				end
			end
		end

		local MatchPos = Op - Offset
		if Offset >= 8 and MatchLen <= 16 and Op + 16 <= DstLen then
			buffer.writef64(Dst, Op, buffer.readf64(Dst, MatchPos))
			buffer.writef64(Dst, Op + 8, buffer.readf64(Dst, MatchPos + 8))
			Op += MatchLen
		elseif Offset >= 8 and MatchLen <= 32 and Op + 32 <= DstLen then
			buffer.writef64(Dst, Op, buffer.readf64(Dst, MatchPos))
			buffer.writef64(Dst, Op + 8, buffer.readf64(Dst, MatchPos + 8))
			buffer.writef64(Dst, Op + 16, buffer.readf64(Dst, MatchPos + 16))
			buffer.writef64(Dst, Op + 24, buffer.readf64(Dst, MatchPos + 24))
			Op += MatchLen
		elseif Op + MatchLen > DstLen then
			return -1
		elseif Offset >= MatchLen then
			CopyShort(Dst, Op, Dst, MatchPos, MatchLen)
			Op += MatchLen
		elseif Offset == 1 then
			buffer.fill(Dst, Op, buffer.readu8(Dst, MatchPos), MatchLen)
			Op += MatchLen
		else
			local Remaining = MatchLen
			local CopyStart = MatchPos
			local Dist = Offset
			while Dist < 8 and Remaining >= Dist do
				for K = 0, Dist - 1 do
					buffer.writeu8(Dst, Op + K, buffer.readu8(Dst, CopyStart + K))
				end
				Op += Dist
				Remaining -= Dist
				Dist *= 2
			end
			while Remaining >= 8 do
				buffer.writef64(Dst, Op, buffer.readf64(Dst, CopyStart))
				Op += 8
				CopyStart += 8
				Remaining -= 8
			end
			for K = 0, Remaining - 1 do
				buffer.writeu8(Dst, Op + K, buffer.readu8(Dst, CopyStart + K))
			end
			Op += Remaining
		end
	end

	return Op
end

local function ToBuffer(Input: buffer | string): buffer
	if typeof(Input) == "buffer" then
		return Input
	end
	if type(Input) == "string" then
		return buffer.fromstring(Input)
	end
	error(`LZ4 expected a buffer or string, got {typeof(Input)}`, 3)
end

local function CompressBlock(Input: buffer | string): buffer
	local Src = ToBuffer(Input)
	local SrcLen = buffer.len(Src)
	local MaxOut = MaxCompressedSize(SrcLen)
	local Scratch = GetOutScratch(MaxOut)
	local Written = CompressBlockCore(Src, SrcLen, Scratch, 0, GetHashTable())
	local Result = buffer.create(Written)
	if Written > 0 then
		buffer.copy(Result, 0, Scratch, 0, Written)
	end
	return Result
end

local function DecompressBlock(Input: buffer, UncompressedSize: number): buffer
	if typeof(Input) ~= "buffer" then
		error(`LZ4.DecompressBlock expected a buffer, got {typeof(Input)}`, 2)
	end
	if type(UncompressedSize) ~= "number" or UncompressedSize ~= UncompressedSize or UncompressedSize < 0 or UncompressedSize == math.huge then
		error(`LZ4.DecompressBlock expected a non-negative size, got {UncompressedSize}`, 2)
	end

	local Size = math.floor(UncompressedSize)
	local Output = buffer.create(Size)
	if Size == 0 then
		return Output
	end

	local Written = DecompressBlockCore(Input, 0, buffer.len(Input), Output, Size)
	if Written ~= Size then
		error(`LZ4.DecompressBlock failed: corrupt block or size mismatch (expected {Size}, got {Written})`, 2)
	end
	return Output
end

local function Compress(Input: buffer | string): buffer
	local Src = ToBuffer(Input)
	local SrcLen = buffer.len(Src)
	local MaxOut = MaxCompressedSize(SrcLen) + 4
	local Scratch = GetOutScratch(MaxOut)
	buffer.writeu32(Scratch, 0, SrcLen)
	local Written = CompressBlockCore(Src, SrcLen, Scratch, 4, GetHashTable())
	local Result = buffer.create(Written)
	buffer.copy(Result, 0, Scratch, 0, Written)
	return Result
end

local function Decompress(Input: buffer, MaxOutputSize: number?): buffer
	if typeof(Input) ~= "buffer" then
		error(`LZ4.Decompress expected a buffer, got {typeof(Input)}`, 2)
	end
	local InLen = buffer.len(Input)
	if InLen < 4 then
		error("LZ4.Decompress input truncated (missing 4-byte length header)", 2)
	end

	local UncompressedSize = buffer.readu32(Input, 0)
	local MaxAllowed = DEFAULT_MAX_DECOMPRESS
	if MaxOutputSize ~= nil then
		if type(MaxOutputSize) ~= "number" or MaxOutputSize ~= MaxOutputSize or MaxOutputSize < 0 then
			error(`LZ4.Decompress expected a non-negative MaxOutputSize, got {MaxOutputSize}`, 2)
		end
		MaxAllowed = MaxOutputSize
	end
	if UncompressedSize > MaxAllowed then
		error(`LZ4.Decompress size {UncompressedSize} exceeds MaxOutputSize ({MaxAllowed})`, 2)
	end

	local Output = buffer.create(UncompressedSize)
	if UncompressedSize == 0 then
		return Output
	end

	local Written = DecompressBlockCore(Input, 4, InLen, Output, UncompressedSize)
	if Written ~= UncompressedSize then
		error(`LZ4.Decompress failed: corrupt stream (expected {UncompressedSize}, got {Written})`, 2)
	end
	return Output
end

local function ClearCaches(): ()
	CachedHashTable = nil
	CachedOutScratch = nil
end

Lazy.RegisterCacheCleaner(ClearCaches)

return table.freeze({
	Compress = Compress,
	Decompress = Decompress,
	CompressBlock = CompressBlock,
	DecompressBlock = DecompressBlock,
	MaxCompressedSize = MaxCompressedSize,
	ClearCaches = ClearCaches,
})
