--!strict
local Bridge = require("./Bridge")
local IsCLI = Bridge.IsCLI
local Testing = require("./")

type TestVector = {
	Description: string,
	Input: any,

	Expected: any,
	FilteredInput: any?,
}

type ErrorTestVector = {
	Description: string,
	Input: any,

	Message: string,
}


type Groups = {
	Errors: {ErrorTestVector},
	[string]: {TestVector},
}

local Algorithm = require("../src/Encoding/JSON")

local function ValueMatches(Left: any, Right: any): boolean
	if type(Left) == "table" and type(Right) == "table" then
		if getmetatable(Right) ~= nil and getmetatable(Right) ~= getmetatable(Left) then
			return false
		end

		for Key, Value in Right do
			local LeftValue = Left[Key]

			if LeftValue == nil then
				return false
			end

			if type(Value) ~= type(LeftValue) then
				return false
			end

			if type(Value) == "table" and not ValueMatches(LeftValue, Value) then
				return false
			end

			if Value ~= LeftValue then
				return false
			end
		end

		return true
	end

	return Left == Right
end

local TestVectors: Groups = {
	Arrays = {
		{
			Description = "Arrays are encoded as JSON arrays",
			Input = {1, 2, 3},
			Expected = "[1,2,3]",
		},

		{
			Description = "Arrays can contain multiple types",
			Input = {1, "Hello World", Algorithm.Null},
			Expected = '[1,"Hello World",null]',
		},

		{
			Description = "Arrays ignore string keys",
			Input = {1, 2, 3, Foo = "Bar"},
			Expected = "[1,2,3]",
			FilteredInput = {1, 2, 3},
		},

		{
			Description = "Arrays ignore float keys",
			Input = {[1] = 1, [1.234] = 1.234},
			Expected = "[1]",
			FilteredInput = {[1] = 1},
		},

		{
			Description = "Arrays stop after first gap",
			Input = {[1] = 1, [3] = 3}, 
			Expected = "[1]",
			FilteredInput = {[1] = 1},
		}
	},

	Objects = {
		-- Ordering is finicky.

		{
			Description = "Objects are encoded as JSON objects",
			Input = {Foo = 1, Bar = 2, Baz = 3},
			Expected = '{"Baz":3,"Bar":2,"Foo":1}',
		},

		{
			Description = "Objects can contain multiple types",
			Input = {Foo = 1, Bar = "Hello World", Baz = Algorithm.Null},
			Expected = '{"Baz":null,"Bar":"Hello World","Foo":1}',
		},

		{
			Description = "Arrays are prioritized",
			Input = {Test = 1, Key = 2, Member = 3, "Hello World"},
			Expected = '["Hello World"]',
			FilteredInput = {"Hello World"},
		},

		{
			Description = "Negative indices are treated as keys",
			Input = {[-1] = 1},
			Expected = '{"-1":1}',
			FilteredInput = {["-1"] = 1},
		},
	},

	Types = {
		{
			Description = "Empty tables are treated as objects",
			Input = {},
			Expected = "[]",
		},

		{
			Description = "Strings are wrapped in double quotes",
			Input = "Hello World",
			Expected = '"Hello World"',
		},

		{
			Description = "Numbers are encoded as-is",
			Input = 12345,
			Expected = "12345",
		},

		{
			Description = "Booleans (true) are encoded as-is",
			Input = true,
			Expected = "true",
		},

		{
			Description = "Booleans (false) are encoded as-is",
			Input = false,
			Expected = "false",
		},

		{
			Description = "Null sentinel value works",
			Input = Algorithm.Null,
			Expected = "null",
		},

		{
			Description = "Nil is interpreted as null",
			Input = nil,
			Expected = "null",
			FilteredInput = Algorithm.Null,
		}
	},

	Numbers = {
		{
			Description = "Special numbers aren't encoded (inf)",
			Input = math.huge,
			Expected = false,
		},

		{
			Description = "Special numbers aren't encoded (NaN)",
			Input = math.nan,
			Expected = false,
		},
	},

	Errors = {
		{
			Description = "Number with trailing dot",
			Input = "123.",
			Message = "expected digit after decimal point"
		},

		{
			Description = "Number with multiple dots",
			Input = "123.2.",
			Message = "trailing data after JSON value"
		},

		{
			Description = "Number with unfinished exponent",
			Input = "123e",
			Message = "expected digit in exponent"
		},

		{
			Description = "Number with unfinished negative exponent",
			Input = "123e-",
			Message = "expected digit in exponent"
		},

		{
			Description = "Number with unfinished positive exponent",
			Input = "123e+",
			Message = "expected digit in exponent"
		},

		{
			Description = "Number with trailing dot after exponent",
			Input = "123e1.",
			Message = "trailing data after JSON value"
		},

		{
			Description = "Number with trailing dot after negative exponent",
			Input = "123e-1.",
			Message = "trailing data after JSON value"
		},

		{
			Description = "Number with trailing dot after positive exponent",
			Input = "123e+1.",
			Message = "trailing data after JSON value"
		},

		{
			Description = "Number with double minus",
			Input = "--123",
			Message = "invalid number"
		},

		{
			Description = "Number with plus sign",
			Input = "+123",
			Message = "unexpected character"
		},

		{
			Description = "Unfinished string",
			Input = '"Hello',
			Message = "unterminated string"
		},

		{
			Description = "Escaping closing quote",
			Input = '"Hello\\"',
			Message = "unterminated string"
		},

		{
			Description = "Unescaped control character in string",
			Input = '"Hello\nWorld"',
			Message = "invalid control character in string"
		},

		{
			Description = "Lone high surrogate",
			Input = '"\\uD800"',
			Message = "expected low surrogate"
		},

		{
			Description = "Lone low surrogate",
			Input = '"\\uDC00"',
			Message = "unexpected low surrogate"
		},

		{
			Description = "Leading zero in number",
			Input = "01",
			Message = "trailing data after JSON value"
		},

		{
			Description = "Literals",
			Input = 'hello',
			Message = "unexpected character"
		},
	}
}

