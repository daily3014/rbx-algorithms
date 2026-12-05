--!strict
--!optimize 2

--[=[
	CRC32: ISO-HDLC / IEEE 802.3 CRC-32 checksum (polynomial 0xEDB88320).

	Uses slicing-by-16 across four 4 KB tables built lazily on first call so
	requiring the module allocates nothing. Each 4 KB buffer holds four slices at
	offsets 0x000, 0x400, 0x800, 0xC00 (all single-instruction immediates on
	both x64 and ARM64), with ascending input offsets to avoid negative offset
	materialization on ARM64.

	Return type: (Message: buffer | string) -> number
	Example usage:
		local Hash = CRC32(buffer.fromstring("Hello World"))
--]=]

local Lazy = require("../Lazy")

local STRING_SCRATCH_SIZE = 512

local StringScratch = buffer.create(STRING_SCRATCH_SIZE)

local Table03: buffer? = nil
local Table47: buffer? = nil
local Table8B: buffer? = nil
local TableCF: buffer? = nil

local function InvalidInputError(Message: unknown): string
	return `CRC32 expected a buffer or string, got {typeof(Message)}`
end

@native
local function BuildTables(): (buffer, buffer, buffer, buffer)
	local S03 = buffer.create(4096)
	local S47 = buffer.create(4096)
	local S8B = buffer.create(4096)
	local SCF = buffer.create(4096)

	for Index = 0, 255 do
		local CRC = Index
		for _ = 1, 8 do
			if bit32.band(CRC, 1) == 1 then
				CRC = bit32.bxor(bit32.rshift(CRC, 1), 0xEDB88320)
			else
				CRC = bit32.rshift(CRC, 1)
			end
		end
		buffer.writeu32(S03, bit32.lshift(Index, 2), CRC)
	end

	for Index = 0, 255 do
		local Off = bit32.lshift(Index, 2)
		local C = buffer.readu32(S03, Off)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S03, bit32.bor(Off, 0x400), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S03, bit32.bor(Off, 0x800), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S03, bit32.bor(Off, 0xC00), C)

		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S47, Off, C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S47, bit32.bor(Off, 0x400), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S47, bit32.bor(Off, 0x800), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S47, bit32.bor(Off, 0xC00), C)

		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S8B, Off, C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S8B, bit32.bor(Off, 0x400), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S8B, bit32.bor(Off, 0x800), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(S8B, bit32.bor(Off, 0xC00), C)

		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(SCF, Off, C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(SCF, bit32.bor(Off, 0x400), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(SCF, bit32.bor(Off, 0x800), C)
		C = bit32.bxor(buffer.readu32(S03, bit32.band(bit32.lshift(C, 2), 0x3FC)), bit32.rshift(C, 8))
		buffer.writeu32(SCF, bit32.bor(Off, 0xC00), C)
	end

	Table03 = S03
	Table47 = S47
	Table8B = S8B
	TableCF = SCF
	return S03, S47, S8B, SCF
end

@native
local function ComputeCRC32(
	Data: buffer,
	Length: number,
	S03: buffer,
	S47: buffer,
	S8B: buffer,
	SCF: buffer
): number
	local CRC = 0xFFFFFFFF
	local Offset = 0
	local Stop32 = Length - 32

	while Offset <= Stop32 do
		local Acc = CRC
		do
			local W0 = bit32.bxor(Acc, buffer.readu32(Data, Offset))
			local AB = bit32.bxor(
				buffer.readu32(SCF, bit32.bor(bit32.band(bit32.lshift(W0, 2), 0x3FC), 0xC00)),
				buffer.readu32(SCF, bit32.bor(bit32.band(bit32.rshift(W0, 6), 0x3FC), 0x800)),
				buffer.readu32(SCF, bit32.bor(bit32.band(bit32.rshift(W0, 14), 0x3FC), 0x400)),
				buffer.readu32(SCF, bit32.band(bit32.rshift(W0, 22), 0x3FC))
			)
			local W1 = buffer.readu32(Data, Offset + 4)
			AB = bit32.bxor(
				AB,
				buffer.readu32(S8B, bit32.bor(bit32.band(bit32.lshift(W1, 2), 0x3FC), 0xC00)),
				buffer.readu32(S8B, bit32.bor(bit32.band(bit32.rshift(W1, 6), 0x3FC), 0x800)),
				buffer.readu32(S8B, bit32.bor(bit32.band(bit32.rshift(W1, 14), 0x3FC), 0x400)),
				buffer.readu32(S8B, bit32.band(bit32.rshift(W1, 22), 0x3FC))
			)
			local W2 = buffer.readu32(Data, Offset + 8)
			local CD = bit32.bxor(
				buffer.readu32(S47, bit32.bor(bit32.band(bit32.lshift(W2, 2), 0x3FC), 0xC00)),
				buffer.readu32(S47, bit32.bor(bit32.band(bit32.rshift(W2, 6), 0x3FC), 0x800)),
				buffer.readu32(S47, bit32.bor(bit32.band(bit32.rshift(W2, 14), 0x3FC), 0x400)),
				buffer.readu32(S47, bit32.band(bit32.rshift(W2, 22), 0x3FC))
			)
			local W3 = buffer.readu32(Data, Offset + 12)
			CD = bit32.bxor(
				CD,
				buffer.readu32(S03, bit32.bor(bit32.band(bit32.lshift(W3, 2), 0x3FC), 0xC00)),
				buffer.readu32(S03, bit32.bor(bit32.band(bit32.rshift(W3, 6), 0x3FC), 0x800)),
				buffer.readu32(S03, bit32.bor(bit32.band(bit32.rshift(W3, 14), 0x3FC), 0x400)),
				buffer.readu32(S03, bit32.band(bit32.rshift(W3, 22), 0x3FC))
			)
			Acc = bit32.bxor(AB, CD)
		end
		do
			local W0 = bit32.bxor(Acc, buffer.readu32(Data, Offset + 16))
			local AB = bit32.bxor(
				buffer.readu32(SCF, bit32.bor(bit32.band(bit32.lshift(W0, 2), 0x3FC), 0xC00)),
				buffer.readu32(SCF, bit32.bor(bit32.band(bit32.rshift(W0, 6), 0x3FC), 0x800)),
				buffer.readu32(SCF, bit32.bor(bit32.band(bit32.rshift(W0, 14), 0x3FC), 0x400)),
				buffer.readu32(SCF, bit32.band(bit32.rshift(W0, 22), 0x3FC))
			)
			local W1 = buffer.readu32(Data, Offset + 20)
			AB = bit32.bxor(
				AB,
				buffer.readu32(S8B, bit32.bor(bit32.band(bit32.lshift(W1, 2), 0x3FC), 0xC00)),
				buffer.readu32(S8B, bit32.bor(bit32.band(bit32.rshift(W1, 6), 0x3FC), 0x800)),
				buffer.readu32(S8B, bit32.bor(bit32.band(bit32.rshift(W1, 14), 0x3FC), 0x400)),
				buffer.readu32(S8B, bit32.band(bit32.rshift(W1, 22), 0x3FC))
			)
			local W2 = buffer.readu32(Data, Offset + 24)
			local CD = bit32.bxor(
				buffer.readu32(S47, bit32.bor(bit32.band(bit32.lshift(W2, 2), 0x3FC), 0xC00)),
				buffer.readu32(S47, bit32.bor(bit32.band(bit32.rshift(W2, 6), 0x3FC), 0x800)),
				buffer.readu32(S47, bit32.bor(bit32.band(bit32.rshift(W2, 14), 0x3FC), 0x400)),
				buffer.readu32(S47, bit32.band(bit32.rshift(W2, 22), 0x3FC))
			)
			local W3 = buffer.readu32(Data, Offset + 28)
			CD = bit32.bxor(
				CD,
				buffer.readu32(S03, bit32.bor(bit32.band(bit32.lshift(W3, 2), 0x3FC), 0xC00)),
				buffer.readu32(S03, bit32.bor(bit32.band(bit32.rshift(W3, 6), 0x3FC), 0x800)),
				buffer.readu32(S03, bit32.bor(bit32.band(bit32.rshift(W3, 14), 0x3FC), 0x400)),
				buffer.readu32(S03, bit32.band(bit32.rshift(W3, 22), 0x3FC))
			)
			Acc = bit32.bxor(AB, CD)
		end
		CRC = Acc
		Offset += 32
	end

	local Stop8 = Length - 8
	while Offset <= Stop8 do
		local W0 = bit32.bxor(CRC, buffer.readu32(Data, Offset))
		local Hi = bit32.bxor(
			buffer.readu32(S47, bit32.bor(bit32.band(bit32.lshift(W0, 2), 0x3FC), 0xC00)),
			buffer.readu32(S47, bit32.bor(bit32.band(bit32.rshift(W0, 6), 0x3FC), 0x800)),
			buffer.readu32(S47, bit32.bor(bit32.band(bit32.rshift(W0, 14), 0x3FC), 0x400)),
			buffer.readu32(S47, bit32.band(bit32.rshift(W0, 22), 0x3FC))
		)
		local W1 = buffer.readu32(Data, Offset + 4)
		CRC = bit32.bxor(
			Hi,
			buffer.readu32(S03, bit32.bor(bit32.band(bit32.lshift(W1, 2), 0x3FC), 0xC00)),
			buffer.readu32(S03, bit32.bor(bit32.band(bit32.rshift(W1, 6), 0x3FC), 0x800)),
			buffer.readu32(S03, bit32.bor(bit32.band(bit32.rshift(W1, 14), 0x3FC), 0x400)),
			buffer.readu32(S03, bit32.band(bit32.rshift(W1, 22), 0x3FC))
		)
		Offset += 8
	end

	while Offset < Length do
		local Byte = buffer.readu8(Data, Offset)
		CRC = bit32.bxor(
			buffer.readu32(S03, bit32.band(bit32.lshift(bit32.bxor(CRC, Byte), 2), 0x3FC)),
			bit32.rshift(CRC, 8)
		)
		Offset += 1
	end

	return bit32.bxor(CRC, 0xFFFFFFFF)
end

@native
local function CRC32(Message: buffer | string): number
	local S03 = Table03
	local S47 = Table47
	local S8B = Table8B
	local SCF = TableCF
	if not S03 or not S47 or not S8B or not SCF then
		S03, S47, S8B, SCF = BuildTables()
	end
	local T03 = S03 :: buffer
	local T47 = S47 :: buffer
	local T8B = S8B :: buffer
	local TCF = SCF :: buffer

	if typeof(Message) == "buffer" then
		local Length = buffer.len(Message)
		if Length == 0 then
			return 0
		end
		return ComputeCRC32(Message, Length, T03, T47, T8B, TCF)
	end
	if type(Message) == "string" then
		local Length = string.len(Message)
		if Length == 0 then
			return 0
		end
		if Length <= STRING_SCRATCH_SIZE then
			local Scratch = StringScratch
			buffer.writestring(Scratch, 0, Message)
			return ComputeCRC32(Scratch, Length, T03, T47, T8B, TCF)
		end
		return ComputeCRC32(buffer.fromstring(Message), Length, T03, T47, T8B, TCF)
	end

	error(InvalidInputError(Message), 2)
end

Lazy.RegisterCacheCleaner(function()
	Table03 = nil
	Table47 = nil
	Table8B = nil
	TableCF = nil
end)

return CRC32
