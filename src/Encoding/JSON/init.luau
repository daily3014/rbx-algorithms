--!strict
--!optimize 2

--[=[
	JSON: RFC 8259 JSON encoder and decoder.

	Decode accepts a string or buffer and returns the decoded Luau value, using
	JSON.Null for JSON null. Encode serializes Luau values into a JSON string;
	tables with key [1] are encoded as arrays (stopping at the first nil gap),
	empty tables as "[]", and other tables as objects.

	All lookup tables are baked as string literals (under 1 KB total) so module
	load allocates minimal memory and runs no setup loops. Reusable scratch
	buffers are capped at 64 KB so transient large payloads do not stay pinned.

	Return type: { Decode: (Input: string | buffer) -> any, Encode: (Value: any) -> string, Null: any, ClearCaches: () -> () }
	Example usage:
		local Value = JSON.Decode('{"foo":[1,2,3]}')
		local Text = JSON.Encode({ Foo = { 1, 2, 3 } })
--]=]

local Lazy = require("../Lazy")
local Utils = require("../Utils")

local MAX_DEPTH = 512
local MAX_CACHED_BUFFER = 65536
local INITIAL_OUTPUT_SIZE = 4096
local ESCAPE_SCRATCH_SIZE = 4096

local INV_100 = 1 / 100
local INV_10000 = 1 / 10000

local Null: any = Utils.Symbol("JSON.Null")

-- 256-byte table: 1 for control chars (0x00..0x1F), '"' (0x22), and '\' (0x5C); 0 otherwise
local IS_STRING_END = buffer.fromstring(
	"\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01"
	.. "\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01"
	.. "\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
	.. "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
	.. "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
	.. "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00"
	.. string.rep("\x00", 160)
)

-- 256-byte table: 1 for JSON whitespace (0x09, 0x0A, 0x0D, 0x20); 0 otherwise
local IS_WHITESPACE = buffer.fromstring(
	"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x01\x00\x00\x01\x00\x00"
	.. "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
	.. "\x01"
	.. string.rep("\x00", 223)
)

-- 256-byte table: hex nibble value (0..15) or 255 for invalid
local HEX_DIGIT = buffer.fromstring(
	string.rep("\xFF", 48)
	.. "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09"
	.. "\xFF\xFF\xFF\xFF\xFF\xFF\xFF"
	.. "\x0A\x0B\x0C\x0D\x0E\x0F"
	.. string.rep("\xFF", 26)
	.. "\x0A\x0B\x0C\x0D\x0E\x0F"
	.. string.rep("\xFF", 153)
)

-- 200-byte table: two-digit ASCII pairs "00".."99" for fast integer formatting
local DIGIT_PAIRS = buffer.fromstring(
	"00010203040506070809"
	.. "10111213141516171819"
	.. "20212223242526272829"
	.. "30313233343536373839"
	.. "40414243444546474849"
	.. "50515253545556575859"
	.. "60616263646566676869"
	.. "70717273747576777879"
	.. "80818283848586878889"
	.. "90919293949596979899"
)

-- Exact IEEE-754 powers of 10 from 10^0 to 10^22
local POW10: { [number]: number } = {
	[0] = 1,
	1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10,
	1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20,
	1e21, 1e22,
}

local HEX_LOWER = buffer.fromstring("0123456789abcdef")

local CachedDecodeInput: buffer? = nil
local CachedEncodeOutput: buffer? = nil
local CachedEscapeScratch: buffer? = nil

local function ParseError(Offset: number, Message: string): string
	return `JSON parse error at offset {Offset}: {Message}`
end

local function EncodeError(Message: string): string
	return `JSON encode error: {Message}`
end

@native
local function SkipWhitespace(Src: buffer, Pos: number, Limit: number): number
	local Cursor = Pos
	local Table = IS_WHITESPACE
	while Cursor < Limit do
		if buffer.readu8(Table, buffer.readu8(Src, Cursor)) == 0 then
			return Cursor
		end
		Cursor += 1
	end
	return Cursor
end

local function GetEscapeScratch(Needed: number): buffer
	local Scratch = CachedEscapeScratch
	if Scratch and buffer.len(Scratch) >= Needed then
		return Scratch
	end
	local Size = ESCAPE_SCRATCH_SIZE
	while Size < Needed do
		Size *= 2
	end
	local Built = buffer.create(Size)
	if Size <= MAX_CACHED_BUFFER then
		CachedEscapeScratch = Built
	end
	return Built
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

-- ============================================================================
-- Decoding
-- ============================================================================

local ParseArray: (Src: buffer, Pos: number, Limit: number, Depth: number) -> ({ any }, number)

local function DecodeHex4(Src: buffer, Pos: number, Limit: number): number
	if Pos + 4 > Limit then
		error(ParseError(Pos, "incomplete \\u escape"), 0)
	end
	local Hex = HEX_DIGIT
	local D0 = buffer.readu8(Hex, buffer.readu8(Src, Pos))
	local D1 = buffer.readu8(Hex, buffer.readu8(Src, Pos + 1))
	local D2 = buffer.readu8(Hex, buffer.readu8(Src, Pos + 2))
	local D3 = buffer.readu8(Hex, buffer.readu8(Src, Pos + 3))
	if bit32.bor(D0, D1, D2, D3) > 15 then
		error(ParseError(Pos, "invalid hex digit in \\u escape"), 0)
	end
	return bit32.bor(bit32.lshift(D0, 12), bit32.lshift(D1, 8), bit32.lshift(D2, 4), D3)
