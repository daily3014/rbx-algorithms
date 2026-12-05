--!strict
--!optimize 2

--[=[
	DoublyLinkedList: circular sentinel doubly linked list with O(1) push, pop,
	middle removal, and MoveToFront / MoveToBack.

	A permanent sentinel node (Root) eliminates head/tail null branches on
	insert and unlink. Removing a node that is already unlinked is a no-op and
	returns false. Supports generalized iteration via __iter.

	Return type: the DoublyLinkedList class
	Example usage:
		local List = DoublyLinkedList.New()
		local Node = List:PushBack("Alpha")
		List:MoveToFront(Node)
		List:Remove(Node)
--]=]

export type Node<T> = {
	Value: T,
	Previous: Node<T> | false,
	Next: Node<T> | false,
}

type DoublyLinkedListData<T> = {
	Root: Node<T>,
	Count: number,
}

type DoublyLinkedListImpl<T> = {
	__index: DoublyLinkedListImpl<T>,
	PushFront: (self: DoublyLinkedList<T>, Value: T) -> Node<T>,
	PushBack: (self: DoublyLinkedList<T>, Value: T) -> Node<T>,
	PopFront: (self: DoublyLinkedList<T>) -> T?,
	PopBack: (self: DoublyLinkedList<T>) -> T?,
	PeekFront: (self: DoublyLinkedList<T>) -> T?,
	PeekBack: (self: DoublyLinkedList<T>) -> T?,
	InsertBefore: (self: DoublyLinkedList<T>, Anchor: Node<T>, Value: T) -> Node<T>,
	InsertAfter: (self: DoublyLinkedList<T>, Anchor: Node<T>, Value: T) -> Node<T>,
	Remove: (self: DoublyLinkedList<T>, Target: Node<T>) -> boolean,
	MoveToFront: (self: DoublyLinkedList<T>, Target: Node<T>) -> (),
	MoveToBack: (self: DoublyLinkedList<T>, Target: Node<T>) -> (),
	Size: (self: DoublyLinkedList<T>) -> number,
	IsEmpty: (self: DoublyLinkedList<T>) -> boolean,
	Clear: (self: DoublyLinkedList<T>) -> (),
	__iter: (self: DoublyLinkedList<T>) -> ((DoublyLinkedList<T>, Node<T> | false) -> (Node<T>?, T?), DoublyLinkedList<T>, false),
}

export type DoublyLinkedList<T> = setmetatable<DoublyLinkedListData<T>, DoublyLinkedListImpl<T>>

type DoublyLinkedListClass = DoublyLinkedListImpl<any> & {
	New: <T>() -> DoublyLinkedList<T>,
}

local function Iterate<T>(self: DoublyLinkedList<T>, Previous: Node<T> | false): (Node<T>?, T?)
	local Root = self.Root
	local Current = if Previous then Previous.Next else Root.Next
	if not Current or Current == Root then
		return nil, nil
	end
	return Current, Current.Value
end

local DoublyLinkedList = {} :: DoublyLinkedListClass
DoublyLinkedList.__index = DoublyLinkedList

function DoublyLinkedList.New<T>(): DoublyLinkedList<T>
	local Root: Node<T> = {
		Value = nil :: any,
		Previous = false,
		Next = false,
	}
	Root.Previous = Root
	Root.Next = Root

	local Data: DoublyLinkedListData<T> = {
		Root = Root,
		Count = 0,
	}
	return setmetatable(Data, DoublyLinkedList) :: any
end

@native
local function PushFront<T>(self: DoublyLinkedListData<T>, Value: T): Node<T>
	local Root = self.Root
	local First = Root.Next :: Node<T>
	local Created: Node<T> = {
		Value = Value,
		Previous = Root,
		Next = First,
	}
	Root.Next = Created
	First.Previous = Created
	self.Count += 1
	return Created
end

@native
local function PushBack<T>(self: DoublyLinkedListData<T>, Value: T): Node<T>
	local Root = self.Root
	local Last = Root.Previous :: Node<T>
	local Created: Node<T> = {
		Value = Value,
		Previous = Last,
		Next = Root,
	}
	Last.Next = Created
	Root.Previous = Created
	self.Count += 1
	return Created
end

@native
local function PopFront<T>(self: DoublyLinkedListData<T>): T?
	local Root = self.Root
	local First = Root.Next :: Node<T>
	if First == Root then
		return nil
	end

	local Second = First.Next :: Node<T>
	Root.Next = Second
	Second.Previous = Root
	First.Previous = false
	First.Next = false
	self.Count -= 1
	return First.Value
end

