--!strict
--!optimize 2

--[=[
	Sorting: lazy group exposing high-throughput sorting algorithms (RadixSort).

	Return type: read-only Sorting group table
	Example usage:
		Algorithms.Sorting.RadixSort.SortF32(DepthBuffer)
--]=]

local Lazy = require("./Lazy")

local Sorting = Lazy.Group("Sorting", {
	RadixSort = function()
		return require("@self/RadixSort")
	end,
})

export type Sorting = typeof(Sorting)

return Sorting