end

local function WriteUtf8(Out: buffer, Offset: number, Codepoint: number): number
	if Codepoint < 0x80 then
		buffer.writeu8(Out, Offset, Codepoint)
		return 1
	elseif Codepoint < 0x800 then
		buffer.writeu8(Out, Offset, bit32.bor(0xC0, bit32.rshift(Codepoint, 6)))
		buffer.writeu8(Out, Offset + 1, bit32.bor(0x80, bit32.band(Codepoint, 0x3F)))
		return 2
	elseif Codepoint < 0x10000 then
		buffer.writeu8(Out, Offset, bit32.bor(0xE0, bit32.rshift(Codepoint, 12)))
		buffer.writeu8(Out, Offset + 1, bit32.bor(0x80, bit32.band(bit32.rshift(Codepoint, 6), 0x3F)))
		buffer.writeu8(Out, Offset + 2, bit32.bor(0x80, bit32.band(Codepoint, 0x3F)))
		return 3
	else
		buffer.writeu8(Out, Offset, bit32.bor(0xF0, bit32.rshift(Codepoint, 18)))
		buffer.writeu8(Out, Offset + 1, bit32.bor(0x80, bit32.band(bit32.rshift(Codepoint, 12), 0x3F)))
		buffer.writeu8(Out, Offset + 2, bit32.bor(0x80, bit32.band(bit32.rshift(Codepoint, 6), 0x3F)))
		buffer.writeu8(Out, Offset + 3, bit32.bor(0x80, bit32.band(Codepoint, 0x3F)))
		return 4
	end
end

@native
local function ParseStringEscaped(Src: buffer, Start: number, FirstEscape: number, Limit: number): (string, number)
	local InitialLen = FirstEscape - Start
	local Out = GetEscapeScratch(InitialLen + 64)
	local Cap = buffer.len(Out)
	local OutPos = InitialLen
	if InitialLen > 0 then
		buffer.copy(Out, 0, Src, Start, InitialLen)
	end

	local Cursor = FirstEscape
	local ByteTable = IS_STRING_END

	while Cursor < Limit do
		local Byte = buffer.readu8(Src, Cursor)
		if Byte == 0x22 then
			return buffer.readstring(Out, 0, OutPos), Cursor + 1
		elseif Byte == 0x5C then
			if Cursor + 1 >= Limit then
				error(ParseError(Cursor, "truncated escape"), 0)
			end
			local Escape = buffer.readu8(Src, Cursor + 1)
			Cursor += 2
			if OutPos + 4 > Cap then
				Out, Cap = GrowBuffer(Out, OutPos, 4)
			end
			if Escape == 0x22 then
				buffer.writeu8(Out, OutPos, 0x22)
				OutPos += 1
			elseif Escape == 0x5C then
				buffer.writeu8(Out, OutPos, 0x5C)
				OutPos += 1
			elseif Escape == 0x2F then
				buffer.writeu8(Out, OutPos, 0x2F)
				OutPos += 1
			elseif Escape == 0x62 then
				buffer.writeu8(Out, OutPos, 0x08)
				OutPos += 1
			elseif Escape == 0x66 then
				buffer.writeu8(Out, OutPos, 0x0C)
				OutPos += 1
			elseif Escape == 0x6E then
				buffer.writeu8(Out, OutPos, 0x0A)
				OutPos += 1
			elseif Escape == 0x72 then
				buffer.writeu8(Out, OutPos, 0x0D)
				OutPos += 1
			elseif Escape == 0x74 then
				buffer.writeu8(Out, OutPos, 0x09)
				OutPos += 1
			elseif Escape == 0x75 then
				local Codepoint = DecodeHex4(Src, Cursor, Limit)
				Cursor += 4
				if Codepoint >= 0xD800 and Codepoint <= 0xDBFF then
					if
						Cursor + 1 >= Limit
						or buffer.readu8(Src, Cursor) ~= 0x5C
						or buffer.readu8(Src, Cursor + 1) ~= 0x75
					then
						error(ParseError(Cursor, "expected low surrogate"), 0)
					end
					Cursor += 2
					local Low = DecodeHex4(Src, Cursor, Limit)
					Cursor += 4
					if Low < 0xDC00 or Low > 0xDFFF then
						error(ParseError(Cursor - 4, "invalid low surrogate"), 0)
					end
					Codepoint = 0x10000 + (Codepoint - 0xD800) * 0x400 + (Low - 0xDC00)
				elseif Codepoint >= 0xDC00 and Codepoint <= 0xDFFF then
					error(ParseError(Cursor - 4, "unexpected low surrogate"), 0)
				end
				OutPos += WriteUtf8(Out, OutPos, Codepoint)
			else
				error(ParseError(Cursor - 1, "invalid escape sequence"), 0)
			end
		elseif Byte < 0x20 then
			error(ParseError(Cursor, "invalid control character in string"), 0)
		else
			local ChunkStart = Cursor
			local Stop8 = Limit - 8
			while Cursor <= Stop8 do
				if
					bit32.bor(
						bit32.bor(
							buffer.readu8(ByteTable, buffer.readu8(Src, Cursor)),
							buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 1)),
							buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 2)),
							buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 3))
						),
						buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 4)),
						buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 5)),
						buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 6)),
						buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 7))
					) ~= 0
				then
					break
				end
				Cursor += 8
			end
			while Cursor < Limit and buffer.readu8(ByteTable, buffer.readu8(Src, Cursor)) == 0 do
				Cursor += 1
			end
			if Cursor >= Limit then
				error(ParseError(Cursor, "unterminated string"), 0)
			end
			local ChunkLen = Cursor - ChunkStart
			if ChunkLen > 0 then
				if OutPos + ChunkLen > Cap then
					Out, Cap = GrowBuffer(Out, OutPos, ChunkLen)
				end
				buffer.copy(Out, OutPos, Src, ChunkStart, ChunkLen)
				OutPos += ChunkLen
			end
		end
	end

	error(ParseError(Cursor, "unterminated string"), 0)
