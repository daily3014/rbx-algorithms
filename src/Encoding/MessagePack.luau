--!strict
--!optimize 2

--[=[
	MessagePack: schema-less binary serialization (MessagePack specification).

	Supports nil, booleans, integers (fixint / u8-u32 / i8-i32), IEEE-754
	floats (f32 / f64), strings (fixstr / str8-32), native Luau buffers
	(bin8-32), native Luau vectors (ext8 type 1, 3x big-endian f32), dense
	arrays, and arbitrary-key maps.

	Encode writes maps in a single table pass (optimistically reserving 1 byte
	for fixmap and shifting only when a map exceeds 15 entries). Decode reads
	buffer inputs zero-copy in place, pre-sizes decoded arrays, and clones lazy
	power-of-two hash templates to avoid rehashing decoded maps.

	Return type: { Encode, Decode, Null, ClearCaches }
	Example usage:
		local Packed = MessagePack.Encode({ Name = "Hero", Pos = vector.create(1, 2, 3), Items = { 1, 2, 3 } })
		local Restored = MessagePack.Decode(Packed)
--]=]

local Lazy = require("../Lazy")
local Utils = require("../Utils")

local MAX_DEPTH = 512
local INITIAL_OUTPUT_SIZE = 4096
local MAX_CACHED_BUFFER = 65536
local MAX_MAP_POWER = 10
local VECTOR_EXT_TYPE = 1

local Null: any = Utils.Symbol("MessagePack.Null")
local FloatScratch = buffer.create(8)
local MapTemplates: { { [string]: any }? } = table.create(MAX_MAP_POWER) :: { { [string]: any }? }

local CachedEncodeOut: buffer? = nil
local CachedDecodeIn: buffer? = nil

local function MakeMapTemplate(Power: number): { [string]: any }
	local Template: { [any]: any } = {}
	for Index = 1, bit32.lshift(1, Power) do
		Template[-Index] = true
	end
	table.clear(Template)
	local Typed: { [string]: any } = Template :: any
	MapTemplates[Power] = Typed
	return Typed
end

@native
local function CopyBytes(Dst: buffer, DstOff: number, Src: buffer, SrcOff: number, Len: number): ()
	if Len > 48 then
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

local function FormatDecodeError(Offset: number, Message: string): string
	return `MessagePack decode error at offset {Offset}: {Message}`
end

local function FormatEncodeError(Message: string): string
	return `MessagePack encode error: {Message}`
end

local function GrowBuffer(Out: buffer, Pos: number, Needed: number): (buffer, number)
	local Required = Pos + Needed
	local NewCap = buffer.len(Out) * 2
	if NewCap < INITIAL_OUTPUT_SIZE then
		NewCap = INITIAL_OUTPUT_SIZE
	end
	while NewCap < Required do
		NewCap *= 2
	end
	local Grown = buffer.create(NewCap)
	if Pos > 0 then
		buffer.copy(Grown, 0, Out, 0, Pos)
	end
	return Grown, NewCap
end

local EncodeMap: (
	Value: { [any]: any },
	Out: buffer,
	Pos: number,
	Cap: number,
	Depth: number,
	FScratch: buffer
) -> (buffer, number, number)

@native
local function WriteU16BE(Out: buffer, Pos: number, Val: number): ()
	buffer.writeu8(Out, Pos, bit32.rshift(Val, 8))
	buffer.writeu8(Out, Pos + 1, Val)
end

@native
local function EncodeNumber(
	Value: number,
	Out: buffer,
	Pos: number,
	Cap: number,
	FScratch: buffer
): (buffer, number, number)
	local WriteBuf = Out
	local WriteCap = Cap
	if Pos + 9 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 9)
	end

	if Value == math.floor(Value) and Value == Value and Value ~= math.huge and Value ~= -math.huge then
		if Value >= 0 then
			if Value <= 127 then
				buffer.writeu8(WriteBuf, Pos, Value)
				return WriteBuf, Pos + 1, WriteCap
			elseif Value <= 255 then
				buffer.writeu8(WriteBuf, Pos, 0xCC)
				buffer.writeu8(WriteBuf, Pos + 1, Value)
				return WriteBuf, Pos + 2, WriteCap
			elseif Value <= 65535 then
				buffer.writeu8(WriteBuf, Pos, 0xCD)
				WriteU16BE(WriteBuf, Pos + 1, Value)
				return WriteBuf, Pos + 3, WriteCap
			elseif Value <= 4294967295 then
				buffer.writeu8(WriteBuf, Pos, 0xCE)
				buffer.writeu32(WriteBuf, Pos + 1, bit32.byteswap(Value))
				return WriteBuf, Pos + 5, WriteCap
			end
		elseif Value >= -32 then
			buffer.writeu8(WriteBuf, Pos, bit32.band(Value, 0xFF))
			return WriteBuf, Pos + 1, WriteCap
		elseif Value >= -128 then
			buffer.writeu8(WriteBuf, Pos, 0xD0)
			buffer.writei8(WriteBuf, Pos + 1, Value)
			return WriteBuf, Pos + 2, WriteCap
		elseif Value >= -32768 then
			buffer.writeu8(WriteBuf, Pos, 0xD1)
			local U = bit32.band(Value, 0xFFFF)
			WriteU16BE(WriteBuf, Pos + 1, U)
			return WriteBuf, Pos + 3, WriteCap
		elseif Value >= -2147483648 then
			buffer.writeu8(WriteBuf, Pos, 0xD2)
			buffer.writeu32(WriteBuf, Pos + 1, bit32.byteswap(bit32.bor(Value, 0)))
			return WriteBuf, Pos + 5, WriteCap
		end
	end

	buffer.writef32(FScratch, 0, Value)
	if buffer.readf32(FScratch, 0) == Value then
		buffer.writeu8(WriteBuf, Pos, 0xCA)
		buffer.writeu32(WriteBuf, Pos + 1, bit32.byteswap(buffer.readu32(FScratch, 0)))
		return WriteBuf, Pos + 5, WriteCap
	end

	buffer.writef64(FScratch, 0, Value)
	buffer.writeu8(WriteBuf, Pos, 0xCB)
	buffer.writeu32(WriteBuf, Pos + 1, bit32.byteswap(buffer.readu32(FScratch, 4)))
	buffer.writeu32(WriteBuf, Pos + 5, bit32.byteswap(buffer.readu32(FScratch, 0)))
	return WriteBuf, Pos + 9, WriteCap
