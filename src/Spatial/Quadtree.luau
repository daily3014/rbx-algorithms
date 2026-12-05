--!strict
--!optimize 2

--[=[
	Quadtree: 2D dynamic point quadtree storing coordinates in parallel columns
	per leaf node (no per-entry wrapper tables).

	Subdivides lazily when a leaf exceeds MaxItems and Depth < MaxDepth.

	Return type: { New: <T>(MinX: number, MinY: number, MaxX: number, MaxY: number, MaxItems: number?, MaxDepth: number?) -> Quadtree<T> }
	Example usage:
		local Tree = Quadtree.New(-500, -500, 500, 500)
		Tree:Insert(Unit, 12, -34)
		local Hits = Tree:QueryCircle(0, 0, 50)
--]=]

type QuadNode<T> = {
	MinX: number,
	MinY: number,
	MaxX: number,
	MaxY: number,
	MidX: number,
	MidY: number,
	Depth: number,
	Items: { T },
	Xs: { number },
	Ys: { number },
	Count: number,
	C0: QuadNode<T> | false,
	C1: QuadNode<T> | false,
	C2: QuadNode<T> | false,
	C3: QuadNode<T> | false,
}

type QuadtreeData<T> = {
	Root: QuadNode<T>,
	MaxItems: number,
	MaxDepth: number,
	Count: number,
}

type QuadtreeImpl<T> = {
	__index: QuadtreeImpl<T>,
	Insert: (self: Quadtree<T>, Item: T, X: number, Y: number) -> boolean,
	Remove: (self: Quadtree<T>, Item: T, X: number, Y: number) -> boolean,
	QueryBox: (self: Quadtree<T>, MinX: number, MinY: number, MaxX: number, MaxY: number, Out: { T }?) -> { T },
	QueryCircle: (self: Quadtree<T>, CenterX: number, CenterY: number, Radius: number, Out: { T }?) -> { T },
	Size: (self: Quadtree<T>) -> number,
	Clear: (self: Quadtree<T>) -> (),
}

export type Quadtree<T> = setmetatable<QuadtreeData<T>, QuadtreeImpl<T>>

local DEFAULT_MAX_ITEMS = 8
local DEFAULT_MAX_DEPTH = 8

local function MakeNode<T>(MinX: number, MinY: number, MaxX: number, MaxY: number, Depth: number): QuadNode<T>
	return {
		MinX = MinX,
		MinY = MinY,
		MaxX = MaxX,
		MaxY = MaxY,
		MidX = (MinX + MaxX) * 0.5,
		MidY = (MinY + MaxY) * 0.5,
		Depth = Depth,
		Items = {},
		Xs = {},
		Ys = {},
		Count = 0,
		C0 = false,
		C1 = false,
		C2 = false,
		C3 = false,
	}
end

@native
local function ChildFor<T>(Node: QuadNode<T>, X: number, Y: number): QuadNode<T>
	if X < Node.MidX then
		if Y < Node.MidY then
			return Node.C0 :: QuadNode<T>
		end
		return Node.C2 :: QuadNode<T>
	end
	if Y < Node.MidY then
		return Node.C1 :: QuadNode<T>
	end
	return Node.C3 :: QuadNode<T>
end

local function Subdivide<T>(Node: QuadNode<T>): ()
	local MinX, MinY, MaxX, MaxY = Node.MinX, Node.MinY, Node.MaxX, Node.MaxY
	local MidX, MidY = Node.MidX, Node.MidY
	local NextDepth = Node.Depth + 1

	Node.C0 = MakeNode(MinX, MinY, MidX, MidY, NextDepth)
	Node.C1 = MakeNode(MidX, MinY, MaxX, MidY, NextDepth)
	Node.C2 = MakeNode(MinX, MidY, MidX, MaxY, NextDepth)
	Node.C3 = MakeNode(MidX, MidY, MaxX, MaxY, NextDepth)

	local Items = Node.Items
	local Xs = Node.Xs
	local Ys = Node.Ys
	for Index = 1, Node.Count do
		local X = Xs[Index]
		local Y = Ys[Index]
		local Target = ChildFor(Node, X, Y)
		local Slot = Target.Count + 1
		Target.Count = Slot
		Target.Items[Slot] = Items[Index]
		Target.Xs[Slot] = X
		Target.Ys[Slot] = Y
	end

	table.clear(Items)
	table.clear(Xs)
	table.clear(Ys)
	Node.Count = 0
