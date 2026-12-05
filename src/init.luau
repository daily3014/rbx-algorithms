--!strict
--!optimize 2

--[=[
	Algorithms: lazy entry point for rbx-algorithms.

	Requiring this module loads only the lightweight group proxies. Each group
	and algorithm is required on first index, or eagerly via Algorithms.Preload.
	Algorithms.ClearCaches releases cached lookup tables and scratch buffers in
	already-loaded modules without loading anything new.

	Return type: read-only Algorithms library table
	Example usage:
		local Algorithms = require(path.to.Algorithms)
		Algorithms.Preload({ "Checksums/*", "Encoding/JSON" })
		local Hash = Algorithms.Checksums.CRC32("Hello World")
--]=]

local Lazy = require("@self/Lazy")

local Groups: any = nil

local function PreloadAll(SubGroup: any)
	local Loaders = Lazy.GetLoaders(SubGroup)
	if not Loaders then
		return
	end
	for Name in Loaders do
		local Item = SubGroup[Name]
		if Lazy.IsGroup(Item) then
			PreloadAll(Item)
		end
	end
end

local function PreloadPath(Path: string)
	local Parts: { string } = {}
	for Part in string.gmatch(Path, "[^/]+") do
		table.insert(Parts, Part)
	end

	if #Parts < 2 then
		error(`{Path} is not a valid preload path`, 3)
	end

	local Current: any = Groups
	local CurrentPath = ""

	for Index, Part in Parts do
		if Index == 1 then
			Current = Current[Part]
			CurrentPath = Part
			continue
		end

		if Part == "*" then
			if Index ~= #Parts then
				error(`Wildcard must be last in preload path {Path}`, 3)
			end
			if not Lazy.IsGroup(Current) then
				error(`{CurrentPath} does not contain submodules`, 3)
			end
			PreloadAll(Current)
			return
		end

		if not Lazy.IsGroup(Current) then
			error(`{CurrentPath} is not a subgroup`, 3)
		end

		local NextValue = Current[Part]
		CurrentPath ..= `/{Part}`

		if Index == #Parts then
			if Lazy.IsGroup(NextValue) then
				error(`{CurrentPath} points to a subgroup; specify an algorithm or use *`, 3)
			end
			return
		end

		if not Lazy.IsGroup(NextValue) then
			error(`{CurrentPath} is an algorithm; expected a subgroup`, 3)
		end

		Current = NextValue
	end
end

local function Preload(Modules: { string }): ()
	for _, Path in Modules do
		PreloadPath(Path)
	end
end

local Library = Lazy.Extend("Algorithms", {
	Preload = Preload,
	ClearCaches = Lazy.ClearCaches,
}, {
	Checksums = function()
		return require("@self/Checksums")
	end,
	Compression = function()
		return require("@self/Compression")
	end,
	DataStructures = function()
		return require("@self/DataStructures")
	end,
	Encoding = function()
		return require("@self/Encoding")
	end,
	Pathfinding = function()
		return require("@self/Pathfinding")
	end,
	Search = function()
		return require("@self/Search")
	end,
	Sorting = function()
		return require("@self/Sorting")
	end,
	Spatial = function()
		return require("@self/Spatial")
	end,
})

Groups = Library

export type Algorithms = typeof(Library)

return Library
