--!strict
--!optimize 2

--[=[
	JumpPointSearch: 2D uniform-grid Jump Point Search (no corner cutting) over
	a flat walkable byte buffer (0 = blocked, non-zero = walkable).

	Returns jump-point waypoints as a flat array { x1, y1, x2, y2, ... } from
	start to goal, or nil if unreachable.

	Return type: { Search }
	Example usage:
		local Waypoints = JumpPointSearch.Search(64, 64, Grid, 0, 0, 63, 63)
--]=]

local BinaryHeap = require("../DataStructures/BinaryHeap")

local SQRT2 = math.sqrt(2)
local DIAG_DIFF = SQRT2 - 1

@native
local function IsWalkable(Walkable: buffer, Width: number, Height: number, X: number, Y: number): boolean
	if X < 0 or X >= Width or Y < 0 or Y >= Height then
		return false
	end
	return buffer.readu8(Walkable, Y * Width + X) ~= 0
end

@native
local function Jump(
	Walkable: buffer,
	Width: number,
	Height: number,
	StartX: number,
	StartY: number,
	Dx: number,
	Dy: number,
	GoalX: number,
	GoalY: number
): number
	local X = StartX
	local Y = StartY

	while true do
		local Nx = X + Dx
		local Ny = Y + Dy
		if not IsWalkable(Walkable, Width, Height, Nx, Ny) then
			return -1
		end
		if Dx ~= 0 and Dy ~= 0 then
			if not IsWalkable(Walkable, Width, Height, X + Dx, Y) or not IsWalkable(Walkable, Width, Height, X, Y + Dy) then
				return -1
			end
		end

		X = Nx
		Y = Ny
		if X == GoalX and Y == GoalY then
			return Y * Width + X
		end

		if Dx ~= 0 and Dy ~= 0 then
			if Jump(Walkable, Width, Height, X, Y, Dx, 0, GoalX, GoalY) ~= -1 then
				return Y * Width + X
			end
			if Jump(Walkable, Width, Height, X, Y, 0, Dy, GoalX, GoalY) ~= -1 then
				return Y * Width + X
			end
		elseif Dx ~= 0 then
			if
				(not IsWalkable(Walkable, Width, Height, X - Dx, Y - 1) and IsWalkable(Walkable, Width, Height, X, Y - 1))
				or (not IsWalkable(Walkable, Width, Height, X - Dx, Y + 1) and IsWalkable(Walkable, Width, Height, X, Y + 1))
			then
				return Y * Width + X
			end
		else
			if
				(not IsWalkable(Walkable, Width, Height, X - 1, Y - Dy) and IsWalkable(Walkable, Width, Height, X - 1, Y))
				or (not IsWalkable(Walkable, Width, Height, X + 1, Y - Dy) and IsWalkable(Walkable, Width, Height, X + 1, Y))
			then
				return Y * Width + X
			end
		end
	end
end

