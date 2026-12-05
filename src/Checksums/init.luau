--!strict
--!optimize 2

--[=[
	Checksums: lazy group exposing checksum algorithms (Adler32, CRC32).

	Return type: read-only Checksums group table
	Example usage:
		local Hash = Algorithms.Checksums.CRC32("Hello World")
--]=]

local Lazy = require("./Lazy")

local Checksums = Lazy.Group("Checksums", {
	Adler32 = function()
		return require("@self/Adler32")
	end,
	CRC32 = function()
		return require("@self/CRC32")
	end,
})

export type Checksums = typeof(Checksums)

return Checksums