end

@native
local function EncodeString(Value: string, Out: buffer, Pos: number, Cap: number): (buffer, number, number)
	local Len = string.len(Value)
	local WriteBuf = Out
	local WriteCap = Cap
	if Pos + Len + 5 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, Len + 5)
	end

	local Cursor = Pos
	if Len <= 31 then
		buffer.writeu8(WriteBuf, Cursor, bit32.bor(0xA0, Len))
		Cursor += 1
	elseif Len <= 255 then
		buffer.writeu8(WriteBuf, Cursor, 0xD9)
		buffer.writeu8(WriteBuf, Cursor + 1, Len)
		Cursor += 2
	elseif Len <= 65535 then
		buffer.writeu8(WriteBuf, Cursor, 0xDA)
		WriteU16BE(WriteBuf, Cursor + 1, Len)
		Cursor += 3
	else
		buffer.writeu8(WriteBuf, Cursor, 0xDB)
		buffer.writeu32(WriteBuf, Cursor + 1, bit32.byteswap(Len))
		Cursor += 5
	end

	if Len > 0 then
		buffer.writestring(WriteBuf, Cursor, Value, Len)
	end
	return WriteBuf, Cursor + Len, WriteCap
end

@native
local function EncodeBuffer(Value: buffer, Out: buffer, Pos: number, Cap: number): (buffer, number, number)
	local Len = buffer.len(Value)
	local WriteBuf = Out
	local WriteCap = Cap
	if Pos + Len + 5 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, Len + 5)
	end

	local Cursor = Pos
	if Len <= 255 then
		buffer.writeu8(WriteBuf, Cursor, 0xC4)
		buffer.writeu8(WriteBuf, Cursor + 1, Len)
		Cursor += 2
	elseif Len <= 65535 then
		buffer.writeu8(WriteBuf, Cursor, 0xC5)
		WriteU16BE(WriteBuf, Cursor + 1, Len)
		Cursor += 3
	else
		buffer.writeu8(WriteBuf, Cursor, 0xC6)
		buffer.writeu32(WriteBuf, Cursor + 1, bit32.byteswap(Len))
		Cursor += 5
	end

	if Len > 0 then
		CopyBytes(WriteBuf, Cursor, Value, 0, Len)
	end
	return WriteBuf, Cursor + Len, WriteCap
end

@native
local function EncodeVector(
	Value: vector,
	Out: buffer,
	Pos: number,
	Cap: number,
	FScratch: buffer
): (buffer, number, number)
	local WriteBuf = Out
	local WriteCap = Cap
	if Pos + 15 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 15)
	end

	buffer.writeu8(WriteBuf, Pos, 0xC7)
	buffer.writeu8(WriteBuf, Pos + 1, 12)
	buffer.writei8(WriteBuf, Pos + 2, VECTOR_EXT_TYPE)

	buffer.writef32(FScratch, 0, Value.x)
	buffer.writeu32(WriteBuf, Pos + 3, bit32.byteswap(buffer.readu32(FScratch, 0)))
	buffer.writef32(FScratch, 0, Value.y)
	buffer.writeu32(WriteBuf, Pos + 7, bit32.byteswap(buffer.readu32(FScratch, 0)))
	buffer.writef32(FScratch, 0, Value.z)
	buffer.writeu32(WriteBuf, Pos + 11, bit32.byteswap(buffer.readu32(FScratch, 0)))
	return WriteBuf, Pos + 15, WriteCap
end

