--!strict
--!optimize 2

--[=[
	LRUCache: O(1) least-recently-used cache combining a hash map with a
	circular sentinel doubly linked list.

	Evicted nodes are recycled in place so steady-state Put operations allocate
	no tables. Nil values are not supported.

	Return type: the LRUCache class
	Example usage:
		local Cache = LRUCache.New(128)
		Cache:Set("User:1", Profile)
		local Profile = Cache:Get("User:1")
--]=]

type Node<K, V> = {
	Key: K,
	Value: V,
	Previous: Node<K, V>,
	Next: Node<K, V>,
}

type LRUCacheData<K, V> = {
	Root: Node<K, V>,
	Map: { [K]: Node<K, V> },
	Count: number,
	Capacity: number,
}

type LRUCacheImpl<K, V> = {
	__index: LRUCacheImpl<K, V>,
	Get: (self: LRUCache<K, V>, Key: K) -> V?,
	Peek: (self: LRUCache<K, V>, Key: K) -> V?,
	Has: (self: LRUCache<K, V>, Key: K) -> boolean,
	Set: (self: LRUCache<K, V>, Key: K, Value: V) -> (),
	Delete: (self: LRUCache<K, V>, Key: K) -> boolean,
	Size: (self: LRUCache<K, V>) -> number,
	GetCapacity: (self: LRUCache<K, V>) -> number,
	Clear: (self: LRUCache<K, V>) -> (),
}

export type LRUCache<K, V> = setmetatable<LRUCacheData<K, V>, LRUCacheImpl<K, V>>

type LRUCacheClass = LRUCacheImpl<any, any> & {
	New: <K, V>(Capacity: number) -> LRUCache<K, V>,
}

local LRUCache = {} :: LRUCacheClass
LRUCache.__index = LRUCache

function LRUCache.New<K, V>(Capacity: number): LRUCache<K, V>
	if type(Capacity) ~= "number" or Capacity ~= Capacity or Capacity < 1 or Capacity == math.huge then
		error(`LRUCache.New expected a positive capacity, got {Capacity}`, 2)
	end

	local Root: any = {
		Key = nil,
		Value = nil,
		Previous = nil,
		Next = nil,
	}
	Root.Previous = Root
	Root.Next = Root

	local Data: LRUCacheData<K, V> = {
		Root = Root,
		Map = {},
		Count = 0,
		Capacity = math.floor(Capacity),
	}
	return setmetatable(Data, LRUCache) :: any
end

@native
local function MoveToFront<K, V>(Root: Node<K, V>, Entry: Node<K, V>)
	if Entry.Previous == Root then
		return
	end
	local Previous = Entry.Previous
	local NextNode = Entry.Next
	Previous.Next = NextNode
	NextNode.Previous = Previous

	local First = Root.Next
	Entry.Previous = Root
	Entry.Next = First
	Root.Next = Entry
	First.Previous = Entry
end

@native
local function Get<K, V>(self: LRUCacheData<K, V>, Key: K): V?
	local Entry = self.Map[Key]
	if not Entry then
		return nil
	end
	MoveToFront(self.Root, Entry)
	return Entry.Value
end

@native
local function Peek<K, V>(self: LRUCacheData<K, V>, Key: K): V?
	local Entry = self.Map[Key]
	return if Entry then Entry.Value else nil
end

@native
local function Has<K, V>(self: LRUCacheData<K, V>, Key: K): boolean
	return self.Map[Key] ~= nil
end

@native
local function Set<K, V>(self: LRUCacheData<K, V>, Key: K, Value: V): ()
	if type(Value) == "nil" then
		error("LRUCache:Set does not accept nil values", 2)
	end

	local Stored: V = Value :: any
	local Map = self.Map
	local Root = self.Root
	local Existing = Map[Key]
	if Existing then
		Existing.Value = Stored
		MoveToFront(Root, Existing)
		return
	end

	local Count = self.Count
	if Count >= self.Capacity then
		-- Recycle the least-recently-used tail node in place (zero allocation)
		local Evicted = Root.Previous
		Map[Evicted.Key] = nil :: any
		Evicted.Key = Key
		Evicted.Value = Stored
		Map[Key] = Evicted
		MoveToFront(Root, Evicted)
		return
	end

	local First = Root.Next
	local Created: Node<K, V> = {
		Key = Key,
		Value = Stored,
		Previous = Root,
		Next = First,
	}
	Root.Next = Created
	First.Previous = Created
	Map[Key] = Created
	self.Count = Count + 1
end

@native
local function Delete<K, V>(self: LRUCacheData<K, V>, Key: K): boolean
	local Map = self.Map
	local Entry = Map[Key]
	if not Entry then
		return false
	end

	Map[Key] = nil :: any
	local Previous = Entry.Previous
	local NextNode = Entry.Next
	Previous.Next = NextNode
	NextNode.Previous = Previous
	self.Count -= 1
	return true
end

@native
local function Size<K, V>(self: LRUCacheData<K, V>): number
	return self.Count
end

@native
local function GetCapacity<K, V>(self: LRUCacheData<K, V>): number
	return self.Capacity
end

function LRUCache.Clear<K, V>(self: LRUCache<K, V>): ()
	table.clear(self.Map)
	local Root = self.Root
	Root.Previous = Root
	Root.Next = Root
	self.Count = 0
end

LRUCache.Get = Get :: any
LRUCache.Peek = Peek :: any
LRUCache.Has = Has :: any
LRUCache.Set = Set :: any
LRUCache.Delete = Delete :: any
LRUCache.Size = Size :: any
LRUCache.GetCapacity = GetCapacity :: any

table.freeze(LRUCache)
return table.freeze({
	New = LRUCache.New,
})