end

@native
local function ParseString(Src: buffer, Pos: number, Limit: number): (string, number)
	local Start = Pos + 1
	local Cursor = Start
	local ByteTable = IS_STRING_END
	local Stop8 = Limit - 8

	while Cursor <= Stop8 do
		if
			bit32.bor(
				bit32.bor(
					buffer.readu8(ByteTable, buffer.readu8(Src, Cursor)),
					buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 1)),
					buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 2)),
					buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 3))
				),
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 4)),
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 5)),
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 6)),
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 7))
			) ~= 0
		then
			break
		end
		Cursor += 8
	end

	if Cursor <= Limit - 4 then
		if
			bit32.bor(
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor)),
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 1)),
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 2)),
				buffer.readu8(ByteTable, buffer.readu8(Src, Cursor + 3))
			) == 0
		then
			Cursor += 4
		end
	end

	while Cursor < Limit and buffer.readu8(ByteTable, buffer.readu8(Src, Cursor)) == 0 do
		Cursor += 1
	end

	if Cursor >= Limit then
		error(ParseError(Cursor, "unterminated string"), 0)
	end

	local Terminator = buffer.readu8(Src, Cursor)
	if Terminator == 0x22 then
		return buffer.readstring(Src, Start, Cursor - Start), Cursor + 1
	elseif Terminator == 0x5C then
		return ParseStringEscaped(Src, Start, Cursor, Limit)
	end

	error(ParseError(Cursor, "invalid control character in string"), 0)
end

@native
local function ParseNumber(Src: buffer, Pos: number, Limit: number): (number, number)
	local Start = Pos
	local Cursor = Pos
	local Sign = 1
	local Byte = buffer.readu8(Src, Cursor)

	if Byte == 0x2D then
		Sign = -1
		Cursor += 1
		if Cursor >= Limit then
			error(ParseError(Cursor, "expected digit after minus"), 0)
		end
		Byte = buffer.readu8(Src, Cursor)
	end

	local Mantissa = 0
	local SigDigits = 0
	if Byte == 0x30 then
		Cursor += 1
		SigDigits = 1
	elseif Byte >= 0x31 and Byte <= 0x39 then
		Mantissa = Byte - 0x30
		SigDigits = 1
		Cursor += 1
		while Cursor < Limit do
			local Digit = buffer.readu8(Src, Cursor) - 0x30
			if Digit < 0 or Digit > 9 then
				break
			end
			Mantissa = Mantissa * 10 + Digit
			SigDigits += 1
			Cursor += 1
		end
	else
		error(ParseError(Cursor, "invalid number"), 0)
	end

	local Next = if Cursor < Limit then buffer.readu8(Src, Cursor) else 0
	if Next ~= 0x2E and Next ~= 0x65 and Next ~= 0x45 then
		if SigDigits <= 15 then
			return Sign * Mantissa, Cursor
		end
		local Result = tonumber(buffer.readstring(Src, Start, Cursor - Start))
		if Result == nil then
			error(ParseError(Start, "invalid number"), 0)
		end
		return Result :: number, Cursor
	end

	local FracDigits = 0
	if Next == 0x2E then
		Cursor += 1
		local AfterDot = Cursor
		while Cursor < Limit do
			local Digit = buffer.readu8(Src, Cursor) - 0x30
			if Digit < 0 or Digit > 9 then
				break
			end
			if SigDigits <= 15 then
				Mantissa = Mantissa * 10 + Digit
			end
			SigDigits += 1
			FracDigits += 1
			Cursor += 1
		end
		if Cursor == AfterDot then
			error(ParseError(Cursor, "expected digit after decimal point"), 0)
		end
		Next = if Cursor < Limit then buffer.readu8(Src, Cursor) else 0
	end

	local ExpValue = 0
	local ExpSign = 1
	if Next == 0x65 or Next == 0x45 then
		Cursor += 1
		if Cursor >= Limit then
			error(ParseError(Cursor, "expected digit in exponent"), 0)
		end
		local SignByte = buffer.readu8(Src, Cursor)
		if SignByte == 0x2B then
			Cursor += 1
		elseif SignByte == 0x2D then
			ExpSign = -1
			Cursor += 1
		end
		local AfterE = Cursor
		while Cursor < Limit do
			local Digit = buffer.readu8(Src, Cursor) - 0x30
			if Digit < 0 or Digit > 9 then
				break
			end
			if ExpValue < 1000 then
				ExpValue = ExpValue * 10 + Digit
			end
			Cursor += 1
		end
		if Cursor == AfterE then
			error(ParseError(Cursor, "expected digit in exponent"), 0)
		end
	end

	-- Exact Clinger fast path: |mantissa| < 10^15 < 2^53 and |exp| <= 22 gives exact IEEE-754 rounding
	if SigDigits <= 15 then
		local NetExp = ExpSign * ExpValue - FracDigits
		if NetExp == 0 then
			return Sign * Mantissa, Cursor
		elseif NetExp > 0 and NetExp <= 22 then
			local Scale: number = POW10[NetExp]
			return Sign * (Mantissa * Scale), Cursor
		elseif NetExp < 0 and NetExp >= -22 then
			local Scale: number = POW10[-NetExp]
			return Sign * (Mantissa / Scale), Cursor
		end
	end

	local Result = tonumber(buffer.readstring(Src, Start, Cursor - Start))
	if Result == nil then
		error(ParseError(Start, "invalid number"), 0)
	end
	return Result :: number, Cursor
