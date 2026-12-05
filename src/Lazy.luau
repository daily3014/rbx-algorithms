--!strict
--!optimize 2

--[=[
	Lazy: builds read-only module group tables whose members are required on
	first index via static loader functions, deriving exact read-only types
	from those loaders without duplicating type definitions.

	Also tracks module-registered cache cleaners so ClearCaches() can release
	lazy lookup tables and scratch buffers without loading untouched modules.

	Return type: the Lazy helper table
	Example usage:
		local Checksums = Lazy.Group("Checksums", {
			CRC32 = function() return require("@self/CRC32") end,
		})
--]=]

export type function Loaded(Loaders: type): type
	if not Loaders:is("table") then
		return types.never
	end

	local Result = types.newtable()
	for Key, Property in Loaders:properties() do
		local Loader = Property.read
		if not Loader or not Loader:is("function") then
			return types.never
		end

		local Returned = Loader:returns().head
		if not Returned or Returned[1] == nil then
			return types.never
		end

		Result:setreadproperty(Key, Returned[1])
	end

	return Result
end

export type function ReadOnlyMerge(Base: type, Loaders: type): type
	if not Base:is("table") or not Loaders:is("table") then
		return types.never
	end

	local Result = types.newtable()
	for Key, Property in Base:properties() do
		local ValueType = Property.read
		if ValueType then
			Result:setreadproperty(Key, ValueType)
		end
	end

	for Key, Property in Loaders:properties() do
		local Loader = Property.read
		if not Loader or not Loader:is("function") then
			return types.never
		end

		local Returned = Loader:returns().head
		if not Returned or Returned[1] == nil then
			return types.never
		end

		Result:setreadproperty(Key, Returned[1])
	end

	return Result
end

type LoaderMap = { [string]: () -> any }

local GroupLoaders: { [any]: LoaderMap } = setmetatable({} :: { [any]: LoaderMap }, { __mode = "k" })
local CacheCleaners: { () -> () } = {}

local Lazy = {}

function Lazy.Group<L>(Name: string, Loaders: L): Loaded<L>
	local LoaderTable: LoaderMap = Loaders :: any
	local Cache: { [string]: any } = {}

	local Proxy = setmetatable({}, {
		__index = function(_self: any, Key: any): any
			local Cached = Cache[Key]
			if Cached ~= nil then
				return Cached
			end

			local Loader = LoaderTable[Key]
			if not Loader then
				error(`{Key} is not a valid member of {Name}`, 2)
			end

			local Module = Loader()
			Cache[Key] = Module
			return Module
		end,
		__newindex = function(_self: any, Key: any)
			error(`{Name} is read-only; cannot assign '{Key}'`, 2)
		end,
	})

	GroupLoaders[Proxy] = LoaderTable
	return Proxy :: any
end

function Lazy.Extend<B, L>(Name: string, Base: B, Loaders: L): ReadOnlyMerge<B, L>
	local BaseTable: { [string]: any } = Base :: any
	local LoaderTable: LoaderMap = Loaders :: any
	local Cache: { [string]: any } = {}

	for Key, Value in BaseTable do
		Cache[Key] = Value
	end

	local Proxy = setmetatable({}, {
		__index = function(_self: any, Key: any): any
			local Cached = Cache[Key]
			if Cached ~= nil then
				return Cached
			end

			local Loader = LoaderTable[Key]
			if not Loader then
				error(`{Key} is not a valid member of {Name}`, 2)
			end

			local Module = Loader()
			Cache[Key] = Module
			return Module
		end,
		__newindex = function(_self: any, Key: any)
			error(`{Name} is read-only; cannot assign '{Key}'`, 2)
		end,
	})

	GroupLoaders[Proxy] = LoaderTable
	return Proxy :: any
end

function Lazy.IsGroup(Value: any): boolean
	return GroupLoaders[Value] ~= nil
end

function Lazy.GetLoaders(Group: any): LoaderMap?
	return GroupLoaders[Group]
end

function Lazy.RegisterCacheCleaner(Cleaner: () -> ()): ()
	table.insert(CacheCleaners, Cleaner)
end

function Lazy.ClearCaches(): ()
	for _, Cleaner in CacheCleaners do
		Cleaner()
	end
end

return table.freeze(Lazy)