@native
local function EncodeArray(
	Value: { any },
	Count: number,
	Out: buffer,
	Pos: number,
	Cap: number,
	Depth: number,
	FScratch: buffer
): (buffer, number, number)
	if Depth > MAX_DEPTH then
		error(FormatEncodeError("maximum nesting depth exceeded"), 0)
	end

	local WriteBuf = Out
	local WriteCap = Cap
	local WritePos = Pos
	if WritePos + 5 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 5)
	end

	if Count <= 15 then
		buffer.writeu8(WriteBuf, WritePos, bit32.bor(0x90, Count))
		WritePos += 1
	elseif Count <= 65535 then
		buffer.writeu8(WriteBuf, WritePos, 0xDC)
		WriteU16BE(WriteBuf, WritePos + 1, Count)
		WritePos += 3
	else
		buffer.writeu8(WriteBuf, WritePos, 0xDD)
		buffer.writeu32(WriteBuf, WritePos + 1, bit32.byteswap(Count))
		WritePos += 5
	end

	local NextDepth = Depth + 1
	for Index = 1, Count do
		local Item: any = Value[Index]
		local Kind = type(Item)
		if Kind == "number" then
			WriteBuf, WritePos, WriteCap = EncodeNumber(Item :: number, WriteBuf, WritePos, WriteCap, FScratch)
		elseif Kind == "string" then
			WriteBuf, WritePos, WriteCap = EncodeString(Item :: string, WriteBuf, WritePos, WriteCap)
		elseif Kind == "boolean" then
			if WritePos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
			end
			buffer.writeu8(WriteBuf, WritePos, if Item then 0xC3 else 0xC2)
			WritePos += 1
		elseif Kind == "table" then
			local T = Item :: { [any]: any }
			if next(T) == nil then
				if WritePos >= WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
				end
				buffer.writeu8(WriteBuf, WritePos, 0x90)
				WritePos += 1
			else
				local N = #T
				if N > 0 and T[1] ~= nil and next(T, N) == nil then
					WriteBuf, WritePos, WriteCap = EncodeArray(T :: { any }, N, WriteBuf, WritePos, WriteCap, NextDepth, FScratch)
				else
					WriteBuf, WritePos, WriteCap = EncodeMap(T, WriteBuf, WritePos, WriteCap, NextDepth, FScratch)
				end
			end
		elseif Kind == "buffer" then
			WriteBuf, WritePos, WriteCap = EncodeBuffer(Item :: buffer, WriteBuf, WritePos, WriteCap)
		elseif Kind == "vector" then
			WriteBuf, WritePos, WriteCap = EncodeVector(Item :: vector, WriteBuf, WritePos, WriteCap, FScratch)
		elseif Item == nil or (Kind == "userdata" and Item == Null) then
			if WritePos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
			end
			buffer.writeu8(WriteBuf, WritePos, 0xC0)
			WritePos += 1
		else
			error(FormatEncodeError(`cannot encode value of type {Kind}`), 0)
		end
	end

	return WriteBuf, WritePos, WriteCap
end

@native
function EncodeMap(
	Value: { [any]: any },
	Out: buffer,
	Pos: number,
	Cap: number,
	Depth: number,
	FScratch: buffer
): (buffer, number, number)
	if Depth > MAX_DEPTH then
		error(FormatEncodeError("maximum nesting depth exceeded"), 0)
	end

	local WriteBuf = Out
	local WriteCap = Cap
	local HeaderPos = Pos
	if HeaderPos + 5 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, HeaderPos, 5)
	end

	local WritePos = HeaderPos + 1
	local Entries = 0
	local NextDepth = Depth + 1

	for Key, Field in Value do
		Entries += 1

		local KeyType = type(Key)
		if KeyType == "string" then
			local KeyStr = Key :: string
			local KeyLen = string.len(KeyStr)
			if KeyLen <= 31 then
				if WritePos + 1 + KeyLen > WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1 + KeyLen)
				end
				buffer.writeu8(WriteBuf, WritePos, bit32.bor(0xA0, KeyLen))
				if KeyLen > 0 then
					buffer.writestring(WriteBuf, WritePos + 1, KeyStr, KeyLen)
				end
				WritePos += 1 + KeyLen
			else
				WriteBuf, WritePos, WriteCap = EncodeString(KeyStr, WriteBuf, WritePos, WriteCap)
			end
		elseif KeyType == "number" then
			WriteBuf, WritePos, WriteCap = EncodeNumber(Key :: number, WriteBuf, WritePos, WriteCap, FScratch)
		elseif KeyType == "boolean" then
			if WritePos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
			end
			buffer.writeu8(WriteBuf, WritePos, if Key then 0xC3 else 0xC2)
			WritePos += 1
		elseif KeyType == "buffer" then
			WriteBuf, WritePos, WriteCap = EncodeBuffer(Key :: buffer, WriteBuf, WritePos, WriteCap)
		else
			error(FormatEncodeError(`cannot encode map key of type {KeyType}`), 0)
		end

		local Kind = type(Field)
		if Kind == "string" then
			WriteBuf, WritePos, WriteCap = EncodeString(Field :: string, WriteBuf, WritePos, WriteCap)
		elseif Kind == "number" then
			WriteBuf, WritePos, WriteCap = EncodeNumber(Field :: number, WriteBuf, WritePos, WriteCap, FScratch)
		elseif Kind == "boolean" then
			if WritePos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
			end
			buffer.writeu8(WriteBuf, WritePos, if Field then 0xC3 else 0xC2)
			WritePos += 1
		elseif Kind == "table" then
			local T = Field :: { [any]: any }
			if next(T) == nil then
				if WritePos >= WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
				end
				buffer.writeu8(WriteBuf, WritePos, 0x90)
				WritePos += 1
			else
				local N = #T
				if N > 0 and T[1] ~= nil and next(T, N) == nil then
					WriteBuf, WritePos, WriteCap = EncodeArray(T :: { any }, N, WriteBuf, WritePos, WriteCap, NextDepth, FScratch)
				else
					WriteBuf, WritePos, WriteCap = EncodeMap(T, WriteBuf, WritePos, WriteCap, NextDepth, FScratch)
				end
			end
		elseif Kind == "buffer" then
			WriteBuf, WritePos, WriteCap = EncodeBuffer(Field :: buffer, WriteBuf, WritePos, WriteCap)
		elseif Kind == "vector" then
			WriteBuf, WritePos, WriteCap = EncodeVector(Field :: vector, WriteBuf, WritePos, WriteCap, FScratch)
		elseif Kind == "userdata" and Field == Null then
			if WritePos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
			end
			buffer.writeu8(WriteBuf, WritePos, 0xC0)
			WritePos += 1
		else
			error(FormatEncodeError(`cannot encode value of type {Kind}`), 0)
		end
	end

	if Entries <= 15 then
		buffer.writeu8(WriteBuf, HeaderPos, bit32.bor(0x80, Entries))
		return WriteBuf, WritePos, WriteCap
	end

	local BodyLen = WritePos - (HeaderPos + 1)
	if Entries <= 65535 then
		if WritePos + 2 > WriteCap then
			WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 2)
		end
		buffer.copy(WriteBuf, HeaderPos + 3, WriteBuf, HeaderPos + 1, BodyLen)
		buffer.writeu8(WriteBuf, HeaderPos, 0xDE)
		WriteU16BE(WriteBuf, HeaderPos + 1, Entries)
		return WriteBuf, WritePos + 2, WriteCap
	end

	if WritePos + 4 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 4)
	end
	buffer.copy(WriteBuf, HeaderPos + 5, WriteBuf, HeaderPos + 1, BodyLen)
	buffer.writeu8(WriteBuf, HeaderPos, 0xDF)
	buffer.writeu32(WriteBuf, HeaderPos + 1, bit32.byteswap(Entries))
	return WriteBuf, WritePos + 4, WriteCap
