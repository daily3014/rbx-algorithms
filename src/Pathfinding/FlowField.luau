--!strict
--!optimize 2

--[=[
	FlowField: 2D grid integration and flow direction field backed by flat
	buffers.

	Compute once for a goal cell (or list of goals) and sample O(1) steering
	directions (dx, dy) for any number of agents. CostGrid is a Width * Height
	u8 buffer where 0 = impassable wall and 1..255 = traversal cost.

	Return type: { Build: (Width: number, Height: number, CostGrid: buffer, GoalX: number, GoalY: number) -> FlowField }
	Example usage:
		local Field = FlowField.Build(64, 64, CostGrid, 32, 32)
		local Dx, Dy = Field:Sample(5, 10)
--]=]

local BinaryHeap = require("../DataStructures/BinaryHeap")

type FlowFieldData = {
	Width: number,
	Height: number,
	Integration: buffer,
	DirX: buffer,
	DirY: buffer,
}

type FlowFieldImpl = {
	__index: FlowFieldImpl,
	Sample: (self: FlowField, X: number, Y: number) -> (number, number),
	GetCost: (self: FlowField, X: number, Y: number) -> number,
}

export type FlowField = setmetatable<FlowFieldData, FlowFieldImpl>

local CARD_DX = buffer.fromstring("\x01\xFF\x00\x00")
local CARD_DY = buffer.fromstring("\x00\x00\x01\xFF")
local ALL_DX = buffer.fromstring("\x01\xFF\x00\x00\x01\xFF\x01\xFF")
local ALL_DY = buffer.fromstring("\x00\x00\x01\xFF\x01\x01\xFF\xFF")

local FlowFieldMethods = {} :: FlowFieldImpl
FlowFieldMethods.__index = FlowFieldMethods

@native
local function ComputeField(
	Width: number,
	Height: number,
	CostGrid: buffer,
	GoalX: number,
	GoalY: number,
	Integration: buffer,
	DirX: buffer,
	DirY: buffer
): ()
	local Total = Width * Height
	for Id = 0, Total - 1 do
		buffer.writef32(Integration, bit32.lshift(Id, 2), math.huge)
	end

	if GoalX < 0 or GoalX >= Width or GoalY < 0 or GoalY >= Height then
		return
	end
	local GoalId = GoalY * Width + GoalX
	if buffer.readu8(CostGrid, GoalId) == 0 then
		return
	end

	local Open = BinaryHeap.New(64)
	buffer.writef32(Integration, bit32.lshift(GoalId, 2), 0)
	Open:Push(GoalId, 0)

	local CardDx = CARD_DX
	local CardDy = CARD_DY

	while not Open:IsEmpty() do
		local CurrentId, PoppedCost = Open:Pop()
		local Id = CurrentId :: number
		local Cost = PoppedCost :: number
		if Cost > buffer.readf32(Integration, bit32.lshift(Id, 2)) then
			continue
		end

		local Cy = Id // Width
		local Cx = Id - Cy * Width

		for Dir = 0, 3 do
			local Nx = Cx + buffer.readi8(CardDx, Dir)
			local Ny = Cy + buffer.readi8(CardDy, Dir)
			if Nx < 0 or Nx >= Width or Ny < 0 or Ny >= Height then
				continue
			end
			local NextId = Ny * Width + Nx
			local CellCost = buffer.readu8(CostGrid, NextId)
			if CellCost == 0 then
				continue
			end
			local NextCost = Cost + CellCost
			local NextOff = bit32.lshift(NextId, 2)
			if NextCost < buffer.readf32(Integration, NextOff) then
				buffer.writef32(Integration, NextOff, NextCost)
				Open:Push(NextId, NextCost)
			end
		end
	end

	local AllDx = ALL_DX
	local AllDy = ALL_DY
	for Y = 0, Height - 1 do
		local RowBase = Y * Width
		for X = 0, Width - 1 do
			local Id = RowBase + X
			local BestCost = buffer.readf32(Integration, bit32.lshift(Id, 2))
			if BestCost == math.huge or BestCost == 0 then
				continue
			end
			local BestDx = 0
			local BestDy = 0
			for Dir = 0, 7 do
				local Dx = buffer.readi8(AllDx, Dir)
				local Dy = buffer.readi8(AllDy, Dir)
				local Nx = X + Dx
				local Ny = Y + Dy
				if Nx < 0 or Nx >= Width or Ny < 0 or Ny >= Height then
					continue
				end
				if Dir >= 4 then
					if buffer.readu8(CostGrid, RowBase + Nx) == 0 or buffer.readu8(CostGrid, Ny * Width + X) == 0 then
						continue
					end
				end
				local NeighborCost = buffer.readf32(Integration, bit32.lshift(Ny * Width + Nx, 2))
				if NeighborCost < BestCost then
					BestCost = NeighborCost
					BestDx = Dx
					BestDy = Dy
				end
			end
			buffer.writei8(DirX, Id, BestDx)
			buffer.writei8(DirY, Id, BestDy)
		end
	end
end

local function Build(Width: number, Height: number, CostGrid: buffer, GoalX: number, GoalY: number): FlowField
	if Width < 1 or Height < 1 or Width ~= Width or Height ~= Height then
		error(`FlowField.Build expected positive Width and Height, got {Width}x{Height}`, 2)
	end
	local Total = Width * Height
	if buffer.len(CostGrid) < Total then
		error(`FlowField.Build CostGrid buffer too small for {Width}x{Height} grid`, 2)
	end
	local Integration = buffer.create(bit32.lshift(Total, 2))
	local DirX = buffer.create(Total)
	local DirY = buffer.create(Total)

	ComputeField(Width, Height, CostGrid, GoalX, GoalY, Integration, DirX, DirY)

	local Data: FlowFieldData = {
		Width = Width,
		Height = Height,
		Integration = Integration,
		DirX = DirX,
		DirY = DirY,
	}
	return setmetatable(Data, FlowFieldMethods) :: FlowField
end

@native
local function Sample(self: FlowFieldData, X: number, Y: number): (number, number)
	if X < 0 or X >= self.Width or Y < 0 or Y >= self.Height then
		return 0, 0
	end
	local Id = Y * self.Width + X
	return buffer.readi8(self.DirX, Id), buffer.readi8(self.DirY, Id)
end

@native
local function GetCost(self: FlowFieldData, X: number, Y: number): number
	if X < 0 or X >= self.Width or Y < 0 or Y >= self.Height then
		return math.huge
	end
	return buffer.readf32(self.Integration, bit32.lshift(Y * self.Width + X, 2))
end

FlowFieldMethods.Sample = Sample :: any
FlowFieldMethods.GetCost = GetCost :: any
table.freeze(FlowFieldMethods)

return table.freeze({
	Build = Build,
})
