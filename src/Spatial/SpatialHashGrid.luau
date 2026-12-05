--!strict
--!optimize 2

--[=[
	SpatialHashGrid: 3D uniform grid keyed directly by integer cell vectors
	(vector.create(cx, cy, cz)) for collision-free O(1) cell lookup, O(1)
	swap-and-pop removal, and fast broad-phase sphere/AABB queries.

	Return type: { New: <T>(CellSize: number) -> SpatialHashGrid<T> }
	Example usage:
		local Grid = SpatialHashGrid.New(16)
		Grid:Insert(Enemy, vector.create(10, 0, 20))
		local Nearby = Grid:QueryRadius(vector.create(12, 0, 18), 25)
--]=]

type CellBucket<T> = {
	Items: { T },
	Positions: { vector },
	Count: number,
}

type SpatialHashGridData<T> = {
	InvCellSize: number,
	Cells: { [vector]: CellBucket<T> },
	ItemCell: { [T]: vector },
	ItemIndex: { [T]: number },
	Count: number,
}

type SpatialHashGridImpl<T> = {
	__index: SpatialHashGridImpl<T>,
	Insert: (self: SpatialHashGrid<T>, Item: T, Position: vector) -> (),
	Update: (self: SpatialHashGrid<T>, Item: T, Position: vector) -> (),
	Remove: (self: SpatialHashGrid<T>, Item: T) -> boolean,
	QueryRadius: (self: SpatialHashGrid<T>, Center: vector, Radius: number, Out: { T }?) -> { T },
	QueryBox: (self: SpatialHashGrid<T>, Min: vector, Max: vector, Out: { T }?) -> { T },
	Size: (self: SpatialHashGrid<T>) -> number,
	Clear: (self: SpatialHashGrid<T>) -> (),
}

export type SpatialHashGrid<T> = setmetatable<SpatialHashGridData<T>, SpatialHashGridImpl<T>>

local SpatialHashGrid = {} :: SpatialHashGridImpl<any>
SpatialHashGrid.__index = SpatialHashGrid

local function New<T>(CellSize: number): SpatialHashGrid<T>
	if type(CellSize) ~= "number" or CellSize ~= CellSize or CellSize <= 0 or CellSize == math.huge then
		error(`SpatialHashGrid.New expected a positive cell size, got {CellSize}`, 2)
	end

	local Data: SpatialHashGridData<T> = {
		InvCellSize = 1 / CellSize,
		Cells = {},
		ItemCell = {},
		ItemIndex = {},
		Count = 0,
	}
	return setmetatable(Data, SpatialHashGrid) :: any
end

@native
local function RemoveFromCell<T>(self: SpatialHashGridData<T>, Item: T, CellKey: vector): ()
	local Cells = self.Cells
	local Bucket = Cells[CellKey]
	if not Bucket then
		return
	end

	local Index = self.ItemIndex[Item]
	local Last = Bucket.Count
	local Items = Bucket.Items
	local Positions = Bucket.Positions

	if Index ~= Last then
		local Moved = Items[Last]
		Items[Index] = Moved
		Positions[Index] = Positions[Last]
		self.ItemIndex[Moved] = Index
	end

	Items[Last] = nil :: any
	Positions[Last] = nil :: any
	local NewCount = Last - 1
	Bucket.Count = NewCount
	if NewCount == 0 then
		Cells[CellKey] = nil
	end
end

@native
local function InsertIntoCell<T>(self: SpatialHashGridData<T>, Item: T, Position: vector, CellKey: vector): ()
	local Cells = self.Cells
	local Bucket = Cells[CellKey]
	if not Bucket then
		Bucket = {
			Items = table.create(4) :: { T },
			Positions = table.create(4) :: { vector },
			Count = 0,
		}
		Cells[CellKey] = Bucket
	end

	local Slot = Bucket.Count + 1
	Bucket.Count = Slot
	Bucket.Items[Slot] = Item
	Bucket.Positions[Slot] = Position
	self.ItemCell[Item] = CellKey
	self.ItemIndex[Item] = Slot
end

@native
local function Insert<T>(self: SpatialHashGridData<T>, Item: T, Position: vector): ()
	local Existing = self.ItemCell[Item]
	local CellKey = vector.floor(Position * self.InvCellSize)
	if Existing ~= nil then
		if Existing.x == CellKey.x and Existing.y == CellKey.y and Existing.z == CellKey.z then
			local Bucket = self.Cells[Existing]
			Bucket.Positions[self.ItemIndex[Item]] = Position
			return
		end
		RemoveFromCell(self, Item, Existing)
		InsertIntoCell(self, Item, Position, CellKey)
		return
	end

	InsertIntoCell(self, Item, Position, CellKey)
	self.Count += 1
end

