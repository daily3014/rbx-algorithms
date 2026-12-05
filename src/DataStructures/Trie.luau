--!strict
--!optimize 2

--[=[
	Trie: byte-keyed prefix tree supporting O(L) insert, lookup, removal, and
	prefix collection for autocomplete and command routing.

	Removing a key prunes empty ancestor branches so memory stays proportional
	to live keys.

	Return type: the Trie class
	Example usage:
		local Commands = Trie.New()
		Commands:Insert("teleport", OnTeleport)
		local Matches = Commands:CollectPrefix("tele")
--]=]

export type Entry<T> = {
	Key: string,
	Value: T,
}

type TrieNode<T> = {
	Children: { [number]: TrieNode<T> },
	ChildCount: number,
	HasValue: boolean,
	Value: T?,
}

type TrieData<T> = {
	Root: TrieNode<T>,
	Count: number,
}

type TrieImpl<T> = {
	__index: TrieImpl<T>,
	Insert: (self: Trie<T>, Key: string, Value: T) -> (),
	Get: (self: Trie<T>, Key: string) -> T?,
	Has: (self: Trie<T>, Key: string) -> boolean,
	HasPrefix: (self: Trie<T>, Prefix: string) -> boolean,
	Remove: (self: Trie<T>, Key: string) -> boolean,
	CollectPrefix: (self: Trie<T>, Prefix: string, MaxResults: number?) -> { Entry<T> },
	Size: (self: Trie<T>) -> number,
	Clear: (self: Trie<T>) -> (),
}

export type Trie<T> = setmetatable<TrieData<T>, TrieImpl<T>>

type TrieClass = TrieImpl<any> & {
	New: <T>() -> Trie<T>,
}

local function MakeNode<T>(): TrieNode<T>
	return {
		Children = {},
		ChildCount = 0,
		HasValue = false,
		Value = nil,
	}
end

local function CollectRecursive<T>(
	Node: TrieNode<T>,
	Prefix: string,
	Results: { Entry<T> },
	MaxResults: number
)
	if #Results >= MaxResults then
		return
	end
	if Node.HasValue then
		table.insert(Results, { Key = Prefix, Value = Node.Value :: T })
		if #Results >= MaxResults then
			return
		end
	end
	for Byte, Child in Node.Children do
		CollectRecursive(Child, Prefix .. string.char(Byte), Results, MaxResults)
		if #Results >= MaxResults then
			return
		end
	end
end

local Trie = {} :: TrieClass
Trie.__index = Trie

function Trie.New<T>(): Trie<T>
	local Data: TrieData<T> = {
		Root = MakeNode(),
		Count = 0,
	}
	return setmetatable(Data, Trie) :: any
end

@native
local function Insert<T>(self: TrieData<T>, Key: string, Value: T): ()
	local Current = self.Root
	local Len = string.len(Key)
	for Index = 1, Len do
		local Byte = string.byte(Key, Index)
		local Children = Current.Children
		local NextNode = Children[Byte]
		if not NextNode then
			NextNode = {
				Children = {},
				ChildCount = 0,
				HasValue = false,
				Value = nil,
			}
			Children[Byte] = NextNode
			Current.ChildCount += 1
		end
		Current = NextNode
	end

	if not Current.HasValue then
		Current.HasValue = true
		self.Count += 1
	end
	Current.Value = Value
end

@native
local function FindNode<T>(Root: TrieNode<T>, Key: string): TrieNode<T>?
	local Current = Root
	local Len = string.len(Key)
	for Index = 1, Len do
		local NextNode = Current.Children[string.byte(Key, Index)]
		if not NextNode then
			return nil
		end
		Current = NextNode
	end
	return Current
end

@native
local function Get<T>(self: TrieData<T>, Key: string): T?
	local Node = FindNode(self.Root, Key)
	if not Node or not Node.HasValue then
		return nil
	end
	return Node.Value
end

@native
local function Has<T>(self: TrieData<T>, Key: string): boolean
	local Node = FindNode(self.Root, Key)
	return Node ~= nil and Node.HasValue
end

@native
local function HasPrefix<T>(self: TrieData<T>, Prefix: string): boolean
	return FindNode(self.Root, Prefix) ~= nil
end

function Trie.Remove<T>(self: Trie<T>, Key: string): boolean
	local Len = string.len(Key)
	local PathNodes: { TrieNode<T> } = table.create(Len + 1) :: { TrieNode<T> }
	local PathBytes: { number } = table.create(Len) :: { number }

	local Current = self.Root
	PathNodes[1] = Current
	for Index = 1, Len do
		local Byte = string.byte(Key, Index)
		local NextNode = Current.Children[Byte]
		if not NextNode then
			return false
		end
		PathBytes[Index] = Byte
		Current = NextNode
		PathNodes[Index + 1] = Current
	end

	if not Current.HasValue then
		return false
	end

	Current.HasValue = false
	Current.Value = nil
	self.Count -= 1

	for Index = Len, 1, -1 do
		local Node = PathNodes[Index + 1]
		if Node.HasValue or Node.ChildCount > 0 then
			break
		end
		local Parent = PathNodes[Index]
		Parent.Children[PathBytes[Index]] = nil
		Parent.ChildCount -= 1
	end

	return true
end

function Trie.CollectPrefix<T>(self: Trie<T>, Prefix: string, MaxResults: number?): { Entry<T> }
	local Limit = if MaxResults ~= nil then MaxResults else math.huge
	local Results: { Entry<T> } = {}
	if Limit <= 0 then
		return Results
	end
	local StartNode = FindNode(self.Root, Prefix)
	if not StartNode then
		return Results
	end
	CollectRecursive(StartNode, Prefix, Results, Limit)
	return Results
end

@native
local function Size<T>(self: TrieData<T>): number
	return self.Count
end

function Trie.Clear<T>(self: Trie<T>): ()
	self.Root = MakeNode()
	self.Count = 0
end

Trie.Insert = Insert :: any
Trie.Get = Get :: any
Trie.Has = Has :: any
Trie.HasPrefix = HasPrefix :: any
Trie.Size = Size :: any

table.freeze(Trie)
return table.freeze({
	New = Trie.New,
})