end

local Quadtree = {} :: QuadtreeImpl<any>
Quadtree.__index = Quadtree

local function New<T>(
	MinX: number,
	MinY: number,
	MaxX: number,
	MaxY: number,
	MaxItems: number?,
	MaxDepth: number?
): Quadtree<T>
	if MinX ~= MinX or MaxX ~= MaxX or MinY ~= MinY or MaxY ~= MaxY or MinX >= MaxX or MinY >= MaxY then
		error("Quadtree.New expected finite MinX < MaxX and MinY < MaxY", 2)
	end

	local Data: QuadtreeData<T> = {
		Root = MakeNode(MinX, MinY, MaxX, MaxY, 0),
		MaxItems = if MaxItems ~= nil then math.max(1, math.floor(MaxItems)) else DEFAULT_MAX_ITEMS,
		MaxDepth = if MaxDepth ~= nil then math.max(1, math.floor(MaxDepth)) else DEFAULT_MAX_DEPTH,
		Count = 0,
	}
	return setmetatable(Data, Quadtree) :: any
end

@native
local function Insert<T>(self: QuadtreeData<T>, Item: T, X: number, Y: number): boolean
	local Node = self.Root
	if X < Node.MinX or X > Node.MaxX or Y < Node.MinY or Y > Node.MaxY then
		return false
	end

	local MaxItems = self.MaxItems
	local MaxDepth = self.MaxDepth

	while true do
		if Node.C0 then
			Node = ChildFor(Node, X, Y)
		elseif Node.Count >= MaxItems and Node.Depth < MaxDepth then
			Subdivide(Node)
			Node = ChildFor(Node, X, Y)
		else
			local Slot = Node.Count + 1
			Node.Count = Slot
			Node.Items[Slot] = Item
			Node.Xs[Slot] = X
			Node.Ys[Slot] = Y
			self.Count += 1
			return true
		end
	end
end

@native
local function Remove<T>(self: QuadtreeData<T>, Item: T, X: number, Y: number): boolean
	local Node = self.Root
	if X < Node.MinX or X > Node.MaxX or Y < Node.MinY or Y > Node.MaxY then
		return false
	end

	while Node.C0 do
		Node = ChildFor(Node, X, Y)
	end

	local Items = Node.Items
	local Count = Node.Count
	for Index = 1, Count do
		if Items[Index] == Item then
			local Xs = Node.Xs
			local Ys = Node.Ys
			if Index ~= Count then
				Items[Index] = Items[Count]
				Xs[Index] = Xs[Count]
				Ys[Index] = Ys[Count]
			end
			Items[Count] = nil :: any
			Xs[Count] = nil :: any
			Ys[Count] = nil :: any
			Node.Count = Count - 1
			self.Count -= 1
			return true
		end
	end

	return false
end

