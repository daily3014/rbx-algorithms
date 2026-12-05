--!strict
--!optimize 2

--[=[
	AStar: A* pathfinding over 3D/2D vector lattices (using native vector keys
	and BinaryHeap) plus a zero-allocation flat-buffer 2D grid pathfinder.

	Vector search keeps the existing AStar.New / Set("VisitNode", ...) / Search
	contract. GridSearch operates over a 0-indexed walkable byte buffer
	(0 = wall, non-zero = walkable) and returns flat { x1, y1, x2, y2, ... }.

	Return type: the AStar module table
	Example usage:
		local Finder = AStar.New(AStar.Heuristics.Manhattan, {
			vector.create(1, 0, 0), vector.create(-1, 0, 0),
			vector.create(0, 0, 1), vector.create(0, 0, -1),
		})
		local Path = Finder:Search(vector.create(0, 0, 0), vector.create(10, 0, 10))
--]=]

local BinaryHeap = require("../DataStructures/BinaryHeap")

export type Heuristic = (A: vector, B: vector) -> number
export type VisitInterrupt = (Current: vector, Parent: vector) -> boolean

type AStarData = {
	Heuristic: Heuristic,
	Directions: { vector },
	StepCosts: { number },
	VisitNode: VisitInterrupt | false,
}

type AStarImpl = {
	__index: AStarImpl,
	Search: (self: AStar, Start: vector, Goal: vector, MaxIterations: number?) -> { vector }?,
	Set: (self: AStar, InterruptName: "VisitNode", InterruptFunction: VisitInterrupt?) -> (),
	set: (self: AStar, InterruptName: "VisitNode", InterruptFunction: VisitInterrupt?) -> (),
}

export type AStar = setmetatable<AStarData, AStarImpl>

local SQRT2 = math.sqrt(2)
local DIAG_DIFF = SQRT2 - 1

local Heuristics = table.freeze({
	Euclidean = @native function(A: vector, B: vector): number
		return vector.magnitude(A - B)
	end,
	Manhattan = @native function(A: vector, B: vector): number
		local D = vector.abs(A - B)
		return D.x + D.y + D.z
	end,
	Chebyshev = @native function(A: vector, B: vector): number
		local D = vector.abs(A - B)
		return math.max(math.max(D.x, D.y), D.z)
	end,
	Octile = @native function(A: vector, B: vector): number
		local D = vector.abs(A - B)
		local Dx = D.x
		local Dz = D.z
		local MinD = math.min(Dx, Dz)
		local MaxD = math.max(Dx, Dz)
		return MaxD + DIAG_DIFF * MinD + D.y
	end,
})

local AStarMethods = {} :: AStarImpl
AStarMethods.__index = AStarMethods

local function New(HeuristicFn: Heuristic, Directions: { vector }): AStar
	local Count = #Directions
	local StepCosts = table.create(Count) :: { number }
	for Index = 1, Count do
		StepCosts[Index] = vector.magnitude(Directions[Index])
	end

	local Data: AStarData = {
		Heuristic = HeuristicFn,
		Directions = table.clone(Directions),
		StepCosts = StepCosts,
		VisitNode = false,
	}
	return setmetatable(Data, AStarMethods) :: AStar
end

local function SetInterrupt(self: AStarData, InterruptName: "VisitNode", InterruptFunction: VisitInterrupt?): ()
	if InterruptName ~= "VisitNode" then
		error(`Unknown AStar interrupt '{InterruptName}'`, 2)
	end
	self.VisitNode = if InterruptFunction ~= nil then InterruptFunction else false
end

@native
local function Search(self: AStarData, Start: vector, Goal: vector, MaxIterations: number?): { vector }?
	if Start.x == Goal.x and Start.y == Goal.y and Start.z == Goal.z then
		return { Start }
	end

	local Limit = if MaxIterations ~= nil then MaxIterations else 100000
	local HeuristicFn = self.Heuristic
	local Directions = self.Directions
	local StepCosts = self.StepCosts
	local DirCount = #Directions
	local VisitNode = self.VisitNode

	local Open = BinaryHeap.New(64)
	local GScore: { [vector]: number } = { [Start] = 0 }
	local CameFrom: { [vector]: vector } = {}
	local Closed: { [vector]: boolean } = {}

	Open:Push(Start, HeuristicFn(Start, Goal))

	local Iterations = 0
	while not Open:IsEmpty() do
		Iterations += 1
		if Iterations > Limit then
			return nil
		end

		local Current = Open:Pop() :: vector
		if Current.x == Goal.x and Current.y == Goal.y and Current.z == Goal.z then
			local Reversed: { vector } = {}
			local Step: vector? = Current
			local Len = 0
			while Step ~= nil do
				Len += 1
				Reversed[Len] = Step
				Step = CameFrom[Step]
			end
			local Path = table.create(Len) :: { vector }
			for Index = 1, Len do
				Path[Index] = Reversed[Len - Index + 1]
			end
			return Path
		end

		if Closed[Current] then
			continue
		end
		Closed[Current] = true

		local CurrentG = GScore[Current]
		for Index = 1, DirCount do
			local Neighbor = Current + Directions[Index]
			if Closed[Neighbor] then
				continue
			end
			if VisitNode and VisitNode(Neighbor, Current) then
				continue
			end

			local TentativeG = CurrentG + StepCosts[Index]
			local ExistingG = GScore[Neighbor]
			if ExistingG == nil or TentativeG < ExistingG then
				GScore[Neighbor] = TentativeG
				CameFrom[Neighbor] = Current
				Open:Push(Neighbor, TentativeG + HeuristicFn(Neighbor, Goal))
			end
		end
	end

	return nil
