--!strict
--!optimize 2

--[=[
	RadixSort: O(n) 8-bit 4-pass LSD radix sort over packed 32-bit buffers
	(u32, i32, f32, and index-permutation f32).

	Builds all four 256-entry histograms in a single pass across one 4 KB buffer
	(slices at 0x000, 0x400, 0x800, 0xC00: single-instruction ARM64 immediates)
	and automatically skips any byte pass whose entries all fall in one bucket.
	Reusable scratch buffers are capped at 256 KB and cleared by ClearCaches.

	Return type: { SortU32, SortI32, SortF32, SortIndicesF32, ClearCaches }
	Example usage:
		RadixSort.SortF32(DepthBuffer, Count)
--]=]

local Lazy = require("../Lazy")

local MAX_CACHED_SCRATCH = 262144
local HIST_BYTES = 4096

local CachedHist: buffer? = nil
local CachedScratch: buffer? = nil
local CachedKeyScratch: buffer? = nil

local function GetHist(): buffer
	local Hist = CachedHist
	if Hist then
		buffer.fill(Hist, 0, 0)
		return Hist
	end
	local Built = buffer.create(HIST_BYTES)
	CachedHist = Built
	return Built
end

local function GetScratch(Bytes: number): buffer
	local Scratch = CachedScratch
	if Scratch and buffer.len(Scratch) >= Bytes then
		return Scratch
	end
	local Built = buffer.create(Bytes)
	if Bytes <= MAX_CACHED_SCRATCH then
		CachedScratch = Built
	end
	return Built
end

local function GetKeyScratch(Bytes: number): buffer
	local Scratch = CachedKeyScratch
	if Scratch and buffer.len(Scratch) >= Bytes then
		return Scratch
	end
	local Built = buffer.create(Bytes)
	if Bytes <= MAX_CACHED_SCRATCH then
		CachedKeyScratch = Built
	end
	return Built
end

@native
local function PrefixSumHist(Hist: buffer, Base: number, Count: number): boolean
	local Sum = 0
	for Offset = 0, 1020, 4 do
		local Pos = bit32.bor(Offset, Base)
		local Bucket = buffer.readu32(Hist, Pos)
		if Bucket == Count then
			return true
		end
		buffer.writeu32(Hist, Pos, Sum)
		Sum += Bucket
	end
	return false
end