@native
local function QueryBoxNode<T>(
	Node: QuadNode<T>,
	MinX: number,
	MinY: number,
	MaxX: number,
	MaxY: number,
	Results: { T },
	OutCount: number
): number
	if Node.MaxX < MinX or Node.MinX > MaxX or Node.MaxY < MinY or Node.MinY > MaxY then
		return OutCount
	end

	local NextCount = OutCount
	if Node.C0 then
		NextCount = QueryBoxNode(Node.C0 :: QuadNode<T>, MinX, MinY, MaxX, MaxY, Results, NextCount)
		NextCount = QueryBoxNode(Node.C1 :: QuadNode<T>, MinX, MinY, MaxX, MaxY, Results, NextCount)
		NextCount = QueryBoxNode(Node.C2 :: QuadNode<T>, MinX, MinY, MaxX, MaxY, Results, NextCount)
		NextCount = QueryBoxNode(Node.C3 :: QuadNode<T>, MinX, MinY, MaxX, MaxY, Results, NextCount)
		return NextCount
	end

	local Items = Node.Items
	local Xs = Node.Xs
	local Ys = Node.Ys
	for Index = 1, Node.Count do
		local X = Xs[Index]
		local Y = Ys[Index]
		if X >= MinX and X <= MaxX and Y >= MinY and Y <= MaxY then
			NextCount += 1
			Results[NextCount] = Items[Index]
		end
	end
	return NextCount
end

@native
local function QueryCircleNode<T>(
	Node: QuadNode<T>,
	CenterX: number,
	CenterY: number,
	RadiusSq: number,
	Results: { T },
	OutCount: number
): number
	local ClosestX = math.min(math.max(CenterX, Node.MinX), Node.MaxX)
	local ClosestY = math.min(math.max(CenterY, Node.MinY), Node.MaxY)
	local Dx = CenterX - ClosestX
	local Dy = CenterY - ClosestY
	if Dx * Dx + Dy * Dy > RadiusSq then
		return OutCount
	end

	local NextCount = OutCount
	if Node.C0 then
		NextCount = QueryCircleNode(Node.C0 :: QuadNode<T>, CenterX, CenterY, RadiusSq, Results, NextCount)
		NextCount = QueryCircleNode(Node.C1 :: QuadNode<T>, CenterX, CenterY, RadiusSq, Results, NextCount)
		NextCount = QueryCircleNode(Node.C2 :: QuadNode<T>, CenterX, CenterY, RadiusSq, Results, NextCount)
		NextCount = QueryCircleNode(Node.C3 :: QuadNode<T>, CenterX, CenterY, RadiusSq, Results, NextCount)
		return NextCount
	end

	local Items = Node.Items
	local Xs = Node.Xs
	local Ys = Node.Ys
	for Index = 1, Node.Count do
		local Px = Xs[Index] - CenterX
		local Py = Ys[Index] - CenterY
		if Px * Px + Py * Py <= RadiusSq then
			NextCount += 1
			Results[NextCount] = Items[Index]
		end
	end
	return NextCount
end

@native
local function QueryBox<T>(
	self: QuadtreeData<T>,
	MinX: number,
	MinY: number,
	MaxX: number,
	MaxY: number,
	Out: { T }?
): { T }
	local Results = if Out ~= nil then Out else {}
	QueryBoxNode(self.Root, MinX, MinY, MaxX, MaxY, Results, #Results)
	return Results
end

@native
local function QueryCircle<T>(
	self: QuadtreeData<T>,
	CenterX: number,
	CenterY: number,
	Radius: number,
	Out: { T }?
): { T }
	local Results = if Out ~= nil then Out else {}
	if Radius ~= Radius or Radius < 0 then
		return Results
	end
	QueryCircleNode(self.Root, CenterX, CenterY, Radius * Radius, Results, #Results)
	return Results
end

@native
local function Size<T>(self: QuadtreeData<T>): number
	return self.Count
end

function Quadtree.Clear<T>(self: Quadtree<T>): ()
	local Root = self.Root
	self.Root = MakeNode(Root.MinX, Root.MinY, Root.MaxX, Root.MaxY, 0)
	self.Count = 0
end

Quadtree.Insert = Insert :: any
Quadtree.Remove = Remove :: any
Quadtree.QueryBox = QueryBox :: any
Quadtree.QueryCircle = QueryCircle :: any
Quadtree.Size = Size :: any

table.freeze(Quadtree)
return table.freeze({
	New = New,
})