end

@native
local function ParseObject(Src: buffer, Pos: number, Limit: number, Depth: number): ({ [string]: any }, number)
	if Depth > MAX_DEPTH then
		error(ParseError(Pos, "maximum nesting depth exceeded"), 0)
	end

	local Cursor = Pos + 1
	if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
		Cursor = SkipWhitespace(Src, Cursor, Limit)
	end

	local Result: { [string]: any } = {}
	if Cursor < Limit and buffer.readu8(Src, Cursor) == 0x7D then
		return Result, Cursor + 1
	end

	local NextDepth = Depth + 1
	while true do
		if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
			Cursor = SkipWhitespace(Src, Cursor, Limit)
		end
		if Cursor >= Limit or buffer.readu8(Src, Cursor) ~= 0x22 then
			error(ParseError(Cursor, "expected string key"), 0)
		end

		local Key: string
		Key, Cursor = ParseString(Src, Cursor, Limit)

		if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
			Cursor = SkipWhitespace(Src, Cursor, Limit)
		end
		if Cursor >= Limit or buffer.readu8(Src, Cursor) ~= 0x3A then
			error(ParseError(Cursor, "expected ':' after key"), 0)
		end
		Cursor += 1

		if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
			Cursor = SkipWhitespace(Src, Cursor, Limit)
		end
		if Cursor >= Limit then
			error(ParseError(Cursor, "unexpected end of input"), 0)
		end

		local Value: any
		local Byte = buffer.readu8(Src, Cursor)
		if Byte == 0x22 then
			Value, Cursor = ParseString(Src, Cursor, Limit)
		elseif Byte == 0x2D or (Byte >= 0x30 and Byte <= 0x39) then
			Value, Cursor = ParseNumber(Src, Cursor, Limit)
		elseif Byte == 0x7B then
			Value, Cursor = ParseObject(Src, Cursor, Limit, NextDepth)
		elseif Byte == 0x5B then
			Value, Cursor = ParseArray(Src, Cursor, Limit, NextDepth)
		elseif Byte == 0x74 then
			if Cursor + 4 > Limit or buffer.readu32(Src, Cursor) ~= 0x65757274 then
				error(ParseError(Cursor, "invalid literal, expected true"), 0)
			end
			Value = true
			Cursor += 4
		elseif Byte == 0x66 then
			if Cursor + 5 > Limit or buffer.readu32(Src, Cursor) ~= 0x736C6166 or buffer.readu8(Src, Cursor + 4) ~= 0x65 then
				error(ParseError(Cursor, "invalid literal, expected false"), 0)
			end
			Value = false
			Cursor += 5
		elseif Byte == 0x6E then
			if Cursor + 4 > Limit or buffer.readu32(Src, Cursor) ~= 0x6C6C756E then
				error(ParseError(Cursor, "invalid literal, expected null"), 0)
			end
			Value = Null
			Cursor += 4
		else
			error(ParseError(Cursor, "unexpected character"), 0)
		end

		Result[Key] = Value

		if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
			Cursor = SkipWhitespace(Src, Cursor, Limit)
		end
		if Cursor >= Limit then
			error(ParseError(Cursor, "unterminated object"), 0)
		end

		local Sep = buffer.readu8(Src, Cursor)
		if Sep == 0x2C then
			Cursor += 1
		elseif Sep == 0x7D then
			return Result, Cursor + 1
		else
			error(ParseError(Cursor, "expected ',' or '}'"), 0)
		end
	end
end

@native
function ParseArray(Src: buffer, Pos: number, Limit: number, Depth: number): ({ any }, number)
	if Depth > MAX_DEPTH then
		error(ParseError(Pos, "maximum nesting depth exceeded"), 0)
	end

	local Cursor = Pos + 1
	if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
		Cursor = SkipWhitespace(Src, Cursor, Limit)
	end

	if Cursor < Limit and buffer.readu8(Src, Cursor) == 0x5D then
		return {}, Cursor + 1
	end

	local Result: { any } = table.create(4)
	local Count = 0
	local NextDepth = Depth + 1
	while true do
		if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
			Cursor = SkipWhitespace(Src, Cursor, Limit)
		end
		if Cursor >= Limit then
			error(ParseError(Cursor, "unexpected end of input"), 0)
		end

		local Value: any
		local Byte = buffer.readu8(Src, Cursor)
		if Byte == 0x2D or (Byte >= 0x30 and Byte <= 0x39) then
			Value, Cursor = ParseNumber(Src, Cursor, Limit)
		elseif Byte == 0x22 then
			Value, Cursor = ParseString(Src, Cursor, Limit)
		elseif Byte == 0x7B then
			Value, Cursor = ParseObject(Src, Cursor, Limit, NextDepth)
		elseif Byte == 0x5B then
			Value, Cursor = ParseArray(Src, Cursor, Limit, NextDepth)
		elseif Byte == 0x74 then
			if Cursor + 4 > Limit or buffer.readu32(Src, Cursor) ~= 0x65757274 then
				error(ParseError(Cursor, "invalid literal, expected true"), 0)
			end
			Value = true
			Cursor += 4
		elseif Byte == 0x66 then
			if Cursor + 5 > Limit or buffer.readu32(Src, Cursor) ~= 0x736C6166 or buffer.readu8(Src, Cursor + 4) ~= 0x65 then
				error(ParseError(Cursor, "invalid literal, expected false"), 0)
			end
			Value = false
			Cursor += 5
		elseif Byte == 0x6E then
			if Cursor + 4 > Limit or buffer.readu32(Src, Cursor) ~= 0x6C6C756E then
				error(ParseError(Cursor, "invalid literal, expected null"), 0)
			end
			Value = Null
			Cursor += 4
		else
			error(ParseError(Cursor, "unexpected character"), 0)
		end

		Count += 1
		Result[Count] = Value

		if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
			Cursor = SkipWhitespace(Src, Cursor, Limit)
		end
		if Cursor >= Limit then
			error(ParseError(Cursor, "unterminated array"), 0)
		end

		local Sep = buffer.readu8(Src, Cursor)
		if Sep == 0x2C then
			Cursor += 1
		elseif Sep == 0x5D then
			return Result, Cursor + 1
		else
			error(ParseError(Cursor, "expected ',' or ']'"), 0)
		end
	end
