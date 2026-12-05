--!strict
--!optimize 2

--[=[
	BVH: 3D Bounding Volume Hierarchy stored as flat column arrays for
	cache-friendly, non-recursive AABB overlap, sphere overlap, and raycast
	traversal using native SIMD vector math.

	Leaf nodes store First (negative offset into OrderedItems) and Count.
	Internal nodes store Left (positive node index) and Right = Left + 1.

	Return type: { Build: <T>(Items: { T }, Mins: { vector }, Maxs: { vector }, LeafSize: number?) -> BVH<T> }
	Example usage:
		local Tree = BVH.Build(Meshes, Mins, Maxs)
		local Hit, Distance = Tree:Raycast(Origin, Direction, 500)
--]=]

type BVHData<T> = {
	NodeMin: { vector },
	NodeMax: { vector },
	NodeLeft: { number },
	NodeCount: { number },
	Items: { T },
	ItemMin: { vector },
	ItemMax: { vector },
	ItemCount: number,
	NodeSize: number,
}

type BVHImpl<T> = {
	__index: BVHImpl<T>,
	QueryBox: (self: BVH<T>, Min: vector, Max: vector, Out: { T }?) -> { T },
	QuerySphere: (self: BVH<T>, Center: vector, Radius: number, Out: { T }?) -> { T },
	Raycast: (self: BVH<T>, Origin: vector, Direction: vector, MaxDistance: number?) -> (T?, number?),
	Size: (self: BVH<T>) -> number,
}

export type BVH<T> = setmetatable<BVHData<T>, BVHImpl<T>>

local DEFAULT_LEAF_SIZE = 4

local BVH = {} :: BVHImpl<any>
BVH.__index = BVH

local function BuildNode<T>(
	NodeMin: { vector },
	NodeMax: { vector },
	NodeLeft: { number },
	NodeCount: { number },
	Items: { T },
	ItemMin: { vector },
	ItemMax: { vector },
	Centroids: { vector },
	Start: number,
	End: number,
	LeafSize: number,
	NextNode: { number }
): number
	local NodeIndex = NextNode[1]
	NextNode[1] = NodeIndex + 1

	local BMin = ItemMin[Start]
	local BMax = ItemMax[Start]
	local CMin = Centroids[Start]
	local CMax = Centroids[Start]
	for Index = Start + 1, End do
		BMin = vector.min(BMin, ItemMin[Index])
		BMax = vector.max(BMax, ItemMax[Index])
		CMin = vector.min(CMin, Centroids[Index])
		CMax = vector.max(CMax, Centroids[Index])
	end

	NodeMin[NodeIndex] = BMin
	NodeMax[NodeIndex] = BMax

	local Count = End - Start + 1
	if Count <= LeafSize then
		NodeLeft[NodeIndex] = Start
		NodeCount[NodeIndex] = Count
		return NodeIndex
	end

	local Extent = CMax - CMin
	local Axis = 0
	if Extent.y > Extent.x then
		Axis = 1
	end
	if Axis == 0 then
		if Extent.z > Extent.x then
			Axis = 2
		end
	elseif Extent.z > Extent.y then
		Axis = 2
	end

	local Mid: number
	if Axis == 0 then
		Mid = (CMin.x + CMax.x) * 0.5
	elseif Axis == 1 then
		Mid = (CMin.y + CMax.y) * 0.5
	else
		Mid = (CMin.z + CMax.z) * 0.5
	end

	local Left = Start
	local Right = End
	while Left <= Right do
		local C = Centroids[Left]
		local Val = if Axis == 0 then C.x elseif Axis == 1 then C.y else C.z
		if Val < Mid then
			Left += 1
		else
			Items[Left], Items[Right] = Items[Right], Items[Left]
			ItemMin[Left], ItemMin[Right] = ItemMin[Right], ItemMin[Left]
			ItemMax[Left], ItemMax[Right] = ItemMax[Right], ItemMax[Left]
			Centroids[Left], Centroids[Right] = Centroids[Right], Centroids[Left]
			Right -= 1
		end
	end

	local Split = Left
	if Split <= Start or Split > End then
		Split = Start + bit32.rshift(Count, 1)
	end

	local LeftIdx = BuildNode(
		NodeMin, NodeMax, NodeLeft, NodeCount,
		Items, ItemMin, ItemMax, Centroids,
		Start, Split - 1, LeafSize, NextNode
	)
	local _RightIdx = BuildNode(
		NodeMin, NodeMax, NodeLeft, NodeCount,
		Items, ItemMin, ItemMax, Centroids,
		Split, End, LeafSize, NextNode
	)

	-- Right child is stored in NodeCount negated (-RightIdx) while internal NodeCount is <= 0
	NodeLeft[NodeIndex] = LeftIdx
	NodeCount[NodeIndex] = -_RightIdx
	return NodeIndex
