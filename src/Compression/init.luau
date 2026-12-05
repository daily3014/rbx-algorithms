--!strict
--!optimize 2

--[=[
	Compression: lazy group exposing compression algorithms (LZ4).

	Return type: read-only Compression group table
	Example usage:
		local Compressed = Algorithms.Compression.LZ4.Compress(Payload)
--]=]

local Lazy = require("./Lazy")

local Compression = Lazy.Group("Compression", {
	LZ4 = function()
		return require("@self/LZ4")
	end,
})

export type Compression = typeof(Compression)

return Compression
