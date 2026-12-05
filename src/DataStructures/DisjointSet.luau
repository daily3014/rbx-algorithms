--!strict
--!optimize 2

--[=[
	DisjointSet: buffer-backed Union-Find (1-indexed elements: 1 .. Count) with
	path halving and union by rank.

	Parent pointers live in a u32 buffer of size (Count + 1) * 4 so 1-based IDs
	index directly at bit32.lshift(Id, 2) without subtracting 1.

	Return type: the DisjointSet class
	Example usage:
		local Sets = DisjointSet.New(100)
		Sets:Union(1, 2)
		if Sets:Connected(1, 2) then ... end
--]=]

type DisjointSetData = {
	Parent: buffer,
	Rank: buffer,
	Count: number,
	Components: number,
}

type DisjointSetImpl = {
	__index: DisjointSetImpl,
	New: (Count: number) -> DisjointSet,
	Find: (self: DisjointSet, Element: number) -> number,
	Union: (self: DisjointSet, First: number, Second: number) -> boolean,
	Connected: (self: DisjointSet, First: number, Second: number) -> boolean,
	ComponentCount: (self: DisjointSet) -> number,
	Size: (self: DisjointSet) -> number,
	Reset: (self: DisjointSet) -> (),
}

export type DisjointSet = setmetatable<DisjointSetData, DisjointSetImpl>

@native
local function InitParents(Parent: buffer, Count: number): ()
	for Index = 1, Count do
		buffer.writeu32(Parent, bit32.lshift(Index, 2), Index)
	end
end

@native
local function FindRoot(Parent: buffer, Element: number): number
	local Current = Element
	while true do
		local CurrentOff = bit32.lshift(Current, 2)
		local Next = buffer.readu32(Parent, CurrentOff)
		if Next == Current then
			return Current
		end
		local Grand = buffer.readu32(Parent, bit32.lshift(Next, 2))
		buffer.writeu32(Parent, CurrentOff, Grand)
		Current = Grand
	end
end

local DisjointSet = {} :: DisjointSetImpl
DisjointSet.__index = DisjointSet

function DisjointSet.New(Count: number): DisjointSet
	if type(Count) ~= "number" or Count ~= Count or Count < 1 or Count == math.huge then
		error(`DisjointSet.New expected a positive element count, got {Count}`, 2)
	end

	local Elements = math.floor(Count)
	local Parent = buffer.create(bit32.lshift(Elements + 1, 2))
	local Rank = buffer.create(Elements + 1)
	InitParents(Parent, Elements)

	local Data: DisjointSetData = {
		Parent = Parent,
		Rank = Rank,
		Count = Elements,
		Components = Elements,
	}
	return setmetatable(Data, DisjointSet) :: DisjointSet
end

@native
local function Find(self: DisjointSetData, Element: number): number
	if Element < 1 or Element > self.Count or Element ~= Element then
		error(`DisjointSet.Find element {Element} out of bounds [1, {self.Count}]`, 2)
	end
	return FindRoot(self.Parent, Element)
end

@native
local function Union(self: DisjointSetData, First: number, Second: number): boolean
	if First < 1 or First > self.Count or First ~= First or Second < 1 or Second > self.Count or Second ~= Second then
		error(`DisjointSet.Union elements ({First}, {Second}) out of bounds [1, {self.Count}]`, 2)
	end
	local Parent = self.Parent
	local RootA = FindRoot(Parent, First)
	local RootB = FindRoot(Parent, Second)
	if RootA == RootB then
		return false
	end

	local Rank = self.Rank
	local RankA = buffer.readu8(Rank, RootA)
	local RankB = buffer.readu8(Rank, RootB)

	if RankA < RankB then
		buffer.writeu32(Parent, bit32.lshift(RootA, 2), RootB)
	elseif RankA > RankB then
		buffer.writeu32(Parent, bit32.lshift(RootB, 2), RootA)
	else
		buffer.writeu32(Parent, bit32.lshift(RootB, 2), RootA)
		buffer.writeu8(Rank, RootA, RankA + 1)
	end

	self.Components -= 1
	return true
end

@native
local function Connected(self: DisjointSetData, First: number, Second: number): boolean
	if First < 1 or First > self.Count or First ~= First or Second < 1 or Second > self.Count or Second ~= Second then
		error(`DisjointSet.Connected elements ({First}, {Second}) out of bounds [1, {self.Count}]`, 2)
	end
	local Parent = self.Parent
	return FindRoot(Parent, First) == FindRoot(Parent, Second)
end

@native
local function ComponentCount(self: DisjointSetData): number
	return self.Components
end

@native
local function Size(self: DisjointSetData): number
	return self.Count
end

function DisjointSet.Reset(self: DisjointSet): ()
	InitParents(self.Parent, self.Count)
	buffer.fill(self.Rank, 0, 0)
	self.Components = self.Count
end

DisjointSet.Find = Find :: any
DisjointSet.Union = Union :: any
DisjointSet.Connected = Connected :: any
DisjointSet.ComponentCount = ComponentCount :: any
DisjointSet.Size = Size :: any

table.freeze(DisjointSet)
return DisjointSet
