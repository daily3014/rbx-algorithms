--!strict
--!optimize 2

--[=[
	SlotMap: generational slot pool issuing stable numeric handles that reject
	stale accesses after removal and slot reuse.

	Handles pack (Generation * RADIX + Slot) in exact IEEE-754 double precision
	(RADIX = 2^20 = 1,048,576, supporting up to 1,048,575 live slots and 2^32
	generations per slot). Generations live in a u32 buffer; freed slots are
	recycled in O(1) via a free list. Nil values are not supported.

	Return type: the SlotMap class
	Example usage:
		local Pool = SlotMap.New(64)
		local Handle = Pool:Insert(Entity)
		local Value = Pool:Get(Handle)
		Pool:Remove(Handle)
--]=]

local RADIX = 1048576
local INV_RADIX = 1 / RADIX
local SLOT_MASK = RADIX - 1
local MAX_SLOTS = RADIX - 1
local DEFAULT_CAPACITY = 32

type SlotMapData<T> = {
	Items: { T },
	Generations: buffer,
	FreeSlots: { number },
	FreeCount: number,
	NextSlot: number,
	AliveCount: number,
	Capacity: number,
}

type SlotMapImpl<T> = {
	__index: SlotMapImpl<T>,
	Insert: (self: SlotMap<T>, Value: T) -> number,
	Get: (self: SlotMap<T>, Handle: number) -> T?,
	Set: (self: SlotMap<T>, Handle: number, Value: T) -> boolean,
	Remove: (self: SlotMap<T>, Handle: number) -> T?,
	IsValid: (self: SlotMap<T>, Handle: number) -> boolean,
	Size: (self: SlotMap<T>) -> number,
	Clear: (self: SlotMap<T>) -> (),
	__iter: (self: SlotMap<T>) -> ((SlotMap<T>, number) -> (number?, T?), SlotMap<T>, number),
}

export type SlotMap<T> = setmetatable<SlotMapData<T>, SlotMapImpl<T>>

type SlotMapClass = SlotMapImpl<any> & {
	New: <T>(InitialCapacity: number?) -> SlotMap<T>,
}

local function GrowGenerations<T>(self: SlotMapData<T>)
	local OldCap = self.Capacity
	local NewCap = math.min(MAX_SLOTS, OldCap * 2)
	if NewCap <= OldCap then
		error("SlotMap reached maximum slot capacity (1,048,575)", 3)
	end
	local Grown = buffer.create(bit32.lshift(NewCap + 1, 2))
	buffer.copy(Grown, 0, self.Generations, 0, bit32.lshift(OldCap + 1, 2))
	self.Generations = Grown
	self.Capacity = NewCap
end

local function Iterate<T>(self: SlotMap<T>, LastHandle: number): (number?, T?)
	local Items = self.Items
	local Generations = self.Generations
	local NextSlot = self.NextSlot
	local LastSlot = if LastHandle == 0 then 0 else LastHandle - math.floor(LastHandle * INV_RADIX) * RADIX
	local Slot = LastSlot + 1
	while Slot < NextSlot do
		local Value = Items[Slot]
		if Value ~= nil then
			local Gen = buffer.readu32(Generations, bit32.lshift(Slot, 2))
			return Gen * RADIX + Slot, Value
		end
		Slot += 1
	end
	return nil, nil
end

local SlotMap = {} :: SlotMapClass
SlotMap.__index = SlotMap

function SlotMap.New<T>(InitialCapacity: number?): SlotMap<T>
	local Cap = if InitialCapacity ~= nil then math.clamp(math.floor(InitialCapacity), 1, MAX_SLOTS) else DEFAULT_CAPACITY
	local Data: SlotMapData<T> = {
		Items = table.create(Cap) :: { T },
		Generations = buffer.create(bit32.lshift(Cap + 1, 2)),
		FreeSlots = table.create(Cap) :: { number },
		FreeCount = 0,
		NextSlot = 1,
		AliveCount = 0,
		Capacity = Cap,
	}
	return setmetatable(Data, SlotMap) :: any
end