end

local function EncodeValue(
	Value: any,
	Out: buffer,
	Pos: number,
	Cap: number,
	Depth: number,
	FScratch: buffer
): (buffer, number, number)
	local Kind = type(Value)
	if Kind == "string" then
		return EncodeString(Value, Out, Pos, Cap)
	elseif Kind == "number" then
		return EncodeNumber(Value, Out, Pos, Cap, FScratch)
	elseif Kind == "table" then
		local T = Value :: { [any]: any }
		if next(T) == nil then
			local WriteBuf = Out
			local WriteCap = Cap
			if Pos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 1)
			end
			buffer.writeu8(WriteBuf, Pos, 0x90)
			return WriteBuf, Pos + 1, WriteCap
		end
		local N = #T
		if N > 0 and T[1] ~= nil and next(T, N) == nil then
			return EncodeArray(T :: { any }, N, Out, Pos, Cap, Depth, FScratch)
		end
		return EncodeMap(T, Out, Pos, Cap, Depth, FScratch)
	elseif Kind == "boolean" then
		local WriteBuf = Out
		local WriteCap = Cap
		if Pos >= WriteCap then
			WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 1)
		end
		buffer.writeu8(WriteBuf, Pos, if Value then 0xC3 else 0xC2)
		return WriteBuf, Pos + 1, WriteCap
	elseif Kind == "buffer" then
		return EncodeBuffer(Value, Out, Pos, Cap)
	elseif Kind == "vector" then
		return EncodeVector(Value, Out, Pos, Cap, FScratch)
	elseif Value == nil or (Kind == "userdata" and Value == Null) then
		local WriteBuf = Out
		local WriteCap = Cap
		if Pos >= WriteCap then
			WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 1)
		end
		buffer.writeu8(WriteBuf, Pos, 0xC0)
		return WriteBuf, Pos + 1, WriteCap
	end

	error(FormatEncodeError(`cannot encode value of type {Kind}`), 0)
end

local DecodeValue: (
	Src: buffer,
	Pos: number,
	Limit: number,
	Depth: number,
	FScratch: buffer,
	NullValue: any
) -> (any, number)

local DecodeMap: (
	Src: buffer,
	Pos: number,
	Limit: number,
	Count: number,
	Depth: number,
	FScratch: buffer,
	NullValue: any
) -> ({ [any]: any }, number)

@native
local function ReadU16BE(Src: buffer, Pos: number): number
	return bit32.bor(bit32.lshift(buffer.readu8(Src, Pos), 8), buffer.readu8(Src, Pos + 1))
end

@native
local function DecodeExt(
	Src: buffer,
	Pos: number,
	Limit: number,
	Len: number,
	FScratch: buffer
): (any, number)
	if Pos + 1 + Len > Limit then
		error(FormatDecodeError(Pos, "truncated ext payload"), 0)
	end
	local ExtType = buffer.readi8(Src, Pos)
	local DataPos = Pos + 1
	if ExtType == VECTOR_EXT_TYPE and Len == 12 then
		buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, DataPos)))
		local X = buffer.readf32(FScratch, 0)
		buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, DataPos + 4)))
		local Y = buffer.readf32(FScratch, 0)
		buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, DataPos + 8)))
		local Z = buffer.readf32(FScratch, 0)
		return vector.create(X, Y, Z), DataPos + 12
	end
	local Raw = buffer.create(Len)
	if Len > 0 then
		buffer.copy(Raw, 0, Src, DataPos, Len)
	end
	return { Type = ExtType, Data = Raw }, DataPos + Len
end

