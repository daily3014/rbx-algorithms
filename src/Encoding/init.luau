--!strict
--!optimize 2

--[=[
	Encoding: lazy group exposing data encoding algorithms (Base64,
	Hexadecimal, JSON, MessagePack).

	Return type: read-only Encoding group table
	Example usage:
		local Value = Algorithms.Encoding.JSON.Decode('{"ok":true}')
--]=]

local Lazy = require("./Lazy")

local Encoding = Lazy.Group("Encoding", {
	Base64 = function()
		return require("@self/Base64")
	end,
	Hexadecimal = function()
		return require("@self/Hexadecimal")
	end,
	JSON = function()
		return require("@self/JSON")
	end,
	MessagePack = function()
		return require("@self/MessagePack")
	end,
})

export type Encoding = typeof(Encoding)

return Encoding
