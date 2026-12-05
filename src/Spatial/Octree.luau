--!strict
--!optimize 2

--[=[
	Octree: 3D dynamic point octree using native SIMD vector bounds and
	parallel Item/Position columns per leaf node.

	Return type: { New: <T>(Center: vector, HalfSize: number, MaxItems: number?, MaxDepth: number?) -> Octree<T> }
	Example usage:
		local Tree = Octree.New(vector.create(0, 0, 0), 512)
		Tree:Insert(Entity, vector.create(10, 5, -20))
		local Nearby = Tree:QuerySphere(vector.create(0, 0, 0), 50)
--]=]

type OctNode<T> = {
	Min: vector,
	Max: vector,
	Center: vector,
	HalfSize: number,
	Depth: number,
	Items: { T },
	Positions: { vector },
	Count: number,
	Children: { OctNode<T> } | false,
}

type OctreeData<T> = {
	Root: OctNode<T>,
	MaxItems: number,
	MaxDepth: number,
	Count: number,
}

type OctreeImpl<T> = {
	__index: OctreeImpl<T>,
	Insert: (self: Octree<T>, Item: T, Position: vector) -> boolean,
	Remove: (self: Octree<T>, Item: T, Position: vector) -> boolean,
	QueryBox: (self: Octree<T>, Min: vector, Max: vector, Out: { T }?) -> { T },
	QuerySphere: (self: Octree<T>, Center: vector, Radius: number, Out: { T }?) -> { T },
	Size: (self: Octree<T>) -> number,
	Clear: (self: Octree<T>) -> (),
}

export type Octree<T> = setmetatable<OctreeData<T>, OctreeImpl<T>>

local DEFAULT_MAX_ITEMS = 8
local DEFAULT_MAX_DEPTH = 8

local function MakeNode<T>(Center: vector, HalfSize: number, Depth: number): OctNode<T>
	local Extent = vector.create(HalfSize, HalfSize, HalfSize)
	return {
		Min = Center - Extent,
		Max = Center + Extent,
		Center = Center,
		HalfSize = HalfSize,
		Depth = Depth,
		Items = {},
		Positions = {},
		Count = 0,
		Children = false,
	}
end

@native
local function OctantIndex(Center: vector, Position: vector): number
	local Index = 1
	if Position.x >= Center.x then
		Index += 1
	end
	if Position.y >= Center.y then
		Index += 2
	end
	if Position.z >= Center.z then
		Index += 4
	end
	return Index
end

local function Subdivide<T>(Node: OctNode<T>): ()
	local Quarter = Node.HalfSize * 0.5
	local C = Node.Center
	local NextDepth = Node.Depth + 1
	local Children = table.create(8) :: { OctNode<T> }

	for Index = 0, 7 do
		local Ox = if bit32.btest(Index, 1) then Quarter else -Quarter
		local Oy = if bit32.btest(Index, 2) then Quarter else -Quarter
		local Oz = if bit32.btest(Index, 4) then Quarter else -Quarter
		Children[Index + 1] = MakeNode(C + vector.create(Ox, Oy, Oz), Quarter, NextDepth)
	end

	Node.Children = Children

	local Items = Node.Items
	local Positions = Node.Positions
	for Index = 1, Node.Count do
		local Pos = Positions[Index]
		local Child = Children[OctantIndex(C, Pos)]
		local Slot = Child.Count + 1
		Child.Count = Slot
		Child.Items[Slot] = Items[Index]
		Child.Positions[Slot] = Pos
	end

	table.clear(Items)
	table.clear(Positions)
	Node.Count = 0
end

local Octree = {} :: OctreeImpl<any>
Octree.__index = Octree

local function New<T>(
	Center: vector,
	HalfSize: number,
	MaxItems: number?,
	MaxDepth: number?
): Octree<T>
	if type(HalfSize) ~= "number" or HalfSize ~= HalfSize or HalfSize <= 0 or HalfSize == math.huge then
		error(`Octree.New expected a positive HalfSize, got {HalfSize}`, 2)
	end

	local Data: OctreeData<T> = {
		Root = MakeNode(Center, HalfSize, 0),
		MaxItems = if MaxItems ~= nil then math.max(1, math.floor(MaxItems)) else DEFAULT_MAX_ITEMS,
		MaxDepth = if MaxDepth ~= nil then math.max(1, math.floor(MaxDepth)) else DEFAULT_MAX_DEPTH,
		Count = 0,
	}
	return setmetatable(Data, Octree) :: any
end

