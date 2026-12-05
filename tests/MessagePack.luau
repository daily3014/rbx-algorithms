--!strict

--[=[
	MessagePack tests: spec wire boundaries, native buffer/vector roundtrips,
	pre-sized map templates, sparse/mixed tables, and hostile payload rejection.

	Run with: luau.exe --codegen -O2 scripts/test-runner.luau
--]=]

local Testing = require("./")
local Encoding = require("../src/Encoding")
local MessagePack = Encoding.MessagePack

local function BytesFromArray(Bytes: { number }): buffer
	local Buf = buffer.create(#Bytes)
	for Index, Byte in Bytes do
		buffer.writeu8(Buf, Index - 1, Byte)
	end
	return Buf
end

local function Roundtrip(Value: any, NullValue: any?): any
	return MessagePack.Decode(MessagePack.Encode(Value), NullValue)
end

Testing.Describe("MessagePack", function()
	Testing.Test("Nil, Null sentinel, and booleans", function()
		local NilBuf = MessagePack.Encode(nil)
		Testing.Expect(buffer.len(NilBuf)).ToBe(1)
		Testing.Expect(buffer.readu8(NilBuf, 0)).ToBe(0xC0)
		Testing.Expect(MessagePack.Decode(NilBuf)).ToBeNil()
		Testing.Expect(MessagePack.Decode(NilBuf, MessagePack.Null)).ToBe(MessagePack.Null)

		local NullBuf = MessagePack.Encode(MessagePack.Null)
		Testing.Expect(buffer.readu8(NullBuf, 0)).ToBe(0xC0)
		Testing.Expect(MessagePack.Decode(NullBuf, MessagePack.Null)).ToBe(MessagePack.Null)

		local FalseBuf = MessagePack.Encode(false)
		Testing.Expect(buffer.len(FalseBuf)).ToBe(1)
		Testing.Expect(buffer.readu8(FalseBuf, 0)).ToBe(0xC2)
		Testing.Expect(MessagePack.Decode(FalseBuf)).ToBe(false)

		local TrueBuf = MessagePack.Encode(true)
		Testing.Expect(buffer.len(TrueBuf)).ToBe(1)
		Testing.Expect(buffer.readu8(TrueBuf, 0)).ToBe(0xC3)
		Testing.Expect(MessagePack.Decode(TrueBuf)).ToBe(true)
	end)

	Testing.Test("Integer boundaries (fixint, u8/16/32, i8/16/32)", function()
		local Cases = {
			{ Value = 0, Size = 1, Tag = 0x00 },
			{ Value = 127, Size = 1, Tag = 0x7F },
			{ Value = 128, Size = 2, Tag = 0xCC },
			{ Value = 255, Size = 2, Tag = 0xCC },
			{ Value = 256, Size = 3, Tag = 0xCD },
			{ Value = 65535, Size = 3, Tag = 0xCD },
			{ Value = 65536, Size = 5, Tag = 0xCE },
			{ Value = 4294967295, Size = 5, Tag = 0xCE },
			{ Value = -1, Size = 1, Tag = 0xFF },
			{ Value = -32, Size = 1, Tag = 0xE0 },
			{ Value = -33, Size = 2, Tag = 0xD0 },
			{ Value = -128, Size = 2, Tag = 0xD0 },
			{ Value = -129, Size = 3, Tag = 0xD1 },
			{ Value = -32768, Size = 3, Tag = 0xD1 },
			{ Value = -32769, Size = 5, Tag = 0xD2 },
			{ Value = -2147483648, Size = 5, Tag = 0xD2 },
		}
		for _, Case in Cases do
			local Encoded = MessagePack.Encode(Case.Value)
			Testing.Expect(buffer.len(Encoded)).ToBe(Case.Size)
			Testing.Expect(buffer.readu8(Encoded, 0)).ToBe(Case.Tag)
			Testing.Expect(MessagePack.Decode(Encoded)).ToBe(Case.Value)
		end
	end)

	Testing.Test("Floats: lossless float32 shrinking, exact float64, NaN, infinities, and >32-bit ints", function()
		local ExactF32 = { 0.5, -0.5, 12.5, 0.125, -1.25, 4294967296, math.huge, -math.huge }
		for _, Num in ExactF32 do
			local Encoded = MessagePack.Encode(Num)
			Testing.Expect(buffer.len(Encoded)).ToBe(5)
			Testing.Expect(buffer.readu8(Encoded, 0)).ToBe(0xCA)
			Testing.Expect(MessagePack.Decode(Encoded)).ToBe(Num)
		end

		local ExactF64 = { 0.1, 3.141592653589793, -1e100, 1e-100, 9007199254740991, -9007199254740991, -2147483649 }
		for _, Num in ExactF64 do
			local Encoded = MessagePack.Encode(Num)
			Testing.Expect(buffer.len(Encoded)).ToBe(9)
			Testing.Expect(buffer.readu8(Encoded, 0)).ToBe(0xCB)
			Testing.Expect(MessagePack.Decode(Encoded)).ToBe(Num)
		end

		Testing.Expect(Roundtrip(0 / 0)).ToBeNan()
	end)

	Testing.Test("External wire formats: float32, uint64, int64, and custom ext", function()
		local F32 = BytesFromArray({ 0xCA, 0x3F, 0xC0, 0x00, 0x00 })
		Testing.Expect(MessagePack.Decode(F32)).ToBe(1.5)

		local U64 = BytesFromArray({ 0xCF, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x02 })
		Testing.Expect(MessagePack.Decode(U64)).ToBe(4294967298)

		local I64Neg1 = BytesFromArray({ 0xD3, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF })
		Testing.Expect(MessagePack.Decode(I64Neg1)).ToBe(-1)

		local I64BigNeg = BytesFromArray({ 0xD3, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00 })
		Testing.Expect(MessagePack.Decode(I64BigNeg)).ToBe(-4294967296)

		local FixExt = BytesFromArray({ 0xD4, 42, 0x7B })
		local DecodedExt = MessagePack.Decode(FixExt)
		Testing.Expect(DecodedExt.Type).ToBe(42)
		Testing.Expect(buffer.len(DecodedExt.Data)).ToBe(1)
		Testing.Expect(buffer.readu8(DecodedExt.Data, 0)).ToBe(0x7B)
	end)

	Testing.Test("Strings (fixstr, str8, str16) and string input to Decode", function()
		local Cases = {
			{ Str = "", HeaderSize = 1 },
			{ Str = "hello", HeaderSize = 1 },
			{ Str = string.rep("a", 31), HeaderSize = 1 },
			{ Str = string.rep("b", 32), HeaderSize = 2 },
			{ Str = string.rep("c", 255), HeaderSize = 2 },
			{ Str = string.rep("d", 256), HeaderSize = 3 },
			{ Str = "UTF-8: \240\159\154\128 \000 binary-safe", HeaderSize = 1 },
		}
		for _, Case in Cases do
			local Encoded = MessagePack.Encode(Case.Str)
			Testing.Expect(buffer.len(Encoded)).ToBe(string.len(Case.Str) + Case.HeaderSize)
			Testing.Expect(MessagePack.Decode(Encoded)).ToBe(Case.Str)
			Testing.Expect(MessagePack.Decode(buffer.tostring(Encoded))).ToBe(Case.Str)
		end
	end)

	Testing.Test("Native buffers (bin8, bin16, small inline copy and large copy)", function()
		for _, Size in { 0, 1, 7, 8, 16, 48, 49, 255, 256, 1024 } do
			local Raw = buffer.create(Size)
			for Index = 0, Size - 1 do
				buffer.writeu8(Raw, Index, (Index * 13 + 7) % 256)
			end
			local Encoded = MessagePack.Encode(Raw)
			local Decoded = MessagePack.Decode(Encoded)
			Testing.Expect(typeof(Decoded)).ToBe("buffer")
			Testing.Expect(buffer.tostring(Decoded)).ToBe(buffer.tostring(Raw))
		end
	end)

	Testing.Test("Native Luau vectors", function()
		local Vecs = {
			vector.create(0, 0, 0),
			vector.create(1.5, -2.25, 3.75),
			vector.create(1024, -512, 0.125),
		}
		for _, Vec in Vecs do
			local Encoded = MessagePack.Encode(Vec)
			Testing.Expect(buffer.len(Encoded)).ToBe(15)
			local Decoded = MessagePack.Decode(Encoded)
			Testing.Expect(typeof(Decoded)).ToBe("vector")
			Testing.Expect(Decoded).ToBe(Vec)
		end
	end)

	Testing.Test("Arrays (empty, fixarray, array16)", function()
		local Empty = Roundtrip({})
		Testing.Expect(type(Empty)).ToBe("table")
		Testing.Expect(#Empty).ToBe(0)

		for _, Count in { 1, 15, 16, 300 } do
			local Arr = table.create(Count) :: { number }
			for Index = 1, Count do
				Arr[Index] = Index * 3 - 50
			end
			local Decoded = Roundtrip(Arr)
			Testing.Expect(#Decoded).ToBe(Count)
			for Index = 1, Count do
				Testing.Expect(Decoded[Index]).ToBe(Arr[Index])
			end
		end
	end)

	Testing.Test("Maps: fixmap, map16 shift path, large pre-sized maps, sparse and mixed tables", function()
		local Small = { A = 1, B = "two", C = true, D = { 10, 20, 30 } }
		local DecSmall = Roundtrip(Small)
		Testing.Expect(DecSmall.A).ToBe(1)
		Testing.Expect(DecSmall.B).ToBe("two")
		Testing.Expect(DecSmall.C).ToBe(true)
		Testing.Expect(DecSmall.D[2]).ToBe(20)

		local Big: { [string]: any } = {}
		for Index = 1, 300 do
			Big[`Key_{Index}`] = { Index = Index, Tag = `Tag_{Index}`, Pos = vector.create(Index, -Index, 0.5) }
		end
		local DecBig = Roundtrip(Big)
		for Index = 1, 300 do
			local Entry = DecBig[`Key_{Index}`]
			Testing.Expect(Entry.Index).ToBe(Index)
			Testing.Expect(Entry.Tag).ToBe(`Tag_{Index}`)
			Testing.Expect(Entry.Pos).ToBe(vector.create(Index, -Index, 0.5))
		end

		local Sparse = { [1] = "first", [3] = "third", [1000000] = "millionth", [0] = "zero", [-1] = "neg" }
		local DecSparse = Roundtrip(Sparse)
		Testing.Expect(DecSparse[1]).ToBe("first")
		Testing.Expect(DecSparse[2]).ToBeNil()
		Testing.Expect(DecSparse[3]).ToBe("third")
		Testing.Expect(DecSparse[1000000]).ToBe("millionth")
		Testing.Expect(DecSparse[0]).ToBe("zero")
		Testing.Expect(DecSparse[-1]).ToBe("neg")

		local Mixed: { [any]: any } = { "one", "two", Name = "Mixed", [true] = 99, [-5] = "neg" }
		local DecMixed = Roundtrip(Mixed)
		Testing.Expect(DecMixed[1]).ToBe("one")
		Testing.Expect(DecMixed[2]).ToBe("two")
		Testing.Expect(DecMixed.Name).ToBe("Mixed")
		Testing.Expect(DecMixed[true]).ToBe(99)
		Testing.Expect(DecMixed[-5]).ToBe("neg")
	end)

	Testing.Test("Hostile payloads: NaN keys, oversized counts, truncation, nesting depth, invalid tags", function()
		Testing.Expect(function()
			MessagePack.Decode(buffer.create(0))
		end).ToThrow()

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0x01, 0x02 }))
		end).ToThrow()

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0xD9, 0x05, 0x41, 0x42 }))
		end).ToThrow()

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0xC1 }))
		end).ToThrow()

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0x81, 0xCB, 0x7F, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01 }))
		end).ToThrow("MessagePack decode error at offset 11: map key cannot be NaN")

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0xDD, 0x7F, 0xFF, 0xFF, 0xFF }))
		end).ToThrow()

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0xDF, 0x7F, 0xFF, 0xFF, 0xFF }))
		end).ToThrow()

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0xDB, 0x7F, 0xFF, 0xFF, 0xFF }))
		end).ToThrow()

		Testing.Expect(function()
			MessagePack.Decode(BytesFromArray({ 0xC6, 0x7F, 0xFF, 0xFF, 0xFF }))
		end).ToThrow()

		local Deep: { any } = {}
		local Cur = Deep
		for _ = 1, 600 do
			local Next: { any } = {}
			Cur[1] = Next
			Cur = Next
		end
		Testing.Expect(function()
			MessagePack.Encode(Deep)
		end).ToThrow("MessagePack encode error: maximum nesting depth exceeded")

		Testing.Expect(function()
			MessagePack.Encode(function() end)
		end).ToThrow()

		MessagePack.ClearCaches()
		Testing.Expect(Roundtrip({ Ok = true, Count = 42 }).Count).ToBe(42)
	end)
end)

return 0
