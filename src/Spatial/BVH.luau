--!strict
--!optimize 2

--[=[
	BVH: 3D Bounding Volume Hierarchy stored as flat column arrays for
	cache-friendly, non-recursive AABB overlap, sphere overlap, and raycast
	traversal using native SIMD vector math.

	Leaf nodes store First (1-based index into Items) in NodeLeft and positive
	item Count in NodeCount. Internal nodes store Left child index in NodeLeft
	and negated Right child index (-RightIdx) in NodeCount.

	Build uses fast midpoint splitting; BuildSAH uses 8-bin Surface Area
	Heuristic (Wald 2007) for tighter trees on clustered static scenes. Raycast
	uses near-child-first ordered traversal with entry-distance culling (Aila
	and Laine 2009) over reusable scratch stacks.

	Return type: { Build, BuildSAH, ClearCaches }
	Example usage:
		local Tree = BVH.Build(Meshes, Mins, Maxs)
		local Hit, Distance = Tree:Raycast(Origin, Direction, 500)
--]=]

local Lazy = require("../Lazy")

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
local SAH_BINS = 8

local CachedNodeStack: { number }? = nil
local CachedDistStack: { number }? = nil

local function GetNodeStack(): { number }
	local Stack = CachedNodeStack
	if Stack then
		return Stack
	end
	local Built = table.create(64) :: { number }
	CachedNodeStack = Built
	return Built
end

local function GetDistStack(): { number }
	local Stack = CachedDistStack
	if Stack then
		return Stack
	end
	local Built = table.create(64) :: { number }
	CachedDistStack = Built
	return Built
end

local function SurfaceArea(Min: vector, Max: vector): number
	local E = Max - Min
	return E.x * E.y + E.y * E.z + E.z * E.x
end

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

	NodeLeft[NodeIndex] = LeftIdx
	NodeCount[NodeIndex] = -_RightIdx
	return NodeIndex
end

