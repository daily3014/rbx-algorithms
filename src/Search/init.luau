--!strict
--!optimize 2

--[=[
	Search: lazy group exposing array, string, and fuzzy search algorithms
	(BinarySearch, FuzzySearch, StringSearch).

	Return type: read-only Search group table
	Example usage:
		local Index = Algorithms.Search.BinarySearch.Find(Sorted, 42)
--]=]

local Lazy = require("./Lazy")

local Search = Lazy.Group("Search", {
	BinarySearch = function()
		return require("@self/BinarySearch")
	end,
	FuzzySearch = function()
		return require("@self/FuzzySearch")
	end,
	StringSearch = function()
		return require("@self/StringSearch")
	end,
})

export type Search = typeof(Search)

return Search