@native
local function DecodeArray(
	Src: buffer,
	Pos: number,
	Limit: number,
	Count: number,
	Depth: number,
	FScratch: buffer,
	NullValue: any
): ({ any }, number)
	if Depth > MAX_DEPTH then
		error(FormatDecodeError(Pos, "maximum nesting depth exceeded"), 0)
	end
	if Pos + Count > Limit then
		error(FormatDecodeError(Pos, "array length exceeds remaining input"), 0)
	end

	local Result: { any } = table.create(Count) :: { any }
	local Cursor = Pos
	local NextDepth = Depth + 1

	for Index = 1, Count do
		if Cursor >= Limit then
			error(FormatDecodeError(Cursor, "unexpected end of input in array"), 0)
		end
		local Tag = buffer.readu8(Src, Cursor)
		if Tag <= 0x7F then
			Result[Index] = Tag
			Cursor += 1
		elseif Tag >= 0xE0 then
			Result[Index] = Tag - 256
			Cursor += 1
		elseif Tag >= 0xA0 and Tag <= 0xBF then
			local Len = bit32.band(Tag, 0x1F)
			local StrStart = Cursor + 1
			if StrStart + Len > Limit then
				error(FormatDecodeError(Cursor, "truncated fixstr"), 0)
			end
			Result[Index] = buffer.readstring(Src, StrStart, Len)
			Cursor = StrStart + Len
		elseif Tag >= 0x80 and Tag <= 0x8F then
			local Val: any
			Val, Cursor = DecodeMap(Src, Cursor + 1, Limit, bit32.band(Tag, 0x0F), NextDepth, FScratch, NullValue)
			Result[Index] = Val
		elseif Tag >= 0x90 and Tag <= 0x9F then
			local Val: any
			Val, Cursor = DecodeArray(Src, Cursor + 1, Limit, bit32.band(Tag, 0x0F), NextDepth, FScratch, NullValue)
			Result[Index] = Val
		elseif Tag == 0xCC then
			if Cursor + 2 > Limit then
				error(FormatDecodeError(Cursor, "truncated uint8"), 0)
			end
			Result[Index] = buffer.readu8(Src, Cursor + 1)
			Cursor += 2
		elseif Tag == 0xCD then
			if Cursor + 3 > Limit then
				error(FormatDecodeError(Cursor, "truncated uint16"), 0)
			end
			Result[Index] = ReadU16BE(Src, Cursor + 1)
			Cursor += 3
		elseif Tag == 0xD0 then
			if Cursor + 2 > Limit then
				error(FormatDecodeError(Cursor, "truncated int8"), 0)
			end
			Result[Index] = buffer.readi8(Src, Cursor + 1)
			Cursor += 2
		elseif Tag == 0xD1 then
			if Cursor + 3 > Limit then
				error(FormatDecodeError(Cursor, "truncated int16"), 0)
			end
			local U = ReadU16BE(Src, Cursor + 1)
			Result[Index] = if U >= 32768 then U - 65536 else U
			Cursor += 3
		elseif Tag == 0xCA then
			if Cursor + 5 > Limit then
				error(FormatDecodeError(Cursor, "truncated float32"), 0)
			end
			buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, Cursor + 1)))
			Result[Index] = buffer.readf32(FScratch, 0)
			Cursor += 5
		elseif Tag == 0xCB then
			if Cursor + 9 > Limit then
				error(FormatDecodeError(Cursor, "truncated float64"), 0)
			end
			buffer.writeu32(FScratch, 4, bit32.byteswap(buffer.readu32(Src, Cursor + 1)))
			buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, Cursor + 5)))
			Result[Index] = buffer.readf64(FScratch, 0)
			Cursor += 9
		elseif Tag == 0xC3 then
			Result[Index] = true
			Cursor += 1
		elseif Tag == 0xC2 then
			Result[Index] = false
			Cursor += 1
		elseif Tag == 0xC0 then
			Result[Index] = NullValue
			Cursor += 1
		else
			local Val: any
			Val, Cursor = DecodeValue(Src, Cursor, Limit, NextDepth, FScratch, NullValue)
			Result[Index] = Val
		end
	end

	return Result, Cursor
end