end

local function Build<T>(Items: { T }, Mins: { vector }, Maxs: { vector }, LeafSize: number?): BVH<T>
	local Count = #Items
	local MaxLeaf = if LeafSize ~= nil then math.max(1, math.floor(LeafSize)) else DEFAULT_LEAF_SIZE

	if Count == 0 then
		local Empty: BVHData<T> = {
			NodeMin = {},
			NodeMax = {},
			NodeLeft = {},
			NodeCount = {},
			Items = {},
			ItemMin = {},
			ItemMax = {},
			ItemCount = 0,
			NodeSize = 0,
		}
		return setmetatable(Empty, BVH) :: any
	end

	local CopyItems = table.create(Count) :: { T }
	local CopyMin = table.create(Count) :: { vector }
	local CopyMax = table.create(Count) :: { vector }
	local Centroids = table.create(Count) :: { vector }
	for Index = 1, Count do
		CopyItems[Index] = Items[Index]
		local Lo = Mins[Index]
		local Hi = Maxs[Index]
		CopyMin[Index] = Lo
		CopyMax[Index] = Hi
		Centroids[Index] = (Lo + Hi) * 0.5
	end

	local MaxNodes = Count * 2
	local NodeMin = table.create(MaxNodes) :: { vector }
	local NodeMax = table.create(MaxNodes) :: { vector }
	local NodeLeft = table.create(MaxNodes) :: { number }
	local NodeCount = table.create(MaxNodes) :: { number }
	local NextNode = { 1 }

	BuildNode(
		NodeMin, NodeMax, NodeLeft, NodeCount,
		CopyItems, CopyMin, CopyMax, Centroids,
		1, Count, MaxLeaf, NextNode
	)

	local Data: BVHData<T> = {
		NodeMin = NodeMin,
		NodeMax = NodeMax,
		NodeLeft = NodeLeft,
		NodeCount = NodeCount,
		Items = CopyItems,
		ItemMin = CopyMin,
		ItemMax = CopyMax,
		ItemCount = Count,
		NodeSize = NextNode[1] - 1,
	}
	return setmetatable(Data, BVH) :: any
end

@native
local function RayBoxDistance(Origin: vector, InvDir: vector, Min: vector, Max: vector, Best: number): number?
	local T1 = (Min - Origin) * InvDir
	local T2 = (Max - Origin) * InvDir
	local TMinV = vector.min(T1, T2)
	local TMaxV = vector.max(T1, T2)

	local TEnter = math.max(math.max(TMinV.x, TMinV.y), math.max(TMinV.z, 0))
	local TExit = math.min(math.min(TMaxV.x, TMaxV.y), math.min(TMaxV.z, Best))
	if TEnter <= TExit then
		return TEnter
	end
	return nil
end

@native
local function QueryBox<T>(self: BVHData<T>, Min: vector, Max: vector, Out: { T }?): { T }
	local Results = if Out ~= nil then Out else {}
	if self.NodeSize == 0 then
		return Results
	end

	local NodeMin = self.NodeMin
	local NodeMax = self.NodeMax
	local NodeLeft = self.NodeLeft
	local NodeCount = self.NodeCount
	local Items = self.Items
	local ItemMin = self.ItemMin
	local ItemMax = self.ItemMax

	local MinX, MinY, MinZ = Min.x, Min.y, Min.z
	local MaxX, MaxY, MaxZ = Max.x, Max.y, Max.z

	local Stack = table.create(64) :: { number }
	local Top = 1
	Stack[1] = 1
	local OutCount = #Results

	while Top > 0 do
		local Idx = Stack[Top]
		Top -= 1

		local NMin: vector = NodeMin[Idx]
		local NMax: vector = NodeMax[Idx]
		if
			NMax.x < MinX
			or NMin.x > MaxX
			or NMax.y < MinY
			or NMin.y > MaxY
			or NMax.z < MinZ
			or NMin.z > MaxZ
		then
			continue
		end

		local CountOrRight: number = NodeCount[Idx]
		if CountOrRight > 0 then
			local First: number = NodeLeft[Idx]
			for ItemIdx = First, First + CountOrRight - 1 do
				local Lo: vector = ItemMin[ItemIdx]
				local Hi: vector = ItemMax[ItemIdx]
				if
					Hi.x >= MinX
					and Lo.x <= MaxX
					and Hi.y >= MinY
					and Lo.y <= MaxY
					and Hi.z >= MinZ
					and Lo.z <= MaxZ
				then
					OutCount += 1
					Results[OutCount] = Items[ItemIdx]
				end
			end
		else
			Stack[Top + 1] = NodeLeft[Idx]
			Stack[Top + 2] = -CountOrRight
			Top += 2
		end
	end

	return Results