end

local function ParseValue(Src: buffer, Pos: number, Limit: number, Depth: number): (any, number)
	local Cursor = Pos
	if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
		Cursor = SkipWhitespace(Src, Cursor, Limit)
	end
	if Cursor >= Limit then
		error(ParseError(Cursor, "unexpected end of input"), 0)
	end

	local Byte = buffer.readu8(Src, Cursor)
	if Byte == 0x22 then
		return ParseString(Src, Cursor, Limit)
	elseif Byte == 0x7B then
		return ParseObject(Src, Cursor, Limit, Depth)
	elseif Byte == 0x5B then
		return ParseArray(Src, Cursor, Limit, Depth)
	elseif Byte == 0x2D or (Byte >= 0x30 and Byte <= 0x39) then
		return ParseNumber(Src, Cursor, Limit)
	elseif Byte == 0x74 then
		if Cursor + 4 > Limit or buffer.readu32(Src, Cursor) ~= 0x65757274 then
			error(ParseError(Cursor, "invalid literal, expected true"), 0)
		end
		return true, Cursor + 4
	elseif Byte == 0x66 then
		if Cursor + 5 > Limit or buffer.readu32(Src, Cursor) ~= 0x736C6166 or buffer.readu8(Src, Cursor + 4) ~= 0x65 then
			error(ParseError(Cursor, "invalid literal, expected false"), 0)
		end
		return false, Cursor + 5
	elseif Byte == 0x6E then
		if Cursor + 4 > Limit or buffer.readu32(Src, Cursor) ~= 0x6C6C756E then
			error(ParseError(Cursor, "invalid literal, expected null"), 0)
		end
		return Null, Cursor + 4
	end

	error(ParseError(Cursor, "unexpected character"), 0)
end

-- ============================================================================
-- Encoding
-- ============================================================================

local EncodeObject: (Value: { [any]: any }, Out: buffer, Pos: number, Cap: number, Depth: number) -> (buffer, number, number)

@native
local function EncodeStringEscaped(Out: buffer, EscapeAt: number, EndPos: number, Cap: number): (buffer, number, number)
	local TailLen = EndPos - EscapeAt
	local Temp = GetEscapeScratch(TailLen)
	buffer.copy(Temp, 0, Out, EscapeAt, TailLen)

	local WriteBuf = Out
	local WriteCap = Cap
	local WritePos = EscapeAt
	local Cursor = 0
	local EscTable = IS_STRING_END
	local HexTable = HEX_LOWER

	while Cursor < TailLen do
		local Byte = buffer.readu8(Temp, Cursor)
		if buffer.readu8(EscTable, Byte) ~= 0 then
			if WritePos + 6 > WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 6)
			end
			if Byte == 0x22 then
				buffer.writeu16(WriteBuf, WritePos, 0x225C)
				WritePos += 2
			elseif Byte == 0x5C then
				buffer.writeu16(WriteBuf, WritePos, 0x5C5C)
				WritePos += 2
			elseif Byte == 0x0A then
				buffer.writeu16(WriteBuf, WritePos, 0x6E5C)
				WritePos += 2
			elseif Byte == 0x0D then
				buffer.writeu16(WriteBuf, WritePos, 0x725C)
				WritePos += 2
			elseif Byte == 0x09 then
				buffer.writeu16(WriteBuf, WritePos, 0x745C)
				WritePos += 2
			elseif Byte == 0x08 then
				buffer.writeu16(WriteBuf, WritePos, 0x625C)
				WritePos += 2
			elseif Byte == 0x0C then
				buffer.writeu16(WriteBuf, WritePos, 0x665C)
				WritePos += 2
			else
				buffer.writeu32(WriteBuf, WritePos, 0x3030755C)
				buffer.writeu8(WriteBuf, WritePos + 4, buffer.readu8(HexTable, bit32.rshift(Byte, 4)))
				buffer.writeu8(WriteBuf, WritePos + 5, buffer.readu8(HexTable, bit32.band(Byte, 15)))
				WritePos += 6
			end
			Cursor += 1
		else
			local RunStart = Cursor
			Cursor += 1
			local Stop8 = TailLen - 8
			while Cursor <= Stop8 do
				if
					bit32.bor(
						bit32.bor(
							buffer.readu8(EscTable, buffer.readu8(Temp, Cursor)),
							buffer.readu8(EscTable, buffer.readu8(Temp, Cursor + 1)),
							buffer.readu8(EscTable, buffer.readu8(Temp, Cursor + 2)),
							buffer.readu8(EscTable, buffer.readu8(Temp, Cursor + 3))
						),
						buffer.readu8(EscTable, buffer.readu8(Temp, Cursor + 4)),
						buffer.readu8(EscTable, buffer.readu8(Temp, Cursor + 5)),
						buffer.readu8(EscTable, buffer.readu8(Temp, Cursor + 6)),
						buffer.readu8(EscTable, buffer.readu8(Temp, Cursor + 7))
					) ~= 0
				then
					break
				end
				Cursor += 8
			end
			while Cursor < TailLen and buffer.readu8(EscTable, buffer.readu8(Temp, Cursor)) == 0 do
				Cursor += 1
			end
			local RunLen = Cursor - RunStart
			if WritePos + RunLen > WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, RunLen)
			end
			buffer.copy(WriteBuf, WritePos, Temp, RunStart, RunLen)
			WritePos += RunLen
		end
	end

	if WritePos >= WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
	end
	buffer.writeu8(WriteBuf, WritePos, 0x22)
	return WriteBuf, WritePos + 1, WriteCap