@native
local function PopBack<T>(self: DoublyLinkedListData<T>): T?
	local Root = self.Root
	local Last = Root.Previous :: Node<T>
	if Last == Root then
		return nil
	end

	local Before = Last.Previous :: Node<T>
	Before.Next = Root
	Root.Previous = Before
	Last.Previous = false
	Last.Next = false
	self.Count -= 1
	return Last.Value
end

@native
local function PeekFront<T>(self: DoublyLinkedListData<T>): T?
	local Root = self.Root
	local First = Root.Next :: Node<T>
	return if First ~= Root then First.Value else nil
end

@native
local function PeekBack<T>(self: DoublyLinkedListData<T>): T?
	local Root = self.Root
	local Last = Root.Previous :: Node<T>
	return if Last ~= Root then Last.Value else nil
end

@native
local function InsertBefore<T>(self: DoublyLinkedListData<T>, Anchor: Node<T>, Value: T): Node<T>
	local Before = Anchor.Previous :: Node<T>
	local Created: Node<T> = {
		Value = Value,
		Previous = Before,
		Next = Anchor,
	}
	Before.Next = Created
	Anchor.Previous = Created
	self.Count += 1
	return Created
end

@native
local function InsertAfter<T>(self: DoublyLinkedListData<T>, Anchor: Node<T>, Value: T): Node<T>
	local After = Anchor.Next :: Node<T>
	local Created: Node<T> = {
		Value = Value,
		Previous = Anchor,
		Next = After,
	}
	Anchor.Next = Created
	After.Previous = Created
	self.Count += 1
	return Created
end

@native
local function Remove<T>(self: DoublyLinkedListData<T>, Target: Node<T>): boolean
	local Previous = Target.Previous
	local NextNode = Target.Next
	if not Previous or not NextNode or Target == self.Root then
		return false
	end

	Previous.Next = NextNode
	NextNode.Previous = Previous
	Target.Previous = false
	Target.Next = false
	self.Count -= 1
	return true
end

@native
local function MoveToFront<T>(self: DoublyLinkedListData<T>, Target: Node<T>): ()
	local Root = self.Root
	if Target == Root or Target.Previous == Root then
		return
	end
	local Previous = Target.Previous
	local NextNode = Target.Next
	if not Previous or not NextNode then
		return
	end

	Previous.Next = NextNode
	NextNode.Previous = Previous

	local First = Root.Next :: Node<T>
	Target.Previous = Root
	Target.Next = First
	Root.Next = Target
	First.Previous = Target
end

@native
local function MoveToBack<T>(self: DoublyLinkedListData<T>, Target: Node<T>): ()
	local Root = self.Root
	if Target == Root or Target.Next == Root then
		return
	end
	local Previous = Target.Previous
	local NextNode = Target.Next
	if not Previous or not NextNode then
		return
	end

	Previous.Next = NextNode
	NextNode.Previous = Previous

	local Last = Root.Previous :: Node<T>
	Target.Previous = Last
	Target.Next = Root
	Last.Next = Target
	Root.Previous = Target
end

@native
local function Size<T>(self: DoublyLinkedListData<T>): number
	return self.Count
end

@native
local function IsEmpty<T>(self: DoublyLinkedListData<T>): boolean
	return self.Count == 0
end

function DoublyLinkedList.Clear<T>(self: DoublyLinkedList<T>): ()
	local Root = self.Root
	local Current = Root.Next
	while Current and Current ~= Root do
		local NextNode = Current.Next
		Current.Previous = false
		Current.Next = false
		Current = NextNode
	end
	Root.Previous = Root
	Root.Next = Root
	self.Count = 0
end

function DoublyLinkedList.__iter<T>(self: DoublyLinkedList<T>)
	return Iterate, self, false
end

DoublyLinkedList.PushFront = PushFront :: any
DoublyLinkedList.PushBack = PushBack :: any
DoublyLinkedList.PopFront = PopFront :: any
DoublyLinkedList.PopBack = PopBack :: any
DoublyLinkedList.PeekFront = PeekFront :: any
DoublyLinkedList.PeekBack = PeekBack :: any
DoublyLinkedList.InsertBefore = InsertBefore :: any
DoublyLinkedList.InsertAfter = InsertAfter :: any
DoublyLinkedList.Remove = Remove :: any
DoublyLinkedList.MoveToFront = MoveToFront :: any
DoublyLinkedList.MoveToBack = MoveToBack :: any
DoublyLinkedList.Size = Size :: any
DoublyLinkedList.IsEmpty = IsEmpty :: any

table.freeze(DoublyLinkedList)
return table.freeze({
	New = DoublyLinkedList.New,
})