local function DoTest(Test: TestVector)
	Testing.Test(Test.Description, function()
		local Success, Result = pcall(Algorithm.Encode, Test.Input)
		if type(Test.Expected) == "boolean" then
			return Testing.Expect(Success).ToBe(Test.Expected)
		end

		Testing.Expect(Result).ToBe(Test.Expected)

		local DecodeSuccess, DecodeResult = pcall(Algorithm.Decode, Result)
		Testing.Expect(DecodeSuccess).ToBeTruthy()

		local ExpectedValue = if Test.FilteredInput ~= nil
			then Test.FilteredInput
			else Test.Input
			
		Testing.Expect(ValueMatches(DecodeResult, ExpectedValue)).ToBeTruthy()
	end)
end

local function DoErrorTest(Test: ErrorTestVector)
	Testing.Test(Test.Description, function()
		local DecodeSuccess, DecodeResult = pcall(Algorithm.Decode, Test.Input)

		Testing.Expect(DecodeSuccess).ToBeFalsy()
		Testing.Expect(DecodeResult).ToContain(Test.Message)
	end)
end

local function TestGroup(Name: string, Group: {TestVector})
	Testing.Describe(Name, function()
		for _, Test in Group do
			if Name == "Errors" then
				DoErrorTest(Test :: ErrorTestVector)
				continue
			end

			DoTest(Test)
		end
	end)
end

Testing.Describe("JSON", function()
	for Name, Group in TestVectors do
		TestGroup(Name, Group)
	end

	Testing.Describe("Escapes, Unicode, Numbers, Buffers", function()
		Testing.Test("Escapes roundtrip", function()
			local Original = 'Line1\nLine2\t"Quoted"\\Slash\r\b\f\001\031'
			local Encoded = Algorithm.Encode(Original)
			Testing.Expect(Encoded).ToBe('"Line1\\nLine2\\t\\"Quoted\\"\\\\Slash\\r\\b\\f\\u0001\\u001f"')
			Testing.Expect(Algorithm.Decode(Encoded)).ToBe(Original)
		end)

		Testing.Test("Unicode and surrogate pairs", function()
			local Decoded = Algorithm.Decode('"\\u0041\\u00e9\\u4e2d\\uD83D\\uDE00"')
			Testing.Expect(Decoded).ToBe("A\xC3\xA9\xE4\xB8\xAD\xF0\x9F\x98\x80")
		end)

		Testing.Test("Numbers and decimals roundtrip", function()
			local Values = { 0, -1, 7, 42, 999, 1000, 12345, 99999999, -99999999, 100000000, 9007199254740991, 0.125, -3.141592653589793, 1e-10, 1.5e20, 1e30 }
			local Encoded = Algorithm.Encode(Values)
			local Decoded = Algorithm.Decode(Encoded)
			for Index, Expected in Values do
				Testing.Expect(Decoded[Index]).ToBe(Expected)
			end
		end)

		Testing.Test("Pretty-printed JSON from buffer", function()
			local Input = buffer.fromstring('{\n\t"ok": true,\r\n\t"list": [ 1, false, null, "hi" ]\n}')
			local Decoded = Algorithm.Decode(Input)
			Testing.Expect(Decoded.ok).ToBe(true)
			Testing.Expect(Decoded.list[1]).ToBe(1)
			Testing.Expect(Decoded.list[2]).ToBe(false)
			Testing.Expect(Decoded.list[3]).ToBe(Algorithm.Null)
			Testing.Expect(Decoded.list[4]).ToBe("hi")
		end)

		Testing.Test("ClearCaches leaves encode/decode working", function()
			Algorithm.ClearCaches()
			Testing.Expect(Algorithm.Decode(Algorithm.Encode({ A = 1, B = "ok" })).B).ToBe("ok")
		end)
	end)
end)

return 0