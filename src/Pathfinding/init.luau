--!strict
--!optimize 2

--[=[
	Pathfinding: lazy group exposing graph and grid pathfinding algorithms
	(AStar, Dijkstra, BFS, FlowField, JumpPointSearch, TopologicalSort).

	Return type: read-only Pathfinding group table
	Example usage:
		local Path = Algorithms.Pathfinding.BFS.ShortestPath("A", "Z", GetNeighbors)
--]=]

local Lazy = require("./Lazy")

local Pathfinding = Lazy.Group("Pathfinding", {
	AStar = function()
		return require("@self/AStar")
	end,
	Dijkstra = function()
		return require("@self/Dijkstra")
	end,
	BFS = function()
		return require("@self/BFS")
	end,
	FlowField = function()
		return require("@self/FlowField")
	end,
	JumpPointSearch = function()
		return require("@self/JumpPointSearch")
	end,
	TopologicalSort = function()
		return require("@self/TopologicalSort")
	end,
})

export type Pathfinding = typeof(Pathfinding)

return Pathfinding