@native
function DecodeMap(
	Src: buffer,
	Pos: number,
	Limit: number,
	Count: number,
	Depth: number,
	FScratch: buffer,
	NullValue: any
): ({ [any]: any }, number)
	if Depth > MAX_DEPTH then
		error(FormatDecodeError(Pos, "maximum nesting depth exceeded"), 0)
	end
	if Pos + Count * 2 > Limit then
		error(FormatDecodeError(Pos, "map length exceeds remaining input"), 0)
	end

	local Result: { [string]: any }
	if Count > 1 then
		local Power = 32 - bit32.countlz(Count - 1)
		if Power > MAX_MAP_POWER then
			Power = MAX_MAP_POWER
		end
		local Template = MapTemplates[Power]
		if not Template then
			Template = MakeMapTemplate(Power)
		end
		Result = table.clone(Template :: { [string]: any })
	else
		Result = {}
	end
	local Cursor = Pos
	local NextDepth = Depth + 1

	for _ = 1, Count do
		if Cursor >= Limit then
			error(FormatDecodeError(Cursor, "unexpected end of input in map key"), 0)
		end
		local StrKey = "" -- keeps string keys typed as string so native table set avoids VmExit
		local AnyKey: any = nil
		local IsStrKey = false
		local KeyTag = buffer.readu8(Src, Cursor)
		if KeyTag >= 0xA0 and KeyTag <= 0xBF then
			local Len = bit32.band(KeyTag, 0x1F)
			local StrStart = Cursor + 1
			if StrStart + Len > Limit then
				error(FormatDecodeError(Cursor, "truncated fixstr key"), 0)
			end
			StrKey = buffer.readstring(Src, StrStart, Len)
			IsStrKey = true
			Cursor = StrStart + Len
		elseif KeyTag <= 0x7F then
			AnyKey = KeyTag
			Cursor += 1
		else
			AnyKey, Cursor = DecodeValue(Src, Cursor, Limit, NextDepth, FScratch, NullValue)
		end

		if Cursor >= Limit then
			error(FormatDecodeError(Cursor, "unexpected end of input in map value"), 0)
		end
		local Val: any
		local ValTag = buffer.readu8(Src, Cursor)
		if ValTag <= 0x7F then
			Val = ValTag
			Cursor += 1
		elseif ValTag >= 0xE0 then
			Val = ValTag - 256
			Cursor += 1
		elseif ValTag >= 0xA0 and ValTag <= 0xBF then
			local Len = bit32.band(ValTag, 0x1F)
			local StrStart = Cursor + 1
			if StrStart + Len > Limit then
				error(FormatDecodeError(Cursor, "truncated fixstr value"), 0)
			end
			Val = buffer.readstring(Src, StrStart, Len)
			Cursor = StrStart + Len
		elseif ValTag == 0xCC then
			if Cursor + 2 > Limit then
				error(FormatDecodeError(Cursor, "truncated uint8"), 0)
			end
			Val = buffer.readu8(Src, Cursor + 1)
			Cursor += 2
		elseif ValTag == 0xCD then
			if Cursor + 3 > Limit then
				error(FormatDecodeError(Cursor, "truncated uint16"), 0)
			end
			Val = ReadU16BE(Src, Cursor + 1)
			Cursor += 3
		elseif ValTag == 0xCA then
			if Cursor + 5 > Limit then
				error(FormatDecodeError(Cursor, "truncated float32"), 0)
			end
			buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, Cursor + 1)))
			Val = buffer.readf32(FScratch, 0)
			Cursor += 5
		elseif ValTag == 0xCB then
			if Cursor + 9 > Limit then
				error(FormatDecodeError(Cursor, "truncated float64"), 0)
			end
			buffer.writeu32(FScratch, 4, bit32.byteswap(buffer.readu32(Src, Cursor + 1)))
			buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, Cursor + 5)))
			Val = buffer.readf64(FScratch, 0)
			Cursor += 9
		elseif ValTag == 0xC3 then
			Val = true
			Cursor += 1
		elseif ValTag == 0xC2 then
			Val = false
			Cursor += 1
		elseif ValTag == 0xC7 then
			if Cursor + 2 > Limit then
				error(FormatDecodeError(Cursor, "truncated ext8"), 0)
			end
			Val, Cursor = DecodeExt(Src, Cursor + 2, Limit, buffer.readu8(Src, Cursor + 1), FScratch)
		elseif ValTag >= 0x80 and ValTag <= 0x8F then
			Val, Cursor = DecodeMap(Src, Cursor + 1, Limit, bit32.band(ValTag, 0x0F), NextDepth, FScratch, NullValue)
		elseif ValTag >= 0x90 and ValTag <= 0x9F then
			Val, Cursor = DecodeArray(Src, Cursor + 1, Limit, bit32.band(ValTag, 0x0F), NextDepth, FScratch, NullValue)
		elseif ValTag == 0xC4 then
			if Cursor + 2 > Limit then
				error(FormatDecodeError(Cursor, "truncated bin8 length"), 0)
			end
			local Len = buffer.readu8(Src, Cursor + 1)
			if Cursor + 2 + Len > Limit then
				error(FormatDecodeError(Cursor, "truncated bin8 payload"), 0)
			end
			local Out = buffer.create(Len)
			if Len > 0 then
				CopyBytes(Out, 0, Src, Cursor + 2, Len)
			end
			Val = Out
			Cursor += 2 + Len
		elseif ValTag == 0xC0 then
			Val = NullValue
			Cursor += 1
		else
			Val, Cursor = DecodeValue(Src, Cursor, Limit, NextDepth, FScratch, NullValue)
		end

		if IsStrKey then
			Result[StrKey] = Val
		elseif AnyKey ~= nil then
			if AnyKey ~= AnyKey then
				error(FormatDecodeError(Cursor, "map key cannot be NaN"), 0)
			end
			(Result :: { [any]: any })[AnyKey] = Val
		end
	end

	return Result :: { [any]: any }, Cursor
end

