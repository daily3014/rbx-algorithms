--!strict
--!optimize 2

--[=[
	SinglyLinkedList: forward-linked list with O(1) PushFront, PushBack,
	PopFront, InsertAfter, and RemoveAfter.

	Empty links are stored as false rather than nil to avoid metatable fallback
	overhead. Supports generalized iteration via __iter.

	Return type: the SinglyLinkedList class
	Example usage:
		local List = SinglyLinkedList.New()
		local Node = List:PushBack("First")
		List:InsertAfter(Node, "Second")
		local Value = List:PopFront()
--]=]

export type Node<T> = {
	Value: T,
	Next: Node<T> | false,
}

type SinglyLinkedListData<T> = {
	Head: Node<T> | false,
	Tail: Node<T> | false,
	Count: number,
}

type SinglyLinkedListImpl<T> = {
	__index: SinglyLinkedListImpl<T>,
	PushFront: (self: SinglyLinkedList<T>, Value: T) -> Node<T>,
	PushBack: (self: SinglyLinkedList<T>, Value: T) -> Node<T>,
	PopFront: (self: SinglyLinkedList<T>) -> T?,
	PeekFront: (self: SinglyLinkedList<T>) -> T?,
	PeekBack: (self: SinglyLinkedList<T>) -> T?,
	InsertAfter: (self: SinglyLinkedList<T>, After: Node<T>, Value: T) -> Node<T>,
	RemoveAfter: (self: SinglyLinkedList<T>, After: Node<T>) -> T?,
	Size: (self: SinglyLinkedList<T>) -> number,
	IsEmpty: (self: SinglyLinkedList<T>) -> boolean,
	Clear: (self: SinglyLinkedList<T>) -> (),
	__iter: (self: SinglyLinkedList<T>) -> ((SinglyLinkedList<T>, Node<T> | false) -> (Node<T>?, T?), SinglyLinkedList<T>, false),
}

export type SinglyLinkedList<T> = setmetatable<SinglyLinkedListData<T>, SinglyLinkedListImpl<T>>

type SinglyLinkedListClass = SinglyLinkedListImpl<any> & {
	New: <T>() -> SinglyLinkedList<T>,
}

local function Iterate<T>(self: SinglyLinkedList<T>, Previous: Node<T> | false): (Node<T>?, T?)
	local Current = if Previous then Previous.Next else self.Head
	if not Current then
		return nil, nil
	end
	return Current, Current.Value
end

local SinglyLinkedList = {} :: SinglyLinkedListClass
SinglyLinkedList.__index = SinglyLinkedList

function SinglyLinkedList.New<T>(): SinglyLinkedList<T>
	local Data: SinglyLinkedListData<T> = {
		Head = false,
		Tail = false,
		Count = 0,
	}
	return setmetatable(Data, SinglyLinkedList) :: any
end

@native
local function PushFront<T>(self: SinglyLinkedListData<T>, Value: T): Node<T>
	local Head = self.Head
	local Created: Node<T> = { Value = Value, Next = Head }
	self.Head = Created
	if not Head then
		self.Tail = Created
	end
	self.Count += 1
	return Created
end

@native
local function PushBack<T>(self: SinglyLinkedListData<T>, Value: T): Node<T>
	local Created: Node<T> = { Value = Value, Next = false }
	local Tail = self.Tail
	if Tail then
		Tail.Next = Created
	else
		self.Head = Created
	end
	self.Tail = Created
	self.Count += 1
	return Created
end

@native
local function PopFront<T>(self: SinglyLinkedListData<T>): T?
	local Head = self.Head
	if not Head then
		return nil
	end

	local NextNode = Head.Next
	self.Head = NextNode
	if not NextNode then
		self.Tail = false
	end
	Head.Next = false
	self.Count -= 1
	return Head.Value
end

@native
local function PeekFront<T>(self: SinglyLinkedListData<T>): T?
	local Head = self.Head
	return if Head then Head.Value else nil
end

@native
local function PeekBack<T>(self: SinglyLinkedListData<T>): T?
	local Tail = self.Tail
	return if Tail then Tail.Value else nil
end

@native
local function InsertAfter<T>(self: SinglyLinkedListData<T>, After: Node<T>, Value: T): Node<T>
	local NextNode = After.Next
	local Created: Node<T> = { Value = Value, Next = NextNode }
	After.Next = Created
	if not NextNode then
		self.Tail = Created
	end
	self.Count += 1
	return Created
end

@native
local function RemoveAfter<T>(self: SinglyLinkedListData<T>, After: Node<T>): T?
	local Target = After.Next
	if not Target then
		return nil
	end

	local Following = Target.Next
	After.Next = Following
	if not Following then
		self.Tail = After
	end
	Target.Next = false
	self.Count -= 1
	return Target.Value
end

@native
local function Size<T>(self: SinglyLinkedListData<T>): number
	return self.Count
end

@native
local function IsEmpty<T>(self: SinglyLinkedListData<T>): boolean
	return self.Count == 0
end

function SinglyLinkedList.Clear<T>(self: SinglyLinkedList<T>): ()
	self.Head = false
	self.Tail = false
	self.Count = 0
end

function SinglyLinkedList.__iter<T>(self: SinglyLinkedList<T>)
	return Iterate, self, false
end

SinglyLinkedList.PushFront = PushFront :: any
SinglyLinkedList.PushBack = PushBack :: any
SinglyLinkedList.PopFront = PopFront :: any
SinglyLinkedList.PeekFront = PeekFront :: any
SinglyLinkedList.PeekBack = PeekBack :: any
SinglyLinkedList.InsertAfter = InsertAfter :: any
SinglyLinkedList.RemoveAfter = RemoveAfter :: any
SinglyLinkedList.Size = Size :: any
SinglyLinkedList.IsEmpty = IsEmpty :: any

table.freeze(SinglyLinkedList)
return table.freeze({
	New = SinglyLinkedList.New,
})