end

@native
local function EncodeString(Value: string, Out: buffer, Pos: number, Cap: number): (buffer, number, number)
	local Len = string.len(Value)
	local WriteBuf = Out
	local WriteCap = Cap
	if Pos + Len + 2 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, Len + 2)
	end

	if Len == 0 then
		buffer.writeu16(WriteBuf, Pos, 0x2222)
		return WriteBuf, Pos + 2, WriteCap
	end

	local Start = Pos + 1
	local EndPos = Start + Len
	buffer.writeu8(WriteBuf, Pos, 0x22)
	buffer.writestring(WriteBuf, Start, Value)

	local EscTable = IS_STRING_END
	local Cursor = Start
	local Stop8 = EndPos - 8

	while Cursor <= Stop8 do
		if
			bit32.bor(
				bit32.bor(
					buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor)),
					buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 1)),
					buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 2)),
					buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 3))
				),
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 4)),
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 5)),
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 6)),
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 7))
			) ~= 0
		then
			break
		end
		Cursor += 8
	end

	if Cursor <= EndPos - 4 then
		if
			bit32.bor(
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor)),
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 1)),
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 2)),
				buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor + 3))
			) == 0
		then
			Cursor += 4
		end
	end

	while Cursor < EndPos do
		if buffer.readu8(EscTable, buffer.readu8(WriteBuf, Cursor)) ~= 0 then
			return EncodeStringEscaped(WriteBuf, Cursor, EndPos, WriteCap)
		end
		Cursor += 1
	end

	buffer.writeu8(WriteBuf, EndPos, 0x22)
	return WriteBuf, EndPos + 1, WriteCap
end

@native
local function EncodeNumber(Value: number, Out: buffer, Pos: number, Cap: number): (buffer, number, number)
	if Value ~= Value or Value == math.huge or Value == -math.huge then
		error(EncodeError("JSON does not allow NaN or Infinity"), 0)
	end

	local WriteBuf = Out
	local WriteCap = Cap
	if Pos + 24 > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 24)
	end

	-- Fast path for integers in [-99999999, 99999999]: zero string allocations and no divisions
	if math.floor(Value) == Value and Value >= -99999999 and Value <= 99999999 then
		local N = Value
		local Cursor = Pos
		if N < 0 then
			buffer.writeu8(WriteBuf, Cursor, 0x2D)
			Cursor += 1
			N = -N
		end
		if N < 10 then
			buffer.writeu8(WriteBuf, Cursor, 0x30 + N)
			return WriteBuf, Cursor + 1, WriteCap
		end
		local Pairs = DIGIT_PAIRS
		if N < 100 then
			buffer.writeu16(WriteBuf, Cursor, buffer.readu16(Pairs, N * 2))
			return WriteBuf, Cursor + 2, WriteCap
		end
		if N < 10000 then
			local Hi = math.floor(N * INV_100)
			local Lo = N - Hi * 100
			if Hi < 10 then
				buffer.writeu8(WriteBuf, Cursor, 0x30 + Hi)
				buffer.writeu16(WriteBuf, Cursor + 1, buffer.readu16(Pairs, Lo * 2))
				return WriteBuf, Cursor + 3, WriteCap
			end
			buffer.writeu16(WriteBuf, Cursor, buffer.readu16(Pairs, Hi * 2))
			buffer.writeu16(WriteBuf, Cursor + 2, buffer.readu16(Pairs, Lo * 2))
			return WriteBuf, Cursor + 4, WriteCap
		end
		local Top = math.floor(N * INV_10000)
		local Bot = N - Top * 10000
		local B1 = math.floor(Bot * INV_100)
		local B0 = Bot - B1 * 100
		if Top < 10 then
			buffer.writeu8(WriteBuf, Cursor, 0x30 + Top)
			Cursor += 1
		elseif Top < 100 then
			buffer.writeu16(WriteBuf, Cursor, buffer.readu16(Pairs, Top * 2))
			Cursor += 2
		elseif Top < 1000 then
			local T1 = math.floor(Top * INV_100)
			local T0 = Top - T1 * 100
			buffer.writeu8(WriteBuf, Cursor, 0x30 + T1)
			buffer.writeu16(WriteBuf, Cursor + 1, buffer.readu16(Pairs, T0 * 2))
			Cursor += 3
		else
			local T1 = math.floor(Top * INV_100)
			local T0 = Top - T1 * 100
			buffer.writeu16(WriteBuf, Cursor, buffer.readu16(Pairs, T1 * 2))
			buffer.writeu16(WriteBuf, Cursor + 2, buffer.readu16(Pairs, T0 * 2))
			Cursor += 4
		end
		buffer.writeu16(WriteBuf, Cursor, buffer.readu16(Pairs, B1 * 2))
		buffer.writeu16(WriteBuf, Cursor + 2, buffer.readu16(Pairs, B0 * 2))
		return WriteBuf, Cursor + 4, WriteCap
	end

	local Str = tostring(Value)
	local Len = string.len(Str)
	if Pos + Len > WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, Len)
	end
	buffer.writestring(WriteBuf, Pos, Str)
	return WriteBuf, Pos + Len, WriteCap
