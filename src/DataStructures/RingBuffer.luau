--!strict
--!optimize 2

--[=[
	RingBuffer: O(1) FIFO circular queue backed by a power-of-two array.

	Wrapping uses a bitmask instead of modulo. By default the buffer doubles on
	overflow; pass Fixed = true to reject writes when full instead of growing.
	Nil elements are not supported.

	Return type: the RingBuffer class
	Example usage:
		local Queue = RingBuffer.New(64)
		Queue:Push("PacketA")
		local Item = Queue:Pop()
--]=]

type RingBufferData<T> = {
	Items: { T },
	Head: number,
	Count: number,
	Capacity: number,
	Mask: number,
	Fixed: boolean,
}

type RingBufferImpl<T> = {
	__index: RingBufferImpl<T>,
	Push: (self: RingBuffer<T>, Value: T) -> boolean,
	PushBatch: (self: RingBuffer<T>, ...T) -> number,
	Pop: (self: RingBuffer<T>) -> T?,
	Peek: (self: RingBuffer<T>) -> T?,
	PeekBack: (self: RingBuffer<T>) -> T?,
	At: (self: RingBuffer<T>, Index: number) -> T?,
	Size: (self: RingBuffer<T>) -> number,
	GetCapacity: (self: RingBuffer<T>) -> number,
	IsEmpty: (self: RingBuffer<T>) -> boolean,
	IsFull: (self: RingBuffer<T>) -> boolean,
	Clear: (self: RingBuffer<T>) -> (),
	__iter: (self: RingBuffer<T>) -> ((RingBuffer<T>, number) -> (number?, T?), RingBuffer<T>, number),
}

export type RingBuffer<T> = setmetatable<RingBufferData<T>, RingBufferImpl<T>>

local DEFAULT_CAPACITY = 16

local function NextPowerOfTwo(Value: number): number
	if Value <= 1 then
		return 1
	end
	local Clamped = math.ceil(Value)
	return bit32.lshift(1, 32 - bit32.countlz(Clamped - 1))
end

local function Grow<T>(self: RingBufferData<T>)
	local OldCap = self.Capacity
	local NewCap = OldCap * 2
	local OldItems = self.Items
	local NewItems = table.create(NewCap) :: { T }
	local Head = self.Head
	local Mask = self.Mask
	local Count = self.Count

	for Offset = 0, Count - 1 do
		local OldSlot = bit32.band(Head + Offset, Mask) + 1
		NewItems[Offset + 1] = OldItems[OldSlot]
	end

	self.Items = NewItems
	self.Head = 0
	self.Capacity = NewCap
	self.Mask = NewCap - 1
end

local function Iterate<T>(self: RingBuffer<T>, LastIndex: number): (number?, T?)
	local NextIndex = LastIndex + 1
	if NextIndex > self.Count then
		return nil, nil
	end
	local Slot = bit32.band(self.Head + NextIndex - 1, self.Mask) + 1
	return NextIndex, self.Items[Slot]
end

local RingBuffer = {} :: RingBufferImpl<any>
RingBuffer.__index = RingBuffer

local function New<T>(InitialCapacity: number?, Fixed: boolean?): RingBuffer<T>
	local Requested = if InitialCapacity ~= nil then InitialCapacity else DEFAULT_CAPACITY
	if type(Requested) ~= "number" or Requested ~= Requested or Requested < 1 or Requested == math.huge then
		error(`RingBuffer.New expected a positive capacity, got {Requested}`, 2)
	end

	local Capacity = NextPowerOfTwo(Requested)
	local Data: RingBufferData<T> = {
		Items = table.create(Capacity),
		Head = 0,
		Count = 0,
		Capacity = Capacity,
		Mask = Capacity - 1,
		Fixed = Fixed == true,
	}

	return setmetatable(Data, RingBuffer) :: any
end

-- Typed as RingBufferData<T> so native code checks ttable instead of tuserdata
@native
local function Push<T>(self: RingBufferData<T>, Value: T): boolean
	if Value == nil then
		error("RingBuffer:Push does not accept nil values", 2)
	end

	local Count = self.Count
	if Count == self.Capacity then
		if self.Fixed then
			return false
		end
		Grow(self)
	end

	local Slot = bit32.band(self.Head + Count, self.Mask) + 1
	self.Items[Slot] = Value
	self.Count = Count + 1
	return true
end

function RingBuffer.PushBatch<T>(self: RingBuffer<T>, ...: T): number
	local ArgCount = select("#", ...)
	local Pushed = 0
	for Index = 1, ArgCount do
		local Value = select(Index, ...)
		if not Push(self, Value) then
			break
		end
		Pushed += 1
	end
	return Pushed
end

@native
local function Pop<T>(self: RingBufferData<T>): T?
	local Count = self.Count
	if Count == 0 then
		return nil
	end

	local Head = self.Head
	local Slot = Head + 1
	local Items = self.Items
	local Value = Items[Slot]
	Items[Slot] = nil :: any

	self.Head = bit32.band(Head + 1, self.Mask)
	self.Count = Count - 1
	return Value
end

@native
local function Peek<T>(self: RingBufferData<T>): T?
	if self.Count == 0 then
		return nil
	end
	return self.Items[self.Head + 1]
end

@native
local function PeekBack<T>(self: RingBufferData<T>): T?
	local Count = self.Count
	if Count == 0 then
		return nil
	end
	local Slot = bit32.band(self.Head + Count - 1, self.Mask) + 1
	return self.Items[Slot]
end

@native
local function At<T>(self: RingBufferData<T>, Index: number): T?
	if Index < 1 or Index > self.Count then
		return nil
	end
	local Slot = bit32.band(self.Head + Index - 1, self.Mask) + 1
	return self.Items[Slot]
end

@native
local function Size<T>(self: RingBufferData<T>): number
	return self.Count
end

@native
local function GetCapacity<T>(self: RingBufferData<T>): number
	return self.Capacity
end

@native
local function IsEmpty<T>(self: RingBufferData<T>): boolean
	return self.Count == 0
end

@native
local function IsFull<T>(self: RingBufferData<T>): boolean
	return self.Count == self.Capacity
end

function RingBuffer.Clear<T>(self: RingBuffer<T>): ()
	table.clear(self.Items)
	self.Head = 0
	self.Count = 0
end

function RingBuffer.__iter<T>(self: RingBuffer<T>)
	return Iterate, self, 0
end

RingBuffer.Push = Push :: any
RingBuffer.Pop = Pop :: any
RingBuffer.Peek = Peek :: any
RingBuffer.PeekBack = PeekBack :: any
RingBuffer.At = At :: any
RingBuffer.Size = Size :: any
RingBuffer.GetCapacity = GetCapacity :: any
RingBuffer.IsEmpty = IsEmpty :: any
RingBuffer.IsFull = IsFull :: any

return table.freeze({
	New = New,
})
