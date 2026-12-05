--!strict
--!optimize 2

--[=[
	TopologicalSort: Kahn's O(V + E) topological ordering backed by RingBuffer.

	Edges maps each node to the list of nodes that depend on it (directed edges
	u -> v meaning u must come before v). Returns the sorted list, or nil and
	a reason string if the graph contains a cycle.

	Return type: { Sort }
	Example usage:
		local Order, Problem = TopologicalSort.Sort({ "A", "B", "C" }, { A = { "B" }, B = { "C" } })
--]=]

local RingBuffer = require("../DataStructures/RingBuffer")

local function Sort<Node>(Nodes: { Node }, Edges: { [Node]: { Node } }): ({ Node }?, string?)
	local NodeCount = #Nodes
	local InDegree: { [Node]: number } = {}
	for Index = 1, NodeCount do
		InDegree[Nodes[Index]] = 0
	end

	for Index = 1, NodeCount do
		local From = Nodes[Index]
		local Targets = Edges[From]
		if Targets then
			for EdgeIndex = 1, #Targets do
				local To = Targets[EdgeIndex]
				local Existing = InDegree[To]
				if Existing == nil then
					return nil, "edge references a node not present in Nodes"
				end
				InDegree[To] = Existing + 1
			end
		end
	end

	local Queue = RingBuffer.New(math.max(4, NodeCount))
	for Index = 1, NodeCount do
		local Node = Nodes[Index]
		if InDegree[Node] == 0 then
			Queue:Push(Node)
		end
	end

	local Ordered = table.create(NodeCount) :: { Node }
	local OutCount = 0

	while not Queue:IsEmpty() do
		local Current = Queue:Pop() :: Node
		OutCount += 1
		Ordered[OutCount] = Current

		local Targets = Edges[Current]
		if Targets then
			for EdgeIndex = 1, #Targets do
				local To = Targets[EdgeIndex]
				local Remaining = InDegree[To] - 1
				InDegree[To] = Remaining
				if Remaining == 0 then
					Queue:Push(To)
				end
			end
		end
	end

	if OutCount ~= NodeCount then
		return nil, "graph contains a cycle"
	end

	return Ordered, nil
end

return table.freeze({
	Sort = Sort,
})