@native
local function RadixCoreU32(Values: buffer, Scratch: buffer, Hist: buffer, Count: number): ()
	local ByteLen = bit32.lshift(Count, 2)

	for Offset = 0, ByteLen - 4, 4 do
		local V = buffer.readu32(Values, Offset)
		local I0 = bit32.band(bit32.lshift(V, 2), 0x3FC)
		local I1 = bit32.bor(bit32.band(bit32.rshift(V, 6), 0x3FC), 0x400)
		local I2 = bit32.bor(bit32.band(bit32.rshift(V, 14), 0x3FC), 0x800)
		local I3 = bit32.bor(bit32.band(bit32.rshift(V, 22), 0x3FC), 0xC00)
		buffer.writeu32(Hist, I0, buffer.readu32(Hist, I0) + 1)
		buffer.writeu32(Hist, I1, buffer.readu32(Hist, I1) + 1)
		buffer.writeu32(Hist, I2, buffer.readu32(Hist, I2) + 1)
		buffer.writeu32(Hist, I3, buffer.readu32(Hist, I3) + 1)
	end

	local Src = Values
	local Dst = Scratch

	if not PrefixSumHist(Hist, 0x000, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local V = buffer.readu32(Src, Offset)
			local B = bit32.band(bit32.lshift(V, 2), 0x3FC)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(Dst, bit32.lshift(Pos, 2), V)
		end
		Src, Dst = Dst, Src
	end

	if not PrefixSumHist(Hist, 0x400, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local V = buffer.readu32(Src, Offset)
			local B = bit32.bor(bit32.band(bit32.rshift(V, 6), 0x3FC), 0x400)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(Dst, bit32.lshift(Pos, 2), V)
		end
		Src, Dst = Dst, Src
	end

	if not PrefixSumHist(Hist, 0x800, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local V = buffer.readu32(Src, Offset)
			local B = bit32.bor(bit32.band(bit32.rshift(V, 14), 0x3FC), 0x800)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(Dst, bit32.lshift(Pos, 2), V)
		end
		Src, Dst = Dst, Src
	end

	if not PrefixSumHist(Hist, 0xC00, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local V = buffer.readu32(Src, Offset)
			local B = bit32.bor(bit32.band(bit32.rshift(V, 22), 0x3FC), 0xC00)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(Dst, bit32.lshift(Pos, 2), V)
		end
		Src, Dst = Dst, Src
	end

	if Src ~= Values then
		buffer.copy(Values, 0, Src, 0, ByteLen)
	end
end

@native
local function FlipSignBits(Values: buffer, ByteLen: number): ()
	for Offset = 0, ByteLen - 4, 4 do
		buffer.writeu32(Values, Offset, bit32.bxor(buffer.readu32(Values, Offset), 0x80000000))
	end
end

@native
local function EncodeFloatKeys(Values: buffer, ByteLen: number): ()
	for Offset = 0, ByteLen - 4, 4 do
		local Bits = buffer.readu32(Values, Offset)
		local Mask = bit32.bor(bit32.arshift(Bits, 31), 0x80000000)
		buffer.writeu32(Values, Offset, bit32.bxor(Bits, Mask))
	end
end

@native
local function DecodeFloatKeys(Values: buffer, ByteLen: number): ()
	for Offset = 0, ByteLen - 4, 4 do
		local Bits = buffer.readu32(Values, Offset)
		local Mask = bit32.bor(bit32.arshift(bit32.bnot(Bits), 31), 0x80000000)
		buffer.writeu32(Values, Offset, bit32.bxor(Bits, Mask))
	end
end

@native
local function RadixIndicesCore(
	Keys: buffer,
	Indices: buffer,
	KeyScratch: buffer,
	IdxScratch: buffer,
	Hist: buffer,
	Count: number
): ()
	local ByteLen = bit32.lshift(Count, 2)

	for Offset = 0, ByteLen - 4, 4 do
		local Bits = buffer.readu32(Keys, Offset)
		local V = bit32.bxor(Bits, bit32.bor(bit32.arshift(Bits, 31), 0x80000000))
		buffer.writeu32(KeyScratch, Offset, V)
		local I0 = bit32.band(bit32.lshift(V, 2), 0x3FC)
		local I1 = bit32.bor(bit32.band(bit32.rshift(V, 6), 0x3FC), 0x400)
		local I2 = bit32.bor(bit32.band(bit32.rshift(V, 14), 0x3FC), 0x800)
		local I3 = bit32.bor(bit32.band(bit32.rshift(V, 22), 0x3FC), 0xC00)
		buffer.writeu32(Hist, I0, buffer.readu32(Hist, I0) + 1)
		buffer.writeu32(Hist, I1, buffer.readu32(Hist, I1) + 1)
		buffer.writeu32(Hist, I2, buffer.readu32(Hist, I2) + 1)
		buffer.writeu32(Hist, I3, buffer.readu32(Hist, I3) + 1)
	end

	local SrcIdx = Indices
	local DstIdx = IdxScratch

	if not PrefixSumHist(Hist, 0x000, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local Idx = buffer.readu32(SrcIdx, Offset)
			local V = buffer.readu32(KeyScratch, bit32.lshift(Idx, 2))
			local B = bit32.band(bit32.lshift(V, 2), 0x3FC)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(DstIdx, bit32.lshift(Pos, 2), Idx)
		end
		SrcIdx, DstIdx = DstIdx, SrcIdx
	end

	if not PrefixSumHist(Hist, 0x400, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local Idx = buffer.readu32(SrcIdx, Offset)
			local V = buffer.readu32(KeyScratch, bit32.lshift(Idx, 2))
			local B = bit32.bor(bit32.band(bit32.rshift(V, 6), 0x3FC), 0x400)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(DstIdx, bit32.lshift(Pos, 2), Idx)
		end
		SrcIdx, DstIdx = DstIdx, SrcIdx
	end

	if not PrefixSumHist(Hist, 0x800, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local Idx = buffer.readu32(SrcIdx, Offset)
			local V = buffer.readu32(KeyScratch, bit32.lshift(Idx, 2))
			local B = bit32.bor(bit32.band(bit32.rshift(V, 14), 0x3FC), 0x800)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(DstIdx, bit32.lshift(Pos, 2), Idx)
		end
		SrcIdx, DstIdx = DstIdx, SrcIdx
	end

	if not PrefixSumHist(Hist, 0xC00, Count) then
		for Offset = 0, ByteLen - 4, 4 do
			local Idx = buffer.readu32(SrcIdx, Offset)
			local V = buffer.readu32(KeyScratch, bit32.lshift(Idx, 2))
			local B = bit32.bor(bit32.band(bit32.rshift(V, 22), 0x3FC), 0xC00)
			local Pos = buffer.readu32(Hist, B)
			buffer.writeu32(Hist, B, Pos + 1)
			buffer.writeu32(DstIdx, bit32.lshift(Pos, 2), Idx)
		end
		SrcIdx, DstIdx = DstIdx, SrcIdx
	end

	if SrcIdx ~= Indices then
		buffer.copy(Indices, 0, SrcIdx, 0, ByteLen)
	end
end

local function ValidateCount(Values: buffer, Count: number?, Name: string): number
	if typeof(Values) ~= "buffer" then
		error(`RadixSort.{Name} expected a buffer, got {typeof(Values)}`, 3)
	end
	local MaxCount = bit32.rshift(buffer.len(Values), 2)
	if Count == nil then
		return MaxCount
	end
	if type(Count) ~= "number" or Count ~= Count or Count < 0 or Count == math.huge then
		error(`RadixSort.{Name} expected a non-negative Count, got {Count}`, 3)
	end
	local N = math.floor(Count)
	if N > MaxCount then
		error(`RadixSort.{Name} Count ({N}) exceeds buffer capacity ({MaxCount} elements)`, 3)
	end
	return N
end

local function SortU32(Values: buffer, Count: number?): ()
	local N = ValidateCount(Values, Count, "SortU32")
	if N <= 1 then
		return
	end
	RadixCoreU32(Values, GetScratch(bit32.lshift(N, 2)), GetHist(), N)
end

local function SortI32(Values: buffer, Count: number?): ()
	local N = ValidateCount(Values, Count, "SortI32")
	if N <= 1 then
		return
	end
	local ByteLen = bit32.lshift(N, 2)
	FlipSignBits(Values, ByteLen)
	RadixCoreU32(Values, GetScratch(ByteLen), GetHist(), N)
	FlipSignBits(Values, ByteLen)
end

local function SortF32(Values: buffer, Count: number?): ()
	local N = ValidateCount(Values, Count, "SortF32")
	if N <= 1 then
		return
	end
	local ByteLen = bit32.lshift(N, 2)
	EncodeFloatKeys(Values, ByteLen)
	RadixCoreU32(Values, GetScratch(ByteLen), GetHist(), N)
	DecodeFloatKeys(Values, ByteLen)
end

local function SortIndicesF32(Keys: buffer, Indices: buffer, Count: number): ()
	local N = ValidateCount(Keys, Count, "SortIndicesF32")
	if typeof(Indices) ~= "buffer" then
		error(`RadixSort.SortIndicesF32 expected Indices buffer, got {typeof(Indices)}`, 2)
	end
	if N > bit32.rshift(buffer.len(Indices), 2) then
		error(`RadixSort.SortIndicesF32 Count ({N}) exceeds Indices buffer capacity`, 2)
	end
	if N <= 1 then
		return
	end
	local ByteLen = bit32.lshift(N, 2)
	RadixIndicesCore(Keys, Indices, GetKeyScratch(ByteLen), GetScratch(ByteLen), GetHist(), N)
end

local function ClearCaches(): ()
	CachedHist = nil
	CachedScratch = nil
	CachedKeyScratch = nil
end

Lazy.RegisterCacheCleaner(ClearCaches)

return table.freeze({
	SortU32 = SortU32,
	SortI32 = SortI32,
	SortF32 = SortF32,
	SortIndicesF32 = SortIndicesF32,
	ClearCaches = ClearCaches,
})