end

@native
local function QuerySphere<T>(self: BVHData<T>, Center: vector, Radius: number, Out: { T }?): { T }
	local Results = if Out ~= nil then Out else {}
	if self.NodeSize == 0 or Radius < 0 then
		return Results
	end

	local NodeMin = self.NodeMin
	local NodeMax = self.NodeMax
	local NodeLeft = self.NodeLeft
	local NodeCount = self.NodeCount
	local Items = self.Items
	local ItemMin = self.ItemMin
	local ItemMax = self.ItemMax
	local RadiusSq = Radius * Radius

	local Stack = table.create(64) :: { number }
	local Top = 1
	Stack[1] = 1
	local OutCount = #Results

	while Top > 0 do
		local Idx = Stack[Top]
		Top -= 1

		local Closest = vector.min(vector.max(Center, NodeMin[Idx]), NodeMax[Idx])
		local Delta = Center - Closest
		if vector.dot(Delta, Delta) > RadiusSq then
			continue
		end

		local CountOrRight: number = NodeCount[Idx]
		if CountOrRight > 0 then
			local First: number = NodeLeft[Idx]
			for ItemIdx = First, First + CountOrRight - 1 do
				local C = vector.min(vector.max(Center, ItemMin[ItemIdx]), ItemMax[ItemIdx])
				local D = Center - C
				if vector.dot(D, D) <= RadiusSq then
					OutCount += 1
					Results[OutCount] = Items[ItemIdx]
				end
			end
		else
			Stack[Top + 1] = NodeLeft[Idx]
			Stack[Top + 2] = -CountOrRight
			Top += 2
		end
	end

	return Results
end

@native
local function Raycast<T>(self: BVHData<T>, Origin: vector, Direction: vector, MaxDistance: number?): (T?, number?)
	if self.NodeSize == 0 then
		return nil, nil
	end

	local Best: number = if MaxDistance ~= nil then MaxDistance else math.huge
	local HitItem: T? = nil
	local InvDir = vector.create(1 / Direction.x, 1 / Direction.y, 1 / Direction.z)

	local NodeMin = self.NodeMin
	local NodeMax = self.NodeMax
	local NodeLeft = self.NodeLeft
	local NodeCount = self.NodeCount
	local Items = self.Items
	local ItemMin = self.ItemMin
	local ItemMax = self.ItemMax

	if not RayBoxDistance(Origin, InvDir, NodeMin[1], NodeMax[1], Best) then
		return nil, nil
	end

	local Stack = table.create(64) :: { number }
	local Top = 1
	Stack[1] = 1

	while Top > 0 do
		local Idx = Stack[Top]
		Top -= 1

		local CountOrRight: number = NodeCount[Idx]
		if CountOrRight > 0 then
			local First: number = NodeLeft[Idx]
			for ItemIdx = First, First + CountOrRight - 1 do
				local Dist = RayBoxDistance(Origin, InvDir, ItemMin[ItemIdx], ItemMax[ItemIdx], Best)
				if Dist ~= nil and Dist < Best then
					Best = Dist
					HitItem = Items[ItemIdx]
				end
			end
		else
			local LeftIdx: number = NodeLeft[Idx]
			local RightIdx = -CountOrRight
			local DistL = RayBoxDistance(Origin, InvDir, NodeMin[LeftIdx], NodeMax[LeftIdx], Best)
			local DistR = RayBoxDistance(Origin, InvDir, NodeMin[RightIdx], NodeMax[RightIdx], Best)

			if DistL ~= nil and DistR ~= nil then
				if DistL < DistR then
					Stack[Top + 1] = RightIdx
					Stack[Top + 2] = LeftIdx
				else
					Stack[Top + 1] = LeftIdx
					Stack[Top + 2] = RightIdx
				end
				Top += 2
			elseif DistL ~= nil then
				Top += 1
				Stack[Top] = LeftIdx
			elseif DistR ~= nil then
				Top += 1
				Stack[Top] = RightIdx
			end
		end
	end

	if HitItem == nil then
		return nil, nil
	end
	return HitItem, Best
end

@native
local function Size<T>(self: BVHData<T>): number
	return self.ItemCount
end

BVH.QueryBox = QueryBox :: any
BVH.QuerySphere = QuerySphere :: any
BVH.Raycast = Raycast :: any
BVH.Size = Size :: any

table.freeze(BVH)
return table.freeze({
	Build = Build,
})