end

@native
local function EncodeArray(Value: { any }, Out: buffer, Pos: number, Cap: number, Depth: number): (buffer, number, number)
	if Depth > MAX_DEPTH then
		error(EncodeError("maximum nesting depth exceeded"), 0)
	end

	local WriteBuf = Out
	local WriteCap = Cap
	local WritePos = Pos

	if WritePos >= WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
	end
	buffer.writeu8(WriteBuf, WritePos, 0x5B)
	WritePos += 1

	local NextDepth = Depth + 1
	for Index, Item in ipairs(Value) do
		if Index > 1 then
			if WritePos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
			end
			buffer.writeu8(WriteBuf, WritePos, 0x2C)
			WritePos += 1
		end

		local Kind = type(Item)
		if Kind == "number" then
			WriteBuf, WritePos, WriteCap = EncodeNumber(Item :: number, WriteBuf, WritePos, WriteCap)
		elseif Kind == "string" then
			WriteBuf, WritePos, WriteCap = EncodeString(Item :: string, WriteBuf, WritePos, WriteCap)
		elseif Kind == "table" then
			if (Item :: { any })[1] ~= nil then
				WriteBuf, WritePos, WriteCap = EncodeArray(Item :: { any }, WriteBuf, WritePos, WriteCap, NextDepth)
			elseif next(Item :: { [any]: any }) == nil then
				if WritePos + 2 > WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 2)
				end
				buffer.writeu16(WriteBuf, WritePos, 0x5D5B)
				WritePos += 2
			else
				WriteBuf, WritePos, WriteCap = EncodeObject(Item :: { [any]: any }, WriteBuf, WritePos, WriteCap, NextDepth)
			end
		elseif Kind == "boolean" then
			if Item then
				if WritePos + 4 > WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 4)
				end
				buffer.writeu32(WriteBuf, WritePos, 0x65757274)
				WritePos += 4
			else
				if WritePos + 5 > WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 5)
				end
				buffer.writeu32(WriteBuf, WritePos, 0x736C6166)
				buffer.writeu8(WriteBuf, WritePos + 4, 0x65)
				WritePos += 5
			end
		elseif Kind == "userdata" and Item == Null then
			if WritePos + 4 > WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 4)
			end
			buffer.writeu32(WriteBuf, WritePos, 0x6C6C756E)
			WritePos += 4
		else
			error(EncodeError(`cannot encode value of type {Kind}`), 0)
		end
	end

	if WritePos >= WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
	end
	buffer.writeu8(WriteBuf, WritePos, 0x5D)
	return WriteBuf, WritePos + 1, WriteCap
end

@native
function EncodeObject(
	Value: { [any]: any },
	Out: buffer,
	Pos: number,
	Cap: number,
	Depth: number
): (buffer, number, number)
	if Depth > MAX_DEPTH then
		error(EncodeError("maximum nesting depth exceeded"), 0)
	end

	local WriteBuf = Out
	local WriteCap = Cap
	local WritePos = Pos

	if WritePos >= WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
	end
	buffer.writeu8(WriteBuf, WritePos, 0x7B)
	WritePos += 1

	local NextDepth = Depth + 1
	local First = true
	for Key, Field in Value do
		if not First then
			if WritePos >= WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
			end
			buffer.writeu8(WriteBuf, WritePos, 0x2C)
			WritePos += 1
		end
		First = false

		local KeyType = type(Key)
		if KeyType == "string" then
			WriteBuf, WritePos, WriteCap = EncodeString(Key :: string, WriteBuf, WritePos, WriteCap)
		elseif KeyType == "number" then
			WriteBuf, WritePos, WriteCap = EncodeString(tostring(Key), WriteBuf, WritePos, WriteCap)
		else
			error(EncodeError(`JSON object keys must be strings or numbers, got {KeyType}`), 0)
		end

		if WritePos >= WriteCap then
			WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
		end
		buffer.writeu8(WriteBuf, WritePos, 0x3A)
		WritePos += 1

		local Kind = type(Field)
		if Kind == "string" then
			WriteBuf, WritePos, WriteCap = EncodeString(Field :: string, WriteBuf, WritePos, WriteCap)
		elseif Kind == "number" then
			WriteBuf, WritePos, WriteCap = EncodeNumber(Field :: number, WriteBuf, WritePos, WriteCap)
		elseif Kind == "boolean" then
			if Field then
				if WritePos + 4 > WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 4)
				end
				buffer.writeu32(WriteBuf, WritePos, 0x65757274)
				WritePos += 4
			else
				if WritePos + 5 > WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 5)
				end
				buffer.writeu32(WriteBuf, WritePos, 0x736C6166)
				buffer.writeu8(WriteBuf, WritePos + 4, 0x65)
				WritePos += 5
			end
		elseif Kind == "table" then
			if (Field :: { any })[1] ~= nil then
				WriteBuf, WritePos, WriteCap = EncodeArray(Field :: { any }, WriteBuf, WritePos, WriteCap, NextDepth)
			elseif next(Field :: { [any]: any }) == nil then
				if WritePos + 2 > WriteCap then
					WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 2)
				end
				buffer.writeu16(WriteBuf, WritePos, 0x5D5B)
				WritePos += 2
			else
				WriteBuf, WritePos, WriteCap = EncodeObject(Field :: { [any]: any }, WriteBuf, WritePos, WriteCap, NextDepth)
			end
		elseif Kind == "userdata" and Field == Null then
			if WritePos + 4 > WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 4)
			end
			buffer.writeu32(WriteBuf, WritePos, 0x6C6C756E)
			WritePos += 4
		else
			error(EncodeError(`cannot encode value of type {Kind}`), 0)
		end
	end

	if WritePos >= WriteCap then
		WriteBuf, WriteCap = GrowBuffer(WriteBuf, WritePos, 1)
	end
	buffer.writeu8(WriteBuf, WritePos, 0x7D)
	return WriteBuf, WritePos + 1, WriteCap
