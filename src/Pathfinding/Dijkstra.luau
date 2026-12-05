--!strict
--!optimize 2

--[=[
	Dijkstra: weighted single-source shortest path over arbitrary graphs backed
	by BinaryHeap.

	Pass Goal ~= nil to stop as soon as Goal is settled, or nil to compute
	distances to every reachable node. Negative edge weights are rejected.

	Return type: { Search, ReconstructPath }
	Example usage:
		local Distances, CameFrom = Dijkstra.Search("A", "D", GetNeighbors)
		local Path = Dijkstra.ReconstructPath(CameFrom, "A", "D")
--]=]

local BinaryHeap = require("../DataStructures/BinaryHeap")

export type Edge<Node> = {
	Node: Node,
	Cost: number,
}

export type NeighborFn<Node> = (Current: Node) -> { Edge<Node> }

local function Search<Node>(
	Start: Node,
	Goal: Node?,
	GetNeighbors: NeighborFn<Node>
): ({ [Node]: number }, { [Node]: Node })
	local Distances: { [Node]: number } = { [Start] = 0 }
	local CameFrom: { [Node]: Node } = {}
	local Settled: { [Node]: boolean } = {}
	local Open = BinaryHeap.New(32)
	Open:Push(Start, 0)

	while not Open:IsEmpty() do
		local Current, CurrentDist = Open:Pop()
		local NodeCurrent = Current :: Node
		if Settled[NodeCurrent] then
			continue
		end
		Settled[NodeCurrent] = true

		if Goal ~= nil and NodeCurrent == Goal then
			break
		end

		local Dist = CurrentDist :: number
		local Edges = GetNeighbors(NodeCurrent)
		for Index = 1, #Edges do
			local Edge = Edges[Index]
			local Cost = Edge.Cost
			if Cost < 0 then
				error("Dijkstra does not support negative edge weights", 2)
			end
			local NextNode = Edge.Node
			if Settled[NextNode] then
				continue
			end
			local Candidate = Dist + Cost
			local Existing = Distances[NextNode]
			if Existing == nil or Candidate < Existing then
				Distances[NextNode] = Candidate
				CameFrom[NextNode] = NodeCurrent
				Open:Push(NextNode, Candidate)
			end
		end
	end

	return Distances, CameFrom
end

local function ReconstructPath<Node>(CameFrom: { [Node]: Node }, Start: Node, Goal: Node): { Node }?
	if Start == Goal then
		return { Start }
	end
	if CameFrom[Goal] == nil then
		return nil
	end

	local Reversed: { Node } = {}
	local Current: Node? = Goal
	local Len = 0
	while Current ~= nil do
		Len += 1
		Reversed[Len] = Current
		if Current == Start then
			break
		end
		Current = CameFrom[Current]
	end

	if Reversed[Len] ~= Start then
		return nil
	end

	local Path = table.create(Len) :: { Node }
	for Index = 1, Len do
		Path[Index] = Reversed[Len - Index + 1]
	end
	return Path
end

return table.freeze({
	Search = Search,
	ReconstructPath = ReconstructPath,
})