@native
function DecodeValue(
	Src: buffer,
	Pos: number,
	Limit: number,
	Depth: number,
	FScratch: buffer,
	NullValue: any
): (any, number)
	if Pos >= Limit then
		error(FormatDecodeError(Pos, "unexpected end of input"), 0)
	end

	local Tag = buffer.readu8(Src, Pos)
	local Next = Pos + 1

	if Tag <= 0x7F then
		return Tag, Next
	elseif Tag >= 0xE0 then
		return Tag - 256, Next
	elseif Tag >= 0xA0 and Tag <= 0xBF then
		local Len = bit32.band(Tag, 0x1F)
		if Next + Len > Limit then
			error(FormatDecodeError(Pos, "truncated fixstr"), 0)
		end
		return buffer.readstring(Src, Next, Len), Next + Len
	elseif Tag >= 0x90 and Tag <= 0x9F then
		return DecodeArray(Src, Next, Limit, bit32.band(Tag, 0x0F), Depth + 1, FScratch, NullValue)
	elseif Tag >= 0x80 and Tag <= 0x8F then
		return DecodeMap(Src, Next, Limit, bit32.band(Tag, 0x0F), Depth + 1, FScratch, NullValue)
	end

	if Tag == 0xC0 then
		return NullValue, Next
	elseif Tag == 0xC2 then
		return false, Next
	elseif Tag == 0xC3 then
		return true, Next
	elseif Tag == 0xCC then
		if Next + 1 > Limit then
			error(FormatDecodeError(Pos, "truncated uint8"), 0)
		end
		return buffer.readu8(Src, Next), Next + 1
	elseif Tag == 0xCD then
		if Next + 2 > Limit then
			error(FormatDecodeError(Pos, "truncated uint16"), 0)
		end
		return ReadU16BE(Src, Next), Next + 2
	elseif Tag == 0xCE then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated uint32"), 0)
		end
		return bit32.byteswap(buffer.readu32(Src, Next)), Next + 4
	elseif Tag == 0xCF then
		if Next + 8 > Limit then
			error(FormatDecodeError(Pos, "truncated uint64"), 0)
		end
		local Hi = bit32.byteswap(buffer.readu32(Src, Next))
		local Lo = bit32.byteswap(buffer.readu32(Src, Next + 4))
		return Hi * 4294967296 + Lo, Next + 8
	elseif Tag == 0xD0 then
		if Next + 1 > Limit then
			error(FormatDecodeError(Pos, "truncated int8"), 0)
		end
		return buffer.readi8(Src, Next), Next + 1
	elseif Tag == 0xD1 then
		if Next + 2 > Limit then
			error(FormatDecodeError(Pos, "truncated int16"), 0)
		end
		local U = ReadU16BE(Src, Next)
		return if U >= 32768 then U - 65536 else U, Next + 2
	elseif Tag == 0xD2 then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated int32"), 0)
		end
		local U = bit32.byteswap(buffer.readu32(Src, Next))
		return U - bit32.rshift(U, 31) * 4294967296, Next + 4
	elseif Tag == 0xD3 then
		if Next + 8 > Limit then
			error(FormatDecodeError(Pos, "truncated int64"), 0)
		end
		local HiU = bit32.byteswap(buffer.readu32(Src, Next))
		local Hi = HiU - bit32.rshift(HiU, 31) * 4294967296
		local Lo = bit32.byteswap(buffer.readu32(Src, Next + 4))
		return Hi * 4294967296 + Lo, Next + 8
	elseif Tag == 0xCA then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated float32"), 0)
		end
		buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, Next)))
		return buffer.readf32(FScratch, 0), Next + 4
	elseif Tag == 0xCB then
		if Next + 8 > Limit then
			error(FormatDecodeError(Pos, "truncated float64"), 0)
		end
		buffer.writeu32(FScratch, 4, bit32.byteswap(buffer.readu32(Src, Next)))
		buffer.writeu32(FScratch, 0, bit32.byteswap(buffer.readu32(Src, Next + 4)))
		return buffer.readf64(FScratch, 0), Next + 8
	elseif Tag == 0xD9 then
		if Next + 1 > Limit then
			error(FormatDecodeError(Pos, "truncated str8 length"), 0)
		end
		local Len = buffer.readu8(Src, Next)
		if Next + 1 + Len > Limit then
			error(FormatDecodeError(Pos, "truncated str8 payload"), 0)
		end
		return buffer.readstring(Src, Next + 1, Len), Next + 1 + Len
	elseif Tag == 0xDA then
		if Next + 2 > Limit then
			error(FormatDecodeError(Pos, "truncated str16 length"), 0)
		end
		local Len = ReadU16BE(Src, Next)
		if Next + 2 + Len > Limit then
			error(FormatDecodeError(Pos, "truncated str16 payload"), 0)
		end
		return buffer.readstring(Src, Next + 2, Len), Next + 2 + Len
	elseif Tag == 0xDB then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated str32 length"), 0)
		end
		local Len = bit32.byteswap(buffer.readu32(Src, Next))
		if Next + 4 + Len > Limit then
			error(FormatDecodeError(Pos, "truncated str32 payload"), 0)
		end
		return buffer.readstring(Src, Next + 4, Len), Next + 4 + Len
	elseif Tag == 0xC4 then
		if Next + 1 > Limit then
			error(FormatDecodeError(Pos, "truncated bin8 length"), 0)
		end
		local Len = buffer.readu8(Src, Next)
		if Next + 1 + Len > Limit then
			error(FormatDecodeError(Pos, "truncated bin8 payload"), 0)
		end
		local Out = buffer.create(Len)
		if Len > 0 then
			buffer.copy(Out, 0, Src, Next + 1, Len)
		end
		return Out, Next + 1 + Len
	elseif Tag == 0xC5 then
		if Next + 2 > Limit then
			error(FormatDecodeError(Pos, "truncated bin16 length"), 0)
		end
		local Len = ReadU16BE(Src, Next)
		if Next + 2 + Len > Limit then
			error(FormatDecodeError(Pos, "truncated bin16 payload"), 0)
		end
		local Out = buffer.create(Len)
		if Len > 0 then
			buffer.copy(Out, 0, Src, Next + 2, Len)
		end
		return Out, Next + 2 + Len
	elseif Tag == 0xC6 then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated bin32 length"), 0)
		end
		local Len = bit32.byteswap(buffer.readu32(Src, Next))
		if Next + 4 + Len > Limit then
			error(FormatDecodeError(Pos, "truncated bin32 payload"), 0)
		end
		local Out = buffer.create(Len)
		if Len > 0 then
			buffer.copy(Out, 0, Src, Next + 4, Len)
		end
		return Out, Next + 4 + Len
	elseif Tag == 0xDC then
		if Next + 2 > Limit then
			error(FormatDecodeError(Pos, "truncated array16 length"), 0)
		end
		return DecodeArray(Src, Next + 2, Limit, ReadU16BE(Src, Next), Depth + 1, FScratch, NullValue)
	elseif Tag == 0xDD then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated array32 length"), 0)
		end
		return DecodeArray(Src, Next + 4, Limit, bit32.byteswap(buffer.readu32(Src, Next)), Depth + 1, FScratch, NullValue)
	elseif Tag == 0xDE then
		if Next + 2 > Limit then
			error(FormatDecodeError(Pos, "truncated map16 length"), 0)
		end
		return DecodeMap(Src, Next + 2, Limit, ReadU16BE(Src, Next), Depth + 1, FScratch, NullValue)
	elseif Tag == 0xDF then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated map32 length"), 0)
		end
		return DecodeMap(Src, Next + 4, Limit, bit32.byteswap(buffer.readu32(Src, Next)), Depth + 1, FScratch, NullValue)
	elseif Tag == 0xC7 then
		if Next + 1 > Limit then
			error(FormatDecodeError(Pos, "truncated ext8 length"), 0)
		end
		return DecodeExt(Src, Next + 1, Limit, buffer.readu8(Src, Next), FScratch)
	elseif Tag == 0xC8 then
		if Next + 2 > Limit then
			error(FormatDecodeError(Pos, "truncated ext16 length"), 0)
		end
		return DecodeExt(Src, Next + 2, Limit, ReadU16BE(Src, Next), FScratch)
	elseif Tag == 0xC9 then
		if Next + 4 > Limit then
			error(FormatDecodeError(Pos, "truncated ext32 length"), 0)
		end
		return DecodeExt(Src, Next + 4, Limit, bit32.byteswap(buffer.readu32(Src, Next)), FScratch)
	elseif Tag == 0xD4 then
		return DecodeExt(Src, Next, Limit, 1, FScratch)
	elseif Tag == 0xD5 then
		return DecodeExt(Src, Next, Limit, 2, FScratch)
	elseif Tag == 0xD6 then
		return DecodeExt(Src, Next, Limit, 4, FScratch)
	elseif Tag == 0xD7 then
		return DecodeExt(Src, Next, Limit, 8, FScratch)
	elseif Tag == 0xD8 then
		return DecodeExt(Src, Next, Limit, 16, FScratch)
	end

	error(FormatDecodeError(Pos, `unsupported MessagePack format byte 0x{string.format("%02X", Tag)}`), 0)
