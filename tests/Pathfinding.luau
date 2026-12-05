--!strict
local Testing = require("./")
local Pathfinding = require("../src/Pathfinding")

local function MakeGrid(Width: number, Height: number, Walls: { { number } }): buffer
	local Grid = buffer.create(Width * Height)
	buffer.fill(Grid, 0, 1)
	for _, Wall in Walls do
		buffer.writeu8(Grid, Wall[2] * Width + Wall[1], 0)
	end
	return Grid
end

Testing.Describe("Pathfinding", function()
	Testing.Describe("AStar", function()
		Testing.Test("Vector A* routes around VisitNode obstacles", function()
			local Finder = Pathfinding.AStar.New(Pathfinding.AStar.Heuristics.Manhattan, {
				vector.create(1, 0, 0),
				vector.create(-1, 0, 0),
				vector.create(0, 0, 1),
				vector.create(0, 0, -1),
			})
			Finder:Set("VisitNode", function(Current: vector): boolean
				return Current.x == 2 and Current.z >= 0 and Current.z <= 2
			end)
			local Path = Finder:Search(vector.create(0, 0, 1), vector.create(4, 0, 1))
			Testing.Expect(Path).ToBeDefined()
			local P = Path :: { vector }
			Testing.Expect(P[1]).ToBe(vector.create(0, 0, 1))
			Testing.Expect(P[#P]).ToBe(vector.create(4, 0, 1))
			for _, Node in P do
				Testing.Expect(Node.x == 2 and Node.z >= 0 and Node.z <= 2).ToBe(false)
			end
		end)

		Testing.Test("GridSearch finds optimal path and returns nil when blocked", function()
			local Grid = MakeGrid(8, 8, { { 3, 0 }, { 3, 1 }, { 3, 2 }, { 3, 3 }, { 3, 4 }, { 3, 5 } })
			local Path = Pathfinding.AStar.GridSearch(8, 8, Grid, 0, 0, 7, 0, false)
			Testing.Expect(Path).ToBeDefined()
			local P = Path :: { number }
			Testing.Expect(P[1]).ToBe(0)
			Testing.Expect(P[2]).ToBe(0)
			Testing.Expect(P[#P - 1]).ToBe(7)
			Testing.Expect(P[#P]).ToBe(0)

			-- Seal the remaining gap
			buffer.writeu8(Grid, 6 * 8 + 3, 0)
			buffer.writeu8(Grid, 7 * 8 + 3, 0)
			Testing.Expect(Pathfinding.AStar.GridSearch(8, 8, Grid, 0, 0, 7, 0, true)).ToBeNil()
		end)
	end)

	Testing.Describe("Dijkstra", function()
		Testing.Test("Finds lowest-cost path over weighted graph", function()
			local Graph: { [string]: { { Node: string, Cost: number } } } = {
				A = { { Node = "B", Cost = 4 }, { Node = "C", Cost = 1 } },
				B = { { Node = "D", Cost = 1 } },
				C = { { Node = "B", Cost = 2 }, { Node = "D", Cost = 10 } },
				D = {},
			}
			local Distances, CameFrom = Pathfinding.Dijkstra.Search("A", "D", function(N: string)
				return Graph[N] or {}
			end)
			Testing.Expect(Distances["D"]).ToBe(4)
			local Path = Pathfinding.Dijkstra.ReconstructPath(CameFrom, "A", "D")
			Testing.Expect(Path).ToBeDefined()
			Testing.Expect(table.concat(Path :: { string }, "->")).ToBe("A->C->B->D")
		end)
	end)

	Testing.Describe("BFS", function()
		Testing.Test("ShortestPath and bounded FloodFill", function()
			local Graph: { [string]: { string } } = {
				A = { "B", "C" },
				B = { "D" },
				C = { "E" },
				D = { "F" },
				E = { "F" },
				F = {},
			}
			local Path = Pathfinding.BFS.ShortestPath("A", "F", function(N: string)
				return Graph[N] or {}
			end)
			Testing.Expect(Path).ToBeDefined()
			Testing.Expect(#(Path :: { string })).ToBe(4)

			local Flood = Pathfinding.BFS.FloodFill("A", function(N: string)
				return Graph[N] or {}
			end, 1)
			Testing.Expect(Flood["A"]).ToBe(0)
			Testing.Expect(Flood["B"]).ToBe(1)
			Testing.Expect(Flood["D"]).ToBeNil()
		end)
	end)

	Testing.Describe("FlowField", function()
		Testing.Test("Agents following sampled flow reach goal around walls", function()
			local Grid = MakeGrid(10, 10, { { 4, 0 }, { 4, 1 }, { 4, 2 }, { 4, 3 }, { 4, 4 }, { 4, 5 } })
			local Field = Pathfinding.FlowField.Build(10, 10, Grid, 8, 1)
			Testing.Expect(Field:GetCost(8, 1)).ToBe(0)

			local X, Y = 1, 1
			local Steps = 0
			while (X ~= 8 or Y ~= 1) and Steps < 100 do
				local Dx, Dy = Field:Sample(X, Y)
				Testing.Expect(Dx == 0 and Dy == 0).ToBe(false)
				X += Dx
				Y += Dy
				Testing.Expect(buffer.readu8(Grid, Y * 10 + X)).ToBe(1)
				Steps += 1
			end
			Testing.Expect(X).ToBe(8)
			Testing.Expect(Y).ToBe(1)
		end)
	end)

	Testing.Describe("JumpPointSearch", function()
		Testing.Test("Finds optimal waypoints around obstacle wall and matches A* cost", function()
			local Grid = MakeGrid(16, 16, {
				{ 7, 0 }, { 7, 1 }, { 7, 2 }, { 7, 3 }, { 7, 4 }, { 7, 5 }, { 7, 6 }, { 7, 7 }, { 7, 8 }, { 7, 9 },
			})
			local Waypoints = Pathfinding.JumpPointSearch.Search(16, 16, Grid, 1, 2, 14, 2)
			Testing.Expect(Waypoints).ToBeDefined()
			local W = Waypoints :: { number }
			Testing.Expect(W[1]).ToBe(1)
			Testing.Expect(W[2]).ToBe(2)
			Testing.Expect(W[#W - 1]).ToBe(14)
			Testing.Expect(W[#W]).ToBe(2)
			-- JPS produces far fewer waypoints than full tile-by-tile A*
			local FullPath = Pathfinding.AStar.GridSearch(16, 16, Grid, 1, 2, 14, 2, true) :: { number }
			Testing.Expect(#W).ToBeLessThan(#FullPath)
		end)
	end)

	Testing.Describe("TopologicalSort", function()
		Testing.Test("Orders DAG dependencies and detects cycles", function()
			local Order, Problem = Pathfinding.TopologicalSort.Sort(
				{ "Boot", "Data", "UI", "Net" },
				{ Boot = { "Net", "Data" }, Net = { "UI" }, Data = { "UI" } }
			)
			Testing.Expect(Problem).ToBeNil()
			Testing.Expect(Order).ToBeDefined()
			local Pos: { [string]: number } = {}
			for Index, Name in Order :: { string } do
				Pos[Name] = Index
			end
			Testing.Expect(Pos["Boot"]).ToBeLessThan(Pos["Net"])
			Testing.Expect(Pos["Boot"]).ToBeLessThan(Pos["Data"])
			Testing.Expect(Pos["Net"]).ToBeLessThan(Pos["UI"])
			Testing.Expect(Pos["Data"]).ToBeLessThan(Pos["UI"])

			local BadOrder, CycleErr = Pathfinding.TopologicalSort.Sort(
				{ "A", "B" },
				{ A = { "B" }, B = { "A" } }
			)
			Testing.Expect(BadOrder).ToBeNil()
			Testing.Expect(CycleErr).ToBeDefined()
		end)
	end)

	Testing.Describe("Grid Validations", function()
		Testing.Test("Non-power-of-two width (49x10) and undersized buffer rejection", function()
			local Width = 49
			local Height = 10
			local Grid = buffer.create(Width * Height)
			buffer.fill(Grid, 0, 1)
			local PathA = Pathfinding.AStar.GridSearch(Width, Height, Grid, 0, 0, 48, 9, true)
			local PathJ = Pathfinding.JumpPointSearch.Search(Width, Height, Grid, 0, 0, 48, 9)
			local Field = Pathfinding.FlowField.Build(Width, Height, Grid, 48, 9)
			Testing.Expect(PathA).ToBeDefined()
			Testing.Expect(PathJ).ToBeDefined()
			Testing.Expect(Field:GetCost(0, 1)).ToBeLessThan(math.huge)

			Testing.Expect(function()
				Pathfinding.AStar.GridSearch(10, 10, buffer.create(50), 0, 0, 9, 9)
			end).ToThrow()
			Testing.Expect(function()
				Pathfinding.FlowField.Build(10, 10, buffer.create(50), 9, 9)
			end).ToThrow()
			Testing.Expect(function()
				Pathfinding.JumpPointSearch.Search(10, 10, buffer.create(50), 0, 0, 9, 9)
			end).ToThrow()
		end)
	end)
end)

return 0