@native
local function Insert<T>(self: SlotMapData<T>, Value: T): number
	if Value == nil then
		error("SlotMap:Insert does not accept nil values", 2)
	end

	local Slot: number
	local FreeCount = self.FreeCount
	if FreeCount > 0 then
		local FreeSlots = self.FreeSlots
		Slot = FreeSlots[FreeCount]
		self.FreeCount = FreeCount - 1
	else
		Slot = self.NextSlot
		if Slot > self.Capacity then
			GrowGenerations(self)
		end
		self.NextSlot = Slot + 1
	end

	local Generations = self.Generations
	local ByteOff = bit32.lshift(Slot, 2)
	local Gen = buffer.readu32(Generations, ByteOff)
	if Gen == 0 then
		Gen = 1
		buffer.writeu32(Generations, ByteOff, 1)
	end

	self.Items[Slot] = Value
	self.AliveCount += 1
	return Gen * RADIX + Slot
end

@native
local function Get<T>(self: SlotMapData<T>, Handle: number): T?
	local Gen = math.floor(Handle * INV_RADIX)
	local Slot = Handle - Gen * RADIX
	if Slot < 1 or Slot >= self.NextSlot or bit32.band(Slot, SLOT_MASK) ~= Slot then
		return nil
	end
	if buffer.readu32(self.Generations, bit32.lshift(Slot, 2)) ~= Gen then
		return nil
	end
	return self.Items[Slot]
end

@native
local function Set<T>(self: SlotMapData<T>, Handle: number, Value: T): boolean
	if Value == nil then
		error("SlotMap:Set does not accept nil values", 2)
	end
	local Gen = math.floor(Handle * INV_RADIX)
	local Slot = Handle - Gen * RADIX
	if Slot < 1 or Slot >= self.NextSlot or bit32.band(Slot, SLOT_MASK) ~= Slot then
		return false
	end
	if buffer.readu32(self.Generations, bit32.lshift(Slot, 2)) ~= Gen then
		return false
	end
	local Items = self.Items
	if Items[Slot] == nil then
		return false
	end
	Items[Slot] = Value
	return true
end

@native
local function Remove<T>(self: SlotMapData<T>, Handle: number): T?
	local Gen = math.floor(Handle * INV_RADIX)
	local Slot = Handle - Gen * RADIX
	if Slot < 1 or Slot >= self.NextSlot or bit32.band(Slot, SLOT_MASK) ~= Slot then
		return nil
	end
	local Generations = self.Generations
	local ByteOff = bit32.lshift(Slot, 2)
	if buffer.readu32(Generations, ByteOff) ~= Gen then
		return nil
	end

	local Items = self.Items
	local Value = Items[Slot]
	if Value == nil then
		return nil
	end

	Items[Slot] = nil :: any
	local NextGen = Gen + 1
	if NextGen > 0xFFFFFFFF then
		NextGen = 1
	end
	buffer.writeu32(Generations, ByteOff, NextGen)

	local FreeCount = self.FreeCount + 1
	self.FreeSlots[FreeCount] = Slot
	self.FreeCount = FreeCount
	self.AliveCount -= 1
	return Value
end

@native
local function IsValid<T>(self: SlotMapData<T>, Handle: number): boolean
	local Gen = math.floor(Handle * INV_RADIX)
	local Slot = Handle - Gen * RADIX
	if Slot < 1 or Slot >= self.NextSlot or bit32.band(Slot, SLOT_MASK) ~= Slot then
		return false
	end
	return buffer.readu32(self.Generations, bit32.lshift(Slot, 2)) == Gen and self.Items[Slot] ~= nil
end

@native
local function Size<T>(self: SlotMapData<T>): number
	return self.AliveCount
end

function SlotMap.Clear<T>(self: SlotMap<T>): ()
	local Generations = self.Generations
	local Items = self.Items
	local FreeSlots = self.FreeSlots
	local FreeCount = self.FreeCount
	for Slot = 1, self.NextSlot - 1 do
		if Items[Slot] ~= nil then
			Items[Slot] = nil :: any
			local ByteOff = bit32.lshift(Slot, 2)
			local NextGen = buffer.readu32(Generations, ByteOff) + 1
			if NextGen > 0xFFFFFFFF then
				NextGen = 1
			end
			buffer.writeu32(Generations, ByteOff, NextGen)
			FreeCount += 1
			FreeSlots[FreeCount] = Slot
		end
	end
	self.FreeCount = FreeCount
	self.AliveCount = 0
end

function SlotMap.__iter<T>(self: SlotMap<T>)
	return Iterate, self, 0
end

SlotMap.Insert = Insert :: any
SlotMap.Get = Get :: any
SlotMap.Set = Set :: any
SlotMap.Remove = Remove :: any
SlotMap.IsValid = IsValid :: any
SlotMap.Size = Size :: any

table.freeze(SlotMap)
return table.freeze({
	New = SlotMap.New,
})
