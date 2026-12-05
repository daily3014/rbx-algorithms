--!strict
--!optimize 2

--[=[
	Adler32: RFC 1950 Adler-32 checksum over a buffer or string.

	Processes 64 bytes per iteration with 2-lane SWAR integer accumulation
	(16 words = 64 bytes stays below 2^16 per lane, max 34,680) and reduces
	modulo 65521 every 262,144 bytes (well below double precision 2^53).

	Return type: (Message: buffer | string) -> number
	Example usage:
		local Hash = Adler32(buffer.fromstring("Hello World"))
--]=]

local MOD = 65521
local CHUNK_LIMIT = 262144
local STRING_SCRATCH_SIZE = 512

local StringScratch = buffer.create(STRING_SCRATCH_SIZE)

local function InvalidInputError(Message: unknown): string
	return `Adler32 expected a buffer or string, got {typeof(Message)}`
end

@native
-- Mask (0x00FF00FF) is passed as a parameter so ARM keeps it in one register instead of rebuilding it 32 times per block
local function ComputeAdler32(Data: buffer, Length: number, Mask: number): number
	if Length == 0 then
		return 1
	end

	local S1 = 1
	local S2 = 0
	local Offset = 0
	local Remaining = Length

	while Remaining > 0 do
		local Chunk = if Remaining > CHUNK_LIMIT then CHUNK_LIMIT else Remaining
		Remaining -= Chunk
		local ChunkEnd = Offset + Chunk
		local BlockEnd = ChunkEnd - 64

		while Offset <= BlockEnd do
			local W = buffer.readu32(Data, Offset)
			local PE = bit32.band(W, Mask)
			local PO = bit32.band(bit32.rshift(W, 8), Mask)
			local SE = PE
			local SO = PO

			W = buffer.readu32(Data, Offset + 4)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 8)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 12)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 16)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 20)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 24)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 28)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 32)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 36)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 40)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 44)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 48)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 52)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 56)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 60)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			local PE_Lo = bit32.band(PE, 0xFFFF)
			local PE_Hi = bit32.rshift(PE, 16)
			local PO_Lo = bit32.band(PO, 0xFFFF)
			local PO_Hi = bit32.rshift(PO, 16)
			local SE_Lo = bit32.band(SE, 0xFFFF)
			local SE_Hi = bit32.rshift(SE, 16)
			local SO_Lo = bit32.band(SO, 0xFFFF)
			local SO_Hi = bit32.rshift(SO, 16)

			local Weighted = 4 * (SE_Lo + SE_Hi + SO_Lo + SO_Hi) - (PO_Lo + 2 * PE_Hi + 3 * PO_Hi)
			S2 += S1 * 64 + Weighted
			S1 += PE_Lo + PE_Hi + PO_Lo + PO_Hi
			Offset += 64
		end

		local MediumEnd = ChunkEnd - 16
		while Offset <= MediumEnd do
			local W = buffer.readu32(Data, Offset)
			local PE = bit32.band(W, Mask)
			local PO = bit32.band(bit32.rshift(W, 8), Mask)
			local SE = PE
			local SO = PO

			W = buffer.readu32(Data, Offset + 4)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 8)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			W = buffer.readu32(Data, Offset + 12)
			PE = bit32.bor(PE + bit32.band(W, Mask), 0)
			PO = bit32.bor(PO + bit32.band(bit32.rshift(W, 8), Mask), 0)
			SE = bit32.bor(SE + PE, 0)
			SO = bit32.bor(SO + PO, 0)

			local PE_Lo = bit32.band(PE, 0xFFFF)
			local PE_Hi = bit32.rshift(PE, 16)
			local PO_Lo = bit32.band(PO, 0xFFFF)
			local PO_Hi = bit32.rshift(PO, 16)
			local SE_Lo = bit32.band(SE, 0xFFFF)
			local SE_Hi = bit32.rshift(SE, 16)
			local SO_Lo = bit32.band(SO, 0xFFFF)
			local SO_Hi = bit32.rshift(SO, 16)

			local Weighted = 4 * (SE_Lo + SE_Hi + SO_Lo + SO_Hi) - (PO_Lo + 2 * PE_Hi + 3 * PO_Hi)
			S2 += S1 * 16 + Weighted
			S1 += PE_Lo + PE_Hi + PO_Lo + PO_Hi
			Offset += 16
		end

		while Offset < ChunkEnd do
			S1 += buffer.readu8(Data, Offset)
			S2 += S1
			Offset += 1
		end

		S1 %= MOD
		S2 %= MOD
	end

	return bit32.bor(S1, bit32.lshift(S2, 16))
end

@native
local function Adler32(Message: buffer | string): number
	if typeof(Message) == "buffer" then
		return ComputeAdler32(Message, buffer.len(Message), 0x00FF00FF)
	end
	if type(Message) == "string" then
		local Length = string.len(Message)
		if Length == 0 then
			return 1
		end
		if Length <= STRING_SCRATCH_SIZE then
			local Scratch = StringScratch
			buffer.writestring(Scratch, 0, Message)
			return ComputeAdler32(Scratch, Length, 0x00FF00FF)
		end
		return ComputeAdler32(buffer.fromstring(Message), Length, 0x00FF00FF)
	end

	error(InvalidInputError(Message), 2)
end

return Adler32