end

local GRID_DX = buffer.fromstring("\x01\xFF\x00\x00\x01\xFF\x01\xFF")
local GRID_DY = buffer.fromstring("\x00\x00\x01\xFF\x01\x01\xFF\xFF")

@native
local function GridSearch(
	Width: number,
	Height: number,
	Walkable: buffer,
	StartX: number,
	StartY: number,
	GoalX: number,
	GoalY: number,
	AllowDiagonals: boolean?
): { number }?
	if Width < 1 or Height < 1 or Width ~= Width or Height ~= Height then
		error(`AStar.GridSearch expected positive Width and Height, got {Width}x{Height}`, 2)
	end
	if buffer.len(Walkable) < Width * Height then
		error(`AStar.GridSearch Walkable buffer too small for {Width}x{Height} grid`, 2)
	end
	if
		StartX < 0
		or StartX >= Width
		or StartY < 0
		or StartY >= Height
		or GoalX < 0
		or GoalX >= Width
		or GoalY < 0
		or GoalY >= Height
	then
		return nil
	end

	local StartId = StartY * Width + StartX
	local GoalId = GoalY * Width + GoalX
	if buffer.readu8(Walkable, StartId) == 0 or buffer.readu8(Walkable, GoalId) == 0 then
		return nil
	end
	if StartId == GoalId then
		return { StartX, StartY }
	end

	local Total = Width * Height
	local GScore = buffer.create(bit32.lshift(Total, 2))
	local CameFrom = buffer.create(bit32.lshift(Total, 2))
	local Closed = buffer.create(Total)

	for Id = 0, Total - 1 do
		local Off = bit32.lshift(Id, 2)
		buffer.writef32(GScore, Off, math.huge)
		buffer.writei32(CameFrom, Off, -1)
	end

	local Diagonals = AllowDiagonals == true
	local DirCount = if Diagonals then 8 else 4
	local Open = BinaryHeap.New(64)

	buffer.writef32(GScore, bit32.lshift(StartId, 2), 0)
	Open:Push(StartId, math.abs(GoalX - StartX) + math.abs(GoalY - StartY))

	local DxTbl = GRID_DX
	local DyTbl = GRID_DY

	while not Open:IsEmpty() do
		local CurrentId = Open:Pop() :: number
		if CurrentId == GoalId then
			local Reversed: { number } = {}
			local Step = GoalId
			local Len = 0
			while Step ~= -1 do
				local Y = Step // Width
				local X = Step - Y * Width
				Len += 2
				Reversed[Len - 1] = X
				Reversed[Len] = Y
				Step = buffer.readi32(CameFrom, bit32.lshift(Step, 2))
			end
			local Path = table.create(Len) :: { number }
			local OutIdx = 1
			for Index = Len - 1, 1, -2 do
				Path[OutIdx] = Reversed[Index]
				Path[OutIdx + 1] = Reversed[Index + 1]
				OutIdx += 2
			end
			return Path
		end

		if buffer.readu8(Closed, CurrentId) ~= 0 then
			continue
		end
		buffer.writeu8(Closed, CurrentId, 1)

		local Cy = CurrentId // Width
		local Cx = CurrentId - Cy * Width
		local CurrentG = buffer.readf32(GScore, bit32.lshift(CurrentId, 2))

		for Dir = 0, DirCount - 1 do
			local Dx = buffer.readi8(DxTbl, Dir)
			local Dy = buffer.readi8(DyTbl, Dir)
			local Nx = Cx + Dx
			local Ny = Cy + Dy
			if Nx < 0 or Nx >= Width or Ny < 0 or Ny >= Height then
				continue
			end

			local NextId = Ny * Width + Nx
			if buffer.readu8(Closed, NextId) ~= 0 or buffer.readu8(Walkable, NextId) == 0 then
				continue
			end

			if Dir >= 4 then
				if buffer.readu8(Walkable, Cy * Width + Nx) == 0 or buffer.readu8(Walkable, Ny * Width + Cx) == 0 then
					continue
				end
			end

			local StepCost = if Dir >= 4 then SQRT2 else 1
			local TentativeG = CurrentG + StepCost
			local NextOff = bit32.lshift(NextId, 2)
			if TentativeG < buffer.readf32(GScore, NextOff) then
				buffer.writef32(GScore, NextOff, TentativeG)
				buffer.writei32(CameFrom, NextOff, CurrentId)
				local Adx = math.abs(GoalX - Nx)
				local Ady = math.abs(GoalY - Ny)
				local H = if Diagonals then math.max(Adx, Ady) + DIAG_DIFF * math.min(Adx, Ady) else Adx + Ady
				Open:Push(NextId, TentativeG + H)
			end
		end
	end

	return nil
end

AStarMethods.Search = Search :: any
AStarMethods.Set = SetInterrupt :: any
AStarMethods.set = SetInterrupt :: any
table.freeze(AStarMethods)

return table.freeze({
	New = New,
	new = New,
	GridSearch = GridSearch,
	Heuristics = Heuristics,
})