end

local function EncodeValue(Value: any, Out: buffer, Pos: number, Cap: number, Depth: number): (buffer, number, number)
	local Kind = type(Value)
	if Kind == "string" then
		return EncodeString(Value, Out, Pos, Cap)
	elseif Kind == "number" then
		return EncodeNumber(Value, Out, Pos, Cap)
	elseif Kind == "table" then
		if Value[1] ~= nil then
			return EncodeArray(Value, Out, Pos, Cap, Depth)
		end
		if next(Value) == nil then
			local WriteBuf = Out
			local WriteCap = Cap
			if Pos + 2 > WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 2)
			end
			buffer.writeu16(WriteBuf, Pos, 0x5D5B)
			return WriteBuf, Pos + 2, WriteCap
		end
		return EncodeObject(Value, Out, Pos, Cap, Depth)
	elseif Kind == "boolean" then
		local WriteBuf = Out
		local WriteCap = Cap
		if Value then
			if Pos + 4 > WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 4)
			end
			buffer.writeu32(WriteBuf, Pos, 0x65757274)
			return WriteBuf, Pos + 4, WriteCap
		else
			if Pos + 5 > WriteCap then
				WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 5)
			end
			buffer.writeu32(WriteBuf, Pos, 0x736C6166)
			buffer.writeu8(WriteBuf, Pos + 4, 0x65)
			return WriteBuf, Pos + 5, WriteCap
		end
	elseif Value == nil or (Kind == "userdata" and Value == Null) then
		local WriteBuf = Out
		local WriteCap = Cap
		if Pos + 4 > WriteCap then
			WriteBuf, WriteCap = GrowBuffer(WriteBuf, Pos, 4)
		end
		buffer.writeu32(WriteBuf, Pos, 0x6C6C756E)
		return WriteBuf, Pos + 4, WriteCap
	end

	error(EncodeError(`cannot encode value of type {Kind}`), 0)
end

-- ============================================================================
-- Public API
-- ============================================================================

@native
local function Decode(Input: string | buffer): any
	local Src: buffer
	local Limit: number

	if type(Input) == "string" then
		Limit = string.len(Input)
		if Limit <= MAX_CACHED_BUFFER then
			local Scratch = CachedDecodeInput
			if not Scratch or buffer.len(Scratch) < Limit then
				local Cap = INITIAL_OUTPUT_SIZE
				while Cap < Limit do
					Cap *= 2
				end
				Scratch = buffer.create(Cap)
				CachedDecodeInput = Scratch
			end
			Src = Scratch :: buffer
			buffer.writestring(Src, 0, Input)
		else
			Src = buffer.fromstring(Input)
		end
	elseif typeof(Input) == "buffer" then
		Src = Input
		Limit = buffer.len(Src)
	else
		error(`JSON.Decode expected a string or buffer, got {typeof(Input)}`, 2)
	end

	local Result, Cursor = ParseValue(Src, 0, Limit, 0)
	if Cursor < Limit and buffer.readu8(Src, Cursor) <= 0x20 then
		Cursor = SkipWhitespace(Src, Cursor, Limit)
	end
	if Cursor < Limit then
		error(ParseError(Cursor, "trailing data after JSON value"), 0)
	end

	return Result
end

@native
local function Encode(Value: any): string
	local Out = CachedEncodeOutput
	if not Out then
		Out = buffer.create(INITIAL_OUTPUT_SIZE)
		CachedEncodeOutput = Out
	end

	local WriteBuf, Length, Cap = EncodeValue(Value, Out :: buffer, 0, buffer.len(Out :: buffer), 0)
	if Cap <= MAX_CACHED_BUFFER then
		CachedEncodeOutput = WriteBuf
	end

	return buffer.readstring(WriteBuf, 0, Length)
end

local function ClearCaches(): ()
	CachedDecodeInput = nil
	CachedEncodeOutput = nil
	CachedEscapeScratch = nil
end

Lazy.RegisterCacheCleaner(ClearCaches)

return table.freeze({
	Decode = Decode,
	Encode = Encode,
	Null = Null,
	ClearCaches = ClearCaches,
})