end

local function Encode(Value: any): buffer
	local Out = CachedEncodeOut
	if not Out then
		Out = buffer.create(INITIAL_OUTPUT_SIZE)
		CachedEncodeOut = Out
	end

	local WriteBuf, Length, Cap = EncodeValue(Value, Out :: buffer, 0, buffer.len(Out :: buffer), 0, FloatScratch)
	if Cap <= MAX_CACHED_BUFFER then
		CachedEncodeOut = WriteBuf
	end

	local Result = buffer.create(Length)
	if Length > 0 then
		buffer.copy(Result, 0, WriteBuf, 0, Length)
	end
	return Result
end

local function Decode(Input: buffer | string, NullValue: any?): any
	local Src: buffer
	local Limit: number

	if typeof(Input) == "buffer" then
		Src = Input
		Limit = buffer.len(Src)
	elseif type(Input) == "string" then
		Limit = string.len(Input)
		if Limit <= MAX_CACHED_BUFFER then
			local Scratch = CachedDecodeIn
			if not Scratch or buffer.len(Scratch) < Limit then
				local Cap = INITIAL_OUTPUT_SIZE
				while Cap < Limit do
					Cap *= 2
				end
				Scratch = buffer.create(Cap)
				CachedDecodeIn = Scratch
			end
			Src = Scratch :: buffer
			buffer.writestring(Src, 0, Input)
		else
			Src = buffer.fromstring(Input)
		end
	else
		error(`MessagePack.Decode expected a buffer or string, got {typeof(Input)}`, 2)
	end

	local Result, Cursor = DecodeValue(Src, 0, Limit, 0, FloatScratch, NullValue)
	if Cursor < Limit then
		error(FormatDecodeError(Cursor, "trailing bytes after MessagePack value"), 0)
	end
	return Result
end

local function ClearCaches(): ()
	CachedEncodeOut = nil
	CachedDecodeIn = nil
	table.clear(MapTemplates)
end

Lazy.RegisterCacheCleaner(ClearCaches)

return table.freeze({
	Encode = Encode,
	Decode = Decode,
	Null = Null,
	ClearCaches = ClearCaches,
})