@native
local function Update<T>(self: SpatialHashGridData<T>, Item: T, Position: vector): ()
	local Existing = self.ItemCell[Item]
	local CellKey = vector.floor(Position * self.InvCellSize)
	if Existing == nil then
		InsertIntoCell(self, Item, Position, CellKey)
		self.Count += 1
		return
	end

	if Existing.x == CellKey.x and Existing.y == CellKey.y and Existing.z == CellKey.z then
		local Bucket = self.Cells[Existing]
		Bucket.Positions[self.ItemIndex[Item]] = Position
		return
	end

	RemoveFromCell(self, Item, Existing)
	InsertIntoCell(self, Item, Position, CellKey)
end

@native
local function Remove<T>(self: SpatialHashGridData<T>, Item: T): boolean
	local Existing = self.ItemCell[Item]
	if Existing == nil then
		return false
	end

	RemoveFromCell(self, Item, Existing)
	self.ItemCell[Item] = nil :: any
	self.ItemIndex[Item] = nil :: any
	self.Count -= 1
	return true
end

@native
local function QueryRadius<T>(self: SpatialHashGridData<T>, Center: vector, Radius: number, Out: { T }?): { T }
	local Results = if Out ~= nil then Out else {}
	if Radius ~= Radius or Radius < 0 or Radius == math.huge then
		return Results
	end

	local Inv = self.InvCellSize
	local Extent = vector.create(Radius, Radius, Radius)
	local MinCell = vector.floor((Center - Extent) * Inv)
	local MaxCell = vector.floor((Center + Extent) * Inv)
	local RadiusSq = Radius * Radius
	local Cells = self.Cells
	local OutCount = #Results

	local Cx = Center.x
	local Cy = Center.y
	local Cz = Center.z

	for X = MinCell.x, MaxCell.x do
		for Y = MinCell.y, MaxCell.y do
			for Z = MinCell.z, MaxCell.z do
				local Bucket = Cells[vector.create(X, Y, Z)]
				if Bucket then
					local Items = Bucket.Items
					local Positions = Bucket.Positions
					for Index = 1, Bucket.Count do
						local P: vector = Positions[Index]
						local Dx = P.x - Cx
						local Dy = P.y - Cy
						local Dz = P.z - Cz
						if Dx * Dx + Dy * Dy + Dz * Dz <= RadiusSq then
							OutCount += 1
							Results[OutCount] = Items[Index]
						end
					end
				end
			end
		end
	end

	return Results
end

@native
local function QueryBox<T>(self: SpatialHashGridData<T>, Min: vector, Max: vector, Out: { T }?): { T }
	local Results = if Out ~= nil then Out else {}
	local Inv = self.InvCellSize
	local MinCell = vector.floor(Min * Inv)
	local MaxCell = vector.floor(Max * Inv)
	local Cells = self.Cells
	local OutCount = #Results

	local MinX, MinY, MinZ = Min.x, Min.y, Min.z
	local MaxX, MaxY, MaxZ = Max.x, Max.y, Max.z
	if MinX > MaxX or MinY > MaxY or MinZ > MaxZ or MinX ~= MinX or MinY ~= MinY or MinZ ~= MinZ or MaxX ~= MaxX or MaxY ~= MaxY or MaxZ ~= MaxZ then
		return Results
	end

	for X = MinCell.x, MaxCell.x do
		for Y = MinCell.y, MaxCell.y do
			for Z = MinCell.z, MaxCell.z do
				local Bucket = Cells[vector.create(X, Y, Z)]
				if Bucket then
					local Items = Bucket.Items
					local Positions = Bucket.Positions
					for Index = 1, Bucket.Count do
						local P: vector = Positions[Index]
						local Px, Py, Pz = P.x, P.y, P.z
						if Px >= MinX and Px <= MaxX and Py >= MinY and Py <= MaxY and Pz >= MinZ and Pz <= MaxZ then
							OutCount += 1
							Results[OutCount] = Items[Index]
						end
					end
				end
			end
		end
	end

	return Results
end

@native
local function Size<T>(self: SpatialHashGridData<T>): number
	return self.Count
end

function SpatialHashGrid.Clear<T>(self: SpatialHashGrid<T>): ()
	table.clear(self.Cells)
	table.clear(self.ItemCell)
	table.clear(self.ItemIndex)
	self.Count = 0
end

SpatialHashGrid.Insert = Insert :: any
SpatialHashGrid.Update = Update :: any
SpatialHashGrid.Remove = Remove :: any
SpatialHashGrid.QueryRadius = QueryRadius :: any
SpatialHashGrid.QueryBox = QueryBox :: any
SpatialHashGrid.Size = Size :: any

table.freeze(SpatialHashGrid)
return table.freeze({
	New = New,
})