@native
local function Insert<T>(self: OctreeData<T>, Item: T, Position: vector): boolean
	local Node = self.Root
	local Min = Node.Min
	local Max = Node.Max
	if
		Position.x < Min.x
		or Position.x > Max.x
		or Position.y < Min.y
		or Position.y > Max.y
		or Position.z < Min.z
		or Position.z > Max.z
	then
		return false
	end

	local MaxItems = self.MaxItems
	local MaxDepth = self.MaxDepth

	while true do
		local Children = Node.Children
		if Children then
			Node = Children[OctantIndex(Node.Center, Position)]
		elseif Node.Count >= MaxItems and Node.Depth < MaxDepth then
			Subdivide(Node)
			Node = (Node.Children :: { OctNode<T> })[OctantIndex(Node.Center, Position)]
		else
			local Slot = Node.Count + 1
			Node.Count = Slot
			Node.Items[Slot] = Item
			Node.Positions[Slot] = Position
			self.Count += 1
			return true
		end
	end
end

@native
local function Remove<T>(self: OctreeData<T>, Item: T, Position: vector): boolean
	local Node = self.Root
	local Min = Node.Min
	local Max = Node.Max
	if
		Position.x < Min.x
		or Position.x > Max.x
		or Position.y < Min.y
		or Position.y > Max.y
		or Position.z < Min.z
		or Position.z > Max.z
	then
		return false
	end

	while Node.Children do
		Node = (Node.Children :: { OctNode<T> })[OctantIndex(Node.Center, Position)]
	end

	local Items = Node.Items
	local Count = Node.Count
	for Index = 1, Count do
		if Items[Index] == Item then
			local Positions = Node.Positions
			if Index ~= Count then
				Items[Index] = Items[Count]
				Positions[Index] = Positions[Count]
			end
			Items[Count] = nil :: any
			Positions[Count] = nil :: any
			Node.Count = Count - 1
			self.Count -= 1
			return true
		end
	end

	return false
end

@native
local function QueryBoxNode<T>(
	Node: OctNode<T>,
	Min: vector,
	Max: vector,
	Results: { T },
	OutCount: number
): number
	local NMin = Node.Min
	local NMax = Node.Max
	if
		NMax.x < Min.x
		or NMin.x > Max.x
		or NMax.y < Min.y
		or NMin.y > Max.y
		or NMax.z < Min.z
		or NMin.z > Max.z
	then
		return OutCount
	end

	local NextCount = OutCount
	local Children = Node.Children
	if Children then
		for Index = 1, 8 do
			NextCount = QueryBoxNode(Children[Index], Min, Max, Results, NextCount)
		end
		return NextCount
	end

	local Items = Node.Items
	local Positions = Node.Positions
	local MinX, MinY, MinZ = Min.x, Min.y, Min.z
	local MaxX, MaxY, MaxZ = Max.x, Max.y, Max.z
	for Index = 1, Node.Count do
		local P: vector = Positions[Index]
		if P.x >= MinX and P.x <= MaxX and P.y >= MinY and P.y <= MaxY and P.z >= MinZ and P.z <= MaxZ then
			NextCount += 1
			Results[NextCount] = Items[Index]
		end
	end
	return NextCount
end

@native
local function QuerySphereNode<T>(
	Node: OctNode<T>,
	Center: vector,
	RadiusSq: number,
	Results: { T },
	OutCount: number
): number
	local Closest = vector.min(vector.max(Center, Node.Min), Node.Max)
	local Delta = Center - Closest
	if vector.dot(Delta, Delta) > RadiusSq then
		return OutCount
	end

	local NextCount = OutCount
	local Children = Node.Children
	if Children then
		for Index = 1, 8 do
			NextCount = QuerySphereNode(Children[Index], Center, RadiusSq, Results, NextCount)
		end
		return NextCount
	end

	local Items = Node.Items
	local Positions = Node.Positions
	for Index = 1, Node.Count do
		local Diff = Positions[Index] - Center
		if vector.dot(Diff, Diff) <= RadiusSq then
			NextCount += 1
			Results[NextCount] = Items[Index]
		end
	end
	return NextCount
end

@native
local function QueryBox<T>(self: OctreeData<T>, Min: vector, Max: vector, Out: { T }?): { T }
	local Results = if Out ~= nil then Out else {}
	QueryBoxNode(self.Root, Min, Max, Results, #Results)
	return Results
end

@native
local function QuerySphere<T>(self: OctreeData<T>, Center: vector, Radius: number, Out: { T }?): { T }
	local Results = if Out ~= nil then Out else {}
	if Radius ~= Radius or Radius < 0 then
		return Results
	end
	QuerySphereNode(self.Root, Center, Radius * Radius, Results, #Results)
	return Results
end

@native
local function Size<T>(self: OctreeData<T>): number
	return self.Count
end

function Octree.Clear<T>(self: Octree<T>): ()
	local Root = self.Root
	self.Root = MakeNode(Root.Center, Root.HalfSize, 0)
	self.Count = 0
end

Octree.Insert = Insert :: any
Octree.Remove = Remove :: any
Octree.QueryBox = QueryBox :: any
Octree.QuerySphere = QuerySphere :: any
Octree.Size = Size :: any

table.freeze(Octree)
return table.freeze({
	New = New,
})