local function BuildSAHNode<T>(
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
	NextNode: { number },
	BinCount: { number },
	BinMin: { vector },
	BinMax: { vector },
	LeftArea: { number },
	LeftCnt: { number }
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

	local BestCost = math.huge
	local BestAxis = -1
	local BestSplit = 0
	local CExtent = CMax - CMin
	local InfV = vector.create(math.huge, math.huge, math.huge)
	local NegInfV = vector.create(-math.huge, -math.huge, -math.huge)

	for Axis = 0, 2 do
		local Ext = if Axis == 0 then CExtent.x elseif Axis == 1 then CExtent.y else CExtent.z
		if Ext <= 1e-6 then
			continue
		end
		local OriginA = if Axis == 0 then CMin.x elseif Axis == 1 then CMin.y else CMin.z
		local Scale = SAH_BINS / Ext

		for Bin = 1, SAH_BINS do
			BinCount[Bin] = 0
			BinMin[Bin] = InfV
			BinMax[Bin] = NegInfV
		end

		for Index = Start, End do
			local C = Centroids[Index]
			local Coord = if Axis == 0 then C.x elseif Axis == 1 then C.y else C.z
			local Bin = math.floor((Coord - OriginA) * Scale) + 1
			if Bin > SAH_BINS then
				Bin = SAH_BINS
			elseif Bin < 1 then
				Bin = 1
			end
			BinCount[Bin] += 1
			BinMin[Bin] = vector.min(BinMin[Bin], ItemMin[Index])
			BinMax[Bin] = vector.max(BinMax[Bin], ItemMax[Index])
		end

		local LMin = InfV
		local LMax = NegInfV
		local LC = 0
		for Bin = 1, SAH_BINS - 1 do
			local Bc = BinCount[Bin]
			LC += Bc
			LeftCnt[Bin] = LC
			if Bc > 0 then
				LMin = vector.min(LMin, BinMin[Bin])
				LMax = vector.max(LMax, BinMax[Bin])
			end
			LeftArea[Bin] = if LC > 0 then SurfaceArea(LMin, LMax) else 0
		end

		local RMin = InfV
		local RMax = NegInfV
		local RC = 0
		for Bin = SAH_BINS - 1, 1, -1 do
			local Bc = BinCount[Bin + 1]
			RC += Bc
			if Bc > 0 then
				RMin = vector.min(RMin, BinMin[Bin + 1])
				RMax = vector.max(RMax, BinMax[Bin + 1])
			end
			local LCb = LeftCnt[Bin]
			if LCb > 0 and RC > 0 then
				local Cost = LCb * LeftArea[Bin] + RC * SurfaceArea(RMin, RMax)
				if Cost < BestCost then
					BestCost = Cost
					BestAxis = Axis
					BestSplit = OriginA + (Bin / SAH_BINS) * Ext
				end
			end
		end
	end

	local Split: number
	if BestAxis == -1 then
		Split = bit32.rshift(Start + End, 1) + 1
	else
		local Left = Start
		local Right = End
		while Left <= Right do
			local C = Centroids[Left]
			local Val = if BestAxis == 0 then C.x elseif BestAxis == 1 then C.y else C.z
			if Val < BestSplit then
				Left += 1
			else
				Items[Left], Items[Right] = Items[Right], Items[Left]
				ItemMin[Left], ItemMin[Right] = ItemMin[Right], ItemMin[Left]
				ItemMax[Left], ItemMax[Right] = ItemMax[Right], ItemMax[Left]
				Centroids[Left], Centroids[Right] = Centroids[Right], Centroids[Left]
				Right -= 1
			end
		end
		Split = Left
		if Split <= Start or Split > End then
			Split = bit32.rshift(Start + End, 1) + 1
		end
	end

	local LeftIdx = BuildSAHNode(
		NodeMin, NodeMax, NodeLeft, NodeCount,
		Items, ItemMin, ItemMax, Centroids,
		Start, Split - 1, LeafSize, NextNode,
		BinCount, BinMin, BinMax, LeftArea, LeftCnt
	)
	local RightIdx = BuildSAHNode(
		NodeMin, NodeMax, NodeLeft, NodeCount,
		Items, ItemMin, ItemMax, Centroids,
		Split, End, LeafSize, NextNode,
		BinCount, BinMin, BinMax, LeftArea, LeftCnt
	)

	NodeLeft[NodeIndex] = LeftIdx
	NodeCount[NodeIndex] = -RightIdx
	return NodeIndex
end

local function BuildInternal<T>(
	Items: { T },
	Mins: { vector },
	Maxs: { vector },
	LeafSize: number?,
	UseSAH: boolean
): BVH<T>
	local Count = #Items
	if #Mins < Count or #Maxs < Count then
		error(`BVH.Build Mins ({#Mins}) and Maxs ({#Maxs}) must have at least {Count} entries`, 3)
	end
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

	if UseSAH then
		BuildSAHNode(
			NodeMin, NodeMax, NodeLeft, NodeCount,
			CopyItems, CopyMin, CopyMax, Centroids,
			1, Count, MaxLeaf, NextNode,
			table.create(SAH_BINS) :: { number },
			table.create(SAH_BINS) :: { vector },
			table.create(SAH_BINS) :: { vector },
			table.create(SAH_BINS) :: { number },
			table.create(SAH_BINS) :: { number }
		)
	else
		BuildNode(
			NodeMin, NodeMax, NodeLeft, NodeCount,
			CopyItems, CopyMin, CopyMax, Centroids,
			1, Count, MaxLeaf, NextNode
		)
	end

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

local function Build<T>(Items: { T }, Mins: { vector }, Maxs: { vector }, LeafSize: number?): BVH<T>
	return BuildInternal(Items, Mins, Maxs, LeafSize, false)
end

local function BuildSAH<T>(Items: { T }, Mins: { vector }, Maxs: { vector }, LeafSize: number?): BVH<T>
	return BuildInternal(Items, Mins, Maxs, LeafSize, true)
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

	local Stack = GetNodeStack()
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
	if self.NodeSize == 0 or Radius ~= Radius or Radius < 0 then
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

	local Stack = GetNodeStack()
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
	if Best ~= Best or Best < 0 or (Direction.x == 0 and Direction.y == 0 and Direction.z == 0) then
		return nil, nil
	end
	local HitItem: T? = nil
	local InvDir = vector.create(
		if Direction.x == 0 then 1e30 else 1 / Direction.x,
		if Direction.y == 0 then 1e30 else 1 / Direction.y,
		if Direction.z == 0 then 1e30 else 1 / Direction.z
	)

	local NodeMin = self.NodeMin
	local NodeMax = self.NodeMax
	local NodeLeft = self.NodeLeft
	local NodeCount = self.NodeCount
	local Items = self.Items
	local ItemMin = self.ItemMin
	local ItemMax = self.ItemMax

	local RootDist = RayBoxDistance(Origin, InvDir, NodeMin[1], NodeMax[1], Best)
	if not RootDist then
		return nil, nil
	end

	local Stack = GetNodeStack()
	local DistStack = GetDistStack()
	local Top = 1
	Stack[1] = 1
	DistStack[1] = RootDist

	while Top > 0 do
		local EntryDist = DistStack[Top]
		local Idx = Stack[Top]
		Top -= 1
		if EntryDist >= Best then
			continue
		end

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
					DistStack[Top + 1] = DistR
					Stack[Top + 2] = LeftIdx
					DistStack[Top + 2] = DistL
				else
					Stack[Top + 1] = LeftIdx
					DistStack[Top + 1] = DistL
					Stack[Top + 2] = RightIdx
					DistStack[Top + 2] = DistR
				end
				Top += 2
			elseif DistL ~= nil then
				Top += 1
				Stack[Top] = LeftIdx
				DistStack[Top] = DistL
			elseif DistR ~= nil then
				Top += 1
				Stack[Top] = RightIdx
				DistStack[Top] = DistR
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

local function ClearCaches(): ()
	CachedNodeStack = nil
	CachedDistStack = nil
end

Lazy.RegisterCacheCleaner(ClearCaches)

BVH.QueryBox = QueryBox :: any
BVH.QuerySphere = QuerySphere :: any
BVH.Raycast = Raycast :: any
BVH.Size = Size :: any

table.freeze(BVH)
return table.freeze({
	Build = Build,
	BuildSAH = BuildSAH,
	ClearCaches = ClearCaches,
})
