--!strict
--!optimize 2

--[=[
	BinaryHeap: numeric-priority min-heap stored as parallel Item and Priority
	columns with zero per-entry table allocations and no comparator callback
	overhead.

	Push and Pop run in O(log n) using integer bit-shift index arithmetic.
	Negate priorities to use as a max-heap.

	Return type: the BinaryHeap class
	Example usage:
		local Heap = BinaryHeap.New(64)
		Heap:Push("TaskA", 10)
		Heap:Push("TaskB", 2)
		local Item, Priority = Heap:Pop()
--]=]

type BinaryHeapData<T> = {
	Items: { T },
	Priorities: { number },
	Count: number,
}

type BinaryHeapImpl<T> = {
	__index: BinaryHeapImpl<T>,
	Push: (self: BinaryHeap<T>, Item: T, Priority: number) -> (),
	Pop: (self: BinaryHeap<T>) -> (T?, number?),
	Peek: (self: BinaryHeap<T>) -> (T?, number?),
	ReplaceTop: (self: BinaryHeap<T>, Item: T, Priority: number) -> (T?, number?),
	Size: (self: BinaryHeap<T>) -> number,
	IsEmpty: (self: BinaryHeap<T>) -> boolean,
	Clear: (self: BinaryHeap<T>) -> (),
}

export type BinaryHeap<T> = setmetatable<BinaryHeapData<T>, BinaryHeapImpl<T>>

type BinaryHeapClass = BinaryHeapImpl<any> & {
	New: <T>(InitialCapacity: number?) -> BinaryHeap<T>,
}

local DEFAULT_CAPACITY = 32

local BinaryHeap = {} :: BinaryHeapClass
BinaryHeap.__index = BinaryHeap

function BinaryHeap.New<T>(InitialCapacity: number?): BinaryHeap<T>
	local Capacity = if InitialCapacity ~= nil then math.max(1, math.floor(InitialCapacity)) else DEFAULT_CAPACITY
	local Data: BinaryHeapData<T> = {
		Items = table.create(Capacity) :: { T },
		Priorities = table.create(Capacity) :: { number },
		Count = 0,
	}
	return setmetatable(Data, BinaryHeap) :: any
end

@native
local function Push<T>(self: BinaryHeapData<T>, Item: T, Priority: number): ()
	local Items = self.Items
	local Priorities = self.Priorities
	local Index = self.Count + 1
	self.Count = Index

	while Index > 1 do
		local Parent = bit32.rshift(Index, 1)
		local ParentPriority: number = Priorities[Parent]
		if Priority >= ParentPriority then
			break
		end
		Items[Index] = Items[Parent]
		Priorities[Index] = ParentPriority
		Index = Parent
	end

	Items[Index] = Item
	Priorities[Index] = Priority
end

@native
local function Pop<T>(self: BinaryHeapData<T>): (T?, number?)
	local Count = self.Count
	if Count == 0 then
		return nil, nil
	end

	local Items = self.Items
	local Priorities = self.Priorities
	local TopItem = Items[1]
	local TopPriority = Priorities[1]

	local LastItem = Items[Count]
	local LastPriority: number = Priorities[Count]
	Items[Count] = nil :: any
	Priorities[Count] = nil :: any

	local NewCount = Count - 1
	self.Count = NewCount

	if NewCount > 0 then
		local Index = 1
		local Half = bit32.rshift(NewCount, 1)
		while Index <= Half do
			local Child = bit32.lshift(Index, 1)
			local ChildPriority: number = Priorities[Child]
			local Right = Child + 1
			if Right <= NewCount then
				local RightPriority: number = Priorities[Right]
				if RightPriority < ChildPriority then
					Child = Right
					ChildPriority = RightPriority
				end
			end
			if LastPriority <= ChildPriority then
				break
			end
			Items[Index] = Items[Child]
			Priorities[Index] = ChildPriority
			Index = Child
		end
		Items[Index] = LastItem
		Priorities[Index] = LastPriority
	end

	return TopItem, TopPriority
end

@native
local function ReplaceTop<T>(self: BinaryHeapData<T>, Item: T, Priority: number): (T?, number?)
	local Count = self.Count
	if Count == 0 then
		Push(self, Item, Priority)
		return nil, nil
	end

	local Items = self.Items
	local Priorities = self.Priorities
	local TopItem = Items[1]
	local TopPriority = Priorities[1]

	local Index = 1
	local Half = bit32.rshift(Count, 1)
	while Index <= Half do
		local Child = bit32.lshift(Index, 1)
		local ChildPriority: number = Priorities[Child]
		local Right = Child + 1
		if Right <= Count then
			local RightPriority: number = Priorities[Right]
			if RightPriority < ChildPriority then
				Child = Right
				ChildPriority = RightPriority
			end
		end
		if Priority <= ChildPriority then
			break
		end
		Items[Index] = Items[Child]
		Priorities[Index] = ChildPriority
		Index = Child
	end

	Items[Index] = Item
	Priorities[Index] = Priority
	return TopItem, TopPriority
end

@native
local function Peek<T>(self: BinaryHeapData<T>): (T?, number?)
	if self.Count == 0 then
		return nil, nil
	end
	return self.Items[1], self.Priorities[1]
end

@native
local function Size<T>(self: BinaryHeapData<T>): number
	return self.Count
end

@native
local function IsEmpty<T>(self: BinaryHeapData<T>): boolean
	return self.Count == 0
end

function BinaryHeap.Clear<T>(self: BinaryHeap<T>): ()
	table.clear(self.Items)
	table.clear(self.Priorities)
	self.Count = 0
end

BinaryHeap.Push = Push :: any
BinaryHeap.Pop = Pop :: any
BinaryHeap.ReplaceTop = ReplaceTop :: any
BinaryHeap.Peek = Peek :: any
BinaryHeap.Size = Size :: any
BinaryHeap.IsEmpty = IsEmpty :: any

table.freeze(BinaryHeap)
return table.freeze({
	New = BinaryHeap.New,
})
