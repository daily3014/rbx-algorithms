--!strict

--[=[
	Compression tests for Compression/LZ4: roundtrip, overlap/RLE, incompressible
	data, random valid blocks checked against a slow byte-by-byte decoder, and
	corrupt, cut or too-big input failing cleanly.

	Run with: luau.exe --codegen -O2 scripts/test-runner.luau
--]=]

local Testing = require("./")
local Compression = require("../src/Compression")
local LZ4 = Compression.LZ4

local function BuffersEqual(A: buffer, B: buffer): boolean
	local Len = buffer.len(A)
	if Len ~= buffer.len(B) then
		return false
	end
	return buffer.tostring(A) == buffer.tostring(B)
end

local Generator = { State = 0x2545F491 }

local function Next(Range: number): number
	local State = Generator.State
	State = bit32.bxor(State, bit32.lshift(State, 13))
	State = bit32.bxor(State, bit32.rshift(State, 17))
	State = bit32.bxor(State, bit32.lshift(State, 5))
	Generator.State = State
	return State % Range
end

local function MixedText(Size: number): buffer
	local Words = { "Heartbeat", "Render", "Script_", "::Commit", "frame", "TS::JobStep", " ", "\0\0\0\0" }
	local Out = buffer.create(Size + 64)
	local At = 0
	while At < Size do
		local Choice = Next(3)
		if Choice == 0 then
			local Word = Words[Next(#Words) + 1]
			buffer.writestring(Out, At, Word)
			At += string.len(Word)
		elseif Choice == 1 and At > 2000 then
			local Length = 8 + Next(53)
			buffer.copy(Out, At, Out, At - 8 - Next(1990), Length)
			At += Length
		else
			local Period = 4 + Next(4)
			for Index = 0, Period - 1 do
				buffer.writeu8(Out, At + Index, Next(256))
			end
			local Length = Period * (2 + Next(6))
			for Index = Period, Length - 1 do
				buffer.writeu8(Out, At + Index, buffer.readu8(Out, At + Index - Period))
			end
			At += Length
		end
	end
	local Exact = buffer.create(Size)
	buffer.copy(Exact, 0, Out, 0, Size)
	return Exact
end

local function ReadExtraLength(Block: buffer, At: number, Length: number): (number, number)
	local Cursor = At
	local Total = Length
	repeat
		local Extra = buffer.readu8(Block, Cursor)
		Cursor += 1
		Total += Extra
	until Extra ~= 255
	return Total, Cursor
end

local function SlowDecode(Block: buffer, Size: number): buffer
	local Output = buffer.create(Size)
	local BlockLength = buffer.len(Block)
	local At = 0
	local Out = 0
	while At < BlockLength do
		local Token = buffer.readu8(Block, At)
		At += 1

		local Literals = bit32.rshift(Token, 4)
		if Literals == 15 then
			Literals, At = ReadExtraLength(Block, At, Literals)
		end
		for _ = 1, Literals do
			buffer.writeu8(Output, Out, buffer.readu8(Block, At))
			Out += 1
			At += 1
		end
		if At == BlockLength then
			break
		end

		local Distance = buffer.readu16(Block, At)
		At += 2
		local Length = bit32.band(Token, 15) + 4
		if Length == 19 then
			Length, At = ReadExtraLength(Block, At, Length)
		end
		for _ = 1, Length do
			buffer.writeu8(Output, Out, buffer.readu8(Output, Out - Distance))
			Out += 1
		end
	end
	return Output
end

local function WriteExtraLength(Block: buffer, At: number, Remaining: number): number
	local Cursor = At
	local Left = Remaining
	while Left >= 255 do
		buffer.writeu8(Block, Cursor, 255)
		Cursor += 1
		Left -= 255
	end
	buffer.writeu8(Block, Cursor, Left)
	return Cursor + 1
end

local function RandomBlock(Sequences: number): (buffer, number)
	local Block = buffer.create(Sequences * 320 + 64)
	local At = 0
	local Out = 0
	for Sequence = 1, Sequences + 1 do
		local Literals = if Next(4) == 0 then Next(300) else Next(17)
		if Out == 0 then
			Literals = math.max(Literals, 1)
		end
		local Length = if Next(3) == 0 then 4 + Next(300) else 4 + Next(29)
		local IsLast = Sequence > Sequences
		local MatchCode = if IsLast then 0 else math.min(Length - 4, 15)

		buffer.writeu8(Block, At, math.min(Literals, 15) * 16 + MatchCode)
		At += 1
		if Literals >= 15 then
			At = WriteExtraLength(Block, At, Literals - 15)
		end
		for _ = 1, Literals do
			buffer.writeu8(Block, At, Next(256))
			At += 1
		end
		Out += Literals
		if IsLast then
			break
		end

		buffer.writeu16(Block, At, 1 + Next(math.min(Out, 70)))
		At += 2
		if Length - 4 >= 15 then
			At = WriteExtraLength(Block, At, Length - 19)
		end
		Out += Length
	end

	local Exact = buffer.create(At)
	buffer.copy(Exact, 0, Block, 0, At)
	return Exact, Out
end

local function FailsCleanly(Block: buffer, Size: number): boolean
	local Ok, Problem = pcall(LZ4.DecompressBlock, Block, Size)
	return not Ok and string.find(tostring(Problem), "LZ4.DecompressBlock failed", 1, true) ~= nil
end

Testing.Describe("LZ4", function()
	Testing.Test("Empty and small inputs (0..32 bytes)", function()
		for Len = 0, 32 do
			local Raw = buffer.create(Len)
			for Index = 0, Len - 1 do
				buffer.writeu8(Raw, Index, (Index * 37 + 11) % 256)
			end
			local Compressed = LZ4.Compress(Raw)
			local Restored = LZ4.Decompress(Compressed)
			Testing.Expect(BuffersEqual(Raw, Restored)).ToBe(true)

			local Block = LZ4.CompressBlock(Raw)
			local RestoredBlock = LZ4.DecompressBlock(Block, Len)
			Testing.Expect(BuffersEqual(Raw, RestoredBlock)).ToBe(true)
		end
	end)

	Testing.Test("Accepts string inputs to Compress and CompressBlock", function()
		local Text = string.rep("Hello, LZ4 compression in Luau! ", 64)
		local Compressed = LZ4.Compress(Text)
		Testing.Expect(buffer.len(Compressed)).ToBeLessThan(string.len(Text))
		Testing.Expect(buffer.tostring(LZ4.Decompress(Compressed))).ToBe(Text)

		local Block = LZ4.CompressBlock(Text)
		Testing.Expect(buffer.tostring(LZ4.DecompressBlock(Block, string.len(Text)))).ToBe(Text)
	end)

	Testing.Test("Overlapping match distances (RLE offset=1 and periods 2, 3, 4, 5, 7)", function()
		local Patterns = {
			string.rep("A", 10000),
			string.rep("AB", 5000),
			string.rep("ABC", 4000),
			string.rep("ABCD", 3000),
			string.rep("ABCDE", 2500),
			string.rep("1234567", 2000),
		}
		for _, Pattern in Patterns do
			local Compressed = LZ4.Compress(Pattern)
			Testing.Expect(buffer.len(Compressed)).ToBeLessThan(math.floor(string.len(Pattern) / 20))
			Testing.Expect(buffer.tostring(LZ4.Decompress(Compressed))).ToBe(Pattern)
		end
	end)

	Testing.Test("Short, medium and overlapping matches decode exactly", function()
		local Text = MixedText(100000)
		local Block = LZ4.CompressBlock(Text)
		Testing.Expect(buffer.len(Block)).ToBeLessThan(80000)
		Testing.Expect(BuffersEqual(LZ4.DecompressBlock(Block, 100000), Text)).ToBe(true)

		for _ = 1, 200 do
			local Random, Size = RandomBlock(40)
			Testing.Expect(BuffersEqual(LZ4.DecompressBlock(Random, Size), SlowDecode(Random, Size))).ToBe(true)
		end
	end)

	Testing.Test("Too little room or a cut block fails cleanly, never out of bounds", function()
		local Text = MixedText(6000)
		local Block = LZ4.CompressBlock(Text)
		for Short = 1, 64 do
			Testing.Expect(FailsCleanly(Block, 6000 - Short)).ToBe(true)
		end
		for Cut = 1, buffer.len(Block) - 1 do
			local Part = buffer.create(Cut)
			buffer.copy(Part, 0, Block, 0, Cut)
			Testing.Expect(FailsCleanly(Part, 6000)).ToBe(true)
		end
		Testing.Expect(FailsCleanly(buffer.fromstring("\x10A\x01"), 1)).ToBe(true)
	end)

	Testing.Test("Long literal runs (>255 and >1000 bytes) and incompressible random data", function()
		local Len = 65536
		local Rand = buffer.create(Len)
		local State = 0x12345678
		for Index = 0, Len - 1 do
			State = bit32.bxor(State, bit32.lshift(State, 13))
			State = bit32.bxor(State, bit32.rshift(State, 17))
			State = bit32.bxor(State, bit32.lshift(State, 5))
			buffer.writeu8(Rand, Index, bit32.band(State, 0xFF))
		end
		local Compressed = LZ4.Compress(Rand)
		Testing.Expect(buffer.len(Compressed)).ToBeLessThanOrEqual(LZ4.MaxCompressedSize(Len) + 4)
		local Restored = LZ4.Decompress(Compressed)
		Testing.Expect(BuffersEqual(Rand, Restored)).ToBe(true)
	end)

	Testing.Test("Structured payload with matches beyond 64KB window", function()
		local Chunks: { string } = {}
		for Index = 1, 2000 do
			Chunks[Index] = `\{\"id\":{Index},\"name\":\"User_{Index % 32}\",\"active\":true,\"score\":{Index * 17}\},`
		end
		local Payload = table.concat(Chunks)
		Testing.Expect(string.len(Payload)).ToBeGreaterThan(80000)

		local Compressed = LZ4.Compress(Payload)
		Testing.Expect(buffer.len(Compressed)).ToBeLessThan(math.floor(string.len(Payload) / 3))
		Testing.Expect(buffer.tostring(LZ4.Decompress(Compressed))).ToBe(Payload)
	end)

	Testing.Test("MaxOutputSize guard and corrupt/truncated stream rejection", function()
		local Compressed = LZ4.Compress(string.rep("X", 4096))
		Testing.Expect(function()
			LZ4.Decompress(Compressed, 1024)
		end).ToThrow()

		Testing.Expect(function()
			LZ4.Decompress(buffer.create(3))
		end).ToThrow()

		local Truncated = buffer.create(6)
		buffer.copy(Truncated, 0, Compressed, 0, 6)
		Testing.Expect(function()
			LZ4.Decompress(Truncated)
		end).ToThrow()

		local BadOffset = buffer.create(9)
		buffer.writeu32(BadOffset, 0, 16)
		buffer.writeu8(BadOffset, 4, 0x10)
		buffer.writeu8(BadOffset, 5, 65)
		buffer.writeu16(BadOffset, 6, 0)
		Testing.Expect(function()
			LZ4.Decompress(BadOffset)
		end).ToThrow()

		local Block = LZ4.CompressBlock("Hello World Hello World")
		Testing.Expect(function()
			LZ4.DecompressBlock(Block, 100)
		end).ToThrow()
	end)

	Testing.Test("ClearCaches preserves correctness", function()
		local Data = string.rep("CacheClearTestPayload!", 200)
		local First = LZ4.Compress(Data)
		LZ4.ClearCaches()
		local Second = LZ4.Compress(Data)
		Testing.Expect(BuffersEqual(First, Second)).ToBe(true)
		Testing.Expect(buffer.tostring(LZ4.Decompress(Second))).ToBe(Data)
	end)
end)

return 0
