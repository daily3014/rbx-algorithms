--!strict

--[=[
	Compression tests: roundtrip, overlap/RLE, incompressible data, and corrupt
	input rejection for Compression/LZ4.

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
