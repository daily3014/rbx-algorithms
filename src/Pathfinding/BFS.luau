--!strict
--!optimize 2

--[=[
	BFS: breadth-first shortest path and bounded flood fill backed by RingBuffer
	for O(1) queue operations.

	Return type: { ShortestPath, FloodFill }
	Example usage:
		local Path = BFS.ShortestPath("Start", "End", GetNeighbors)
		local Distances = BFS.FloodFill("Start", GetNeighbors, 5)
--]=]

local RingBuffer = require("../DataStructures/RingBuffer")

export type NeighborFn<Node> = (Current: Node) -> { Node }

local function ShortestPath<Node>(
	Start: Node,
	Goal: Node,
	GetNeighbors: NeighborFn<Node>
): { Node }?
	if Start == Goal then
		return { Start }
	end

	local Queue = RingBuffer.New(32)
	local Visited: { [Node]: boolean } = { [Start] = true }
	local CameFrom: { [Node]: Node } = {}
	Queue:Push(Start)

	while not Queue:IsEmpty() do
		local Current = Queue:Pop() :: Node
		local Neighbors = GetNeighbors(Current)
		for Index = 1, #Neighbors do
			local NextNode = Neighbors[Index]
			if not Visited[NextNode] then
				Visited[NextNode] = true
				CameFrom[NextNode] = Current
				if NextNode == Goal then
					local Reversed: { Node } = {}
					local Step: Node? = Goal
					local Len = 0
					while Step ~= nil do
						Len += 1
						Reversed[Len] = Step
						Step = CameFrom[Step]
					end
					local Path = table.create(Len) :: { Node }
					for OutIndex = 1, Len do
						Path[OutIndex] = Reversed[Len - OutIndex + 1]
					end
					return Path
				end
				Queue:Push(NextNode)
			end
		end
	end

	return nil
end

local function FloodFill<Node>(
	Start: Node,
	GetNeighbors: NeighborFn<Node>,
	MaxDepth: number?
): { [Node]: number }
	local Limit = if MaxDepth ~= nil then MaxDepth else math.huge
	local Distances: { [Node]: number } = { [Start] = 0 }
	if Limit <= 0 then
		return Distances
	end

	local Queue = RingBuffer.New(32)
	Queue:Push(Start)

	while not Queue:IsEmpty() do
		local Current = Queue:Pop() :: Node
		local NextDepth = Distances[Current] + 1
		if NextDepth > Limit then
			continue
		end

		local Neighbors = GetNeighbors(Current)
		for Index = 1, #Neighbors do
			local NextNode = Neighbors[Index]
			if Distances[NextNode] == nil then
				Distances[NextNode] = NextDepth
				Queue:Push(NextNode)
			end
		end
	end

	return Distances
end

return table.freeze({
	ShortestPath = ShortestPath,
	FloodFill = FloodFill,
})