@native
local function Search(
	Width: number,
	Height: number,
	Walkable: buffer,
	StartX: number,
	StartY: number,
	GoalX: number,
	GoalY: number
): { number }?
	if Width < 1 or Height < 1 or Width ~= Width or Height ~= Height then
		error(`JumpPointSearch.Search expected positive Width and Height, got {Width}x{Height}`, 2)
	end
	if buffer.len(Walkable) < Width * Height then
		error(`JumpPointSearch.Search Walkable buffer too small for {Width}x{Height} grid`, 2)
	end
	if not IsWalkable(Walkable, Width, Height, StartX, StartY) or not IsWalkable(Walkable, Width, Height, GoalX, GoalY) then
		return nil
	end

	local StartId = StartY * Width + StartX
	local GoalId = GoalY * Width + GoalX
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

	local Open = BinaryHeap.New(64)
	buffer.writef32(GScore, bit32.lshift(StartId, 2), 0)
	local Adx0 = math.abs(GoalX - StartX)
	local Ady0 = math.abs(GoalY - StartY)
	Open:Push(StartId, math.max(Adx0, Ady0) + DIAG_DIFF * math.min(Adx0, Ady0))

	local CandDx = table.create(8) :: { number }
	local CandDy = table.create(8) :: { number }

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
		local ParentId = buffer.readi32(CameFrom, bit32.lshift(CurrentId, 2))
		local CandCount = 0

		if ParentId == -1 then
			CandCount = 8
			CandDx[1], CandDy[1] = 1, 0
			CandDx[2], CandDy[2] = -1, 0
			CandDx[3], CandDy[3] = 0, 1
			CandDx[4], CandDy[4] = 0, -1
			CandDx[5], CandDy[5] = 1, 1
			CandDx[6], CandDy[6] = -1, 1
			CandDx[7], CandDy[7] = 1, -1
			CandDx[8], CandDy[8] = -1, -1
		else
			local Py = ParentId // Width
			local Px = ParentId - Py * Width
			local Dx = math.sign(Cx - Px)
			local Dy = math.sign(Cy - Py)

			if Dx ~= 0 and Dy ~= 0 then
				if IsWalkable(Walkable, Width, Height, Cx, Cy + Dy) then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = 0, Dy
				end
				if IsWalkable(Walkable, Width, Height, Cx + Dx, Cy) then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = Dx, 0
				end
				if IsWalkable(Walkable, Width, Height, Cx + Dx, Cy) and IsWalkable(Walkable, Width, Height, Cx, Cy + Dy) then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = Dx, Dy
				end
			elseif Dx ~= 0 then
				local ForwardOpen = IsWalkable(Walkable, Width, Height, Cx + Dx, Cy)
				if ForwardOpen then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = Dx, 0
				end
				if not IsWalkable(Walkable, Width, Height, Cx - Dx, Cy - 1) and IsWalkable(Walkable, Width, Height, Cx, Cy - 1) then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = 0, -1
					if ForwardOpen then
						CandCount += 1
						CandDx[CandCount], CandDy[CandCount] = Dx, -1
					end
				end
				if not IsWalkable(Walkable, Width, Height, Cx - Dx, Cy + 1) and IsWalkable(Walkable, Width, Height, Cx, Cy + 1) then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = 0, 1
					if ForwardOpen then
						CandCount += 1
						CandDx[CandCount], CandDy[CandCount] = Dx, 1
					end
				end
			else
				local ForwardOpen = IsWalkable(Walkable, Width, Height, Cx, Cy + Dy)
				if ForwardOpen then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = 0, Dy
				end
				if not IsWalkable(Walkable, Width, Height, Cx - 1, Cy - Dy) and IsWalkable(Walkable, Width, Height, Cx - 1, Cy) then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = -1, 0
					if ForwardOpen then
						CandCount += 1
						CandDx[CandCount], CandDy[CandCount] = -1, Dy
					end
				end
				if not IsWalkable(Walkable, Width, Height, Cx + 1, Cy - Dy) and IsWalkable(Walkable, Width, Height, Cx + 1, Cy) then
					CandCount += 1
					CandDx[CandCount], CandDy[CandCount] = 1, 0
					if ForwardOpen then
						CandCount += 1
						CandDx[CandCount], CandDy[CandCount] = 1, Dy
					end
				end
			end
		end

		local CurrentG = buffer.readf32(GScore, bit32.lshift(CurrentId, 2))
		for Index = 1, CandCount do
			local JumpId = Jump(Walkable, Width, Height, Cx, Cy, CandDx[Index], CandDy[Index], GoalX, GoalY)
			if JumpId == -1 or buffer.readu8(Closed, JumpId) ~= 0 then
				continue
			end
			local Jy = JumpId // Width
			local Jx = JumpId - Jy * Width
			local StepDx = math.abs(Jx - Cx)
			local StepDy = math.abs(Jy - Cy)
			local StepDist = math.max(StepDx, StepDy) + DIAG_DIFF * math.min(StepDx, StepDy)
			local TentativeG = CurrentG + StepDist
			local JumpOff = bit32.lshift(JumpId, 2)
			if TentativeG < buffer.readf32(GScore, JumpOff) then
				buffer.writef32(GScore, JumpOff, TentativeG)
				buffer.writei32(CameFrom, JumpOff, CurrentId)
				local Hx = math.abs(GoalX - Jx)
				local Hy = math.abs(GoalY - Jy)
				Open:Push(JumpId, TentativeG + math.max(Hx, Hy) + DIAG_DIFF * math.min(Hx, Hy))
			end
		end
	end

	return nil
end

return table.freeze({
	Search = Search,
})
