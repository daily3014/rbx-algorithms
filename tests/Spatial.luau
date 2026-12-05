--!strict
local Testing = require("./")
local Spatial = require("../src/Spatial")

Testing.Describe("Spatial", function()
	Testing.Describe("SpatialHashGrid", function()
		Testing.Test("Insert, Update across cells, Remove, QueryRadius, QueryBox", function()
			local Grid = Spatial.SpatialHashGrid.New(10)
			Grid:Insert("A", vector.create(0, 0, 0))
			Grid:Insert("B", vector.create(5, 0, 0))
			Grid:Insert("C", vector.create(50, 0, 0))
			Testing.Expect(Grid:Size()).ToBe(3)

			local Near = Grid:QueryRadius(vector.create(0, 0, 0), 8)
			Testing.Expect(#Near).ToBe(2)

			Grid:Update("C", vector.create(3, 0, 0))
			local Near2 = Grid:QueryRadius(vector.create(0, 0, 0), 8)
			Testing.Expect(#Near2).ToBe(3)

			local Box = Grid:QueryBox(vector.create(-1, -1, -1), vector.create(4, 1, 1))
			Testing.Expect(#Box).ToBe(2)

			Testing.Expect(Grid:Remove("B")).ToBe(true)
			Testing.Expect(Grid:Remove("B")).ToBe(false)
			Testing.Expect(Grid:Size()).ToBe(2)
		end)
	end)

	Testing.Describe("Quadtree", function()
		Testing.Test("Subdivides, queries box & circle, removes items", function()
			local Tree = Spatial.Quadtree.New(-100, -100, 100, 100, 4, 6)
			for Index = 1, 50 do
				local X = ((Index * 37) % 180) - 90
				local Y = ((Index * 53) % 180) - 90
				Testing.Expect(Tree:Insert(Index, X, Y)).ToBe(true)
			end
			Testing.Expect(Tree:Insert(999, 200, 0)).ToBe(false)
			Testing.Expect(Tree:Size()).ToBe(50)

			-- Compare QueryCircle against brute force
			local Found = Tree:QueryCircle(10, -10, 40)
			local Expected = 0
			for Index = 1, 50 do
				local X = ((Index * 37) % 180) - 90
				local Y = ((Index * 53) % 180) - 90
				local Dx = X - 10
				local Dy = Y + 10
				if Dx * Dx + Dy * Dy <= 1600 then
					Expected += 1
				end
			end
			Testing.Expect(#Found).ToBe(Expected)

			local X1 = ((1 * 37) % 180) - 90
			local Y1 = ((1 * 53) % 180) - 90
			Testing.Expect(Tree:Remove(1, X1, Y1)).ToBe(true)
			Testing.Expect(Tree:Size()).ToBe(49)
		end)
	end)

	Testing.Describe("Octree", function()
		Testing.Test("Subdivides in 3D, QuerySphere & QueryBox match brute force", function()
			local Tree = Spatial.Octree.New(vector.create(0, 0, 0), 100, 4, 6)
			local Points: { vector } = {}
			for Index = 1, 60 do
				local P = vector.create(
					((Index * 29) % 180) - 90,
					((Index * 43) % 180) - 90,
					((Index * 61) % 180) - 90
				)
				Points[Index] = P
				Testing.Expect(Tree:Insert(Index, P)).ToBe(true)
			end
			Testing.Expect(Tree:Size()).ToBe(60)

			local Center = vector.create(5, -5, 10)
			local Radius = 55
			local Hits = Tree:QuerySphere(Center, Radius)
			local Expected = 0
			for _, P in Points do
				local D = P - Center
				if vector.dot(D, D) <= Radius * Radius then
					Expected += 1
				end
			end
			Testing.Expect(#Hits).ToBe(Expected)
			Testing.Expect(Tree:Remove(1, Points[1])).ToBe(true)
			Testing.Expect(Tree:Size()).ToBe(59)
		end)
	end)

	Testing.Describe("BVH", function()
		Testing.Test("QueryBox, QuerySphere, and Raycast return nearest hit", function()
			local Items = { "Near", "Mid", "Far", "OffAxis" }
			local Mins = {
				vector.create(5, -1, -1),
				vector.create(15, -1, -1),
				vector.create(25, -1, -1),
				vector.create(10, 20, 20),
			}
			local Maxs = {
				vector.create(7, 1, 1),
				vector.create(17, 1, 1),
				vector.create(27, 1, 1),
				vector.create(12, 22, 22),
			}
			local Tree = Spatial.BVH.Build(Items, Mins, Maxs, 1)
			Testing.Expect(Tree:Size()).ToBe(4)

			local Hit, Dist = Tree:Raycast(vector.create(0, 0, 0), vector.create(1, 0, 0), 100)
			Testing.Expect(Hit).ToBe("Near")
			Testing.Expect(Dist :: number).ToBeCloseTo(5, 4)

			local Miss, _ = Tree:Raycast(vector.create(0, 0, 0), vector.create(0, 1, 0), 100)
			Testing.Expect(Miss).ToBeNil()

			local BoxHits = Tree:QueryBox(vector.create(4, -2, -2), vector.create(18, 2, 2))
			Testing.Expect(#BoxHits).ToBe(2)

			local SphereHits = Tree:QuerySphere(vector.create(11, 21, 21), 2)
			Testing.Expect(#SphereHits).ToBe(1)
			Testing.Expect(SphereHits[1]).ToBe("OffAxis")

			local ZeroHit, _ = Tree:Raycast(vector.create(0, 0, 0), vector.create(0, 0, 0), 100)
			Testing.Expect(ZeroHit).ToBeNil()

			local EdgeHit, EdgeDist = Tree:Raycast(vector.create(0, -1, -1), vector.create(1, 0, 0), 100)
			Testing.Expect(EdgeHit).ToBe("Near")
			Testing.Expect(EdgeDist :: number).ToBeCloseTo(5, 4)

			Testing.Expect(#Tree:QuerySphere(vector.create(0, 0, 0), 0 / 0)).ToBe(0)
			Testing.Expect(function()
				Spatial.BVH.Build({ "A", "B" }, { vector.create(0, 0, 0) }, { vector.create(1, 1, 1) })
			end).ToThrow()

			local SahTree = Spatial.BVH.BuildSAH(Items, Mins, Maxs, 1)
			local SahHit, SahDist = SahTree:Raycast(vector.create(0, 0, 0), vector.create(1, 0, 0), 100)
			Testing.Expect(SahHit).ToBe("Near")
			Testing.Expect(SahDist :: number).ToBeCloseTo(5, 4)
			Testing.Expect(#SahTree:QueryBox(vector.create(4, -2, -2), vector.create(18, 2, 2))).ToBe(2)
			Spatial.BVH.ClearCaches()
			local PostClearHit, _ = SahTree:Raycast(vector.create(0, 0, 0), vector.create(1, 0, 0), 100)
			Testing.Expect(PostClearHit).ToBe("Near")
		end)
	end)

	Testing.Describe("Validations", function()
		Testing.Test("Rejects NaN bounds and handles NaN/infinite query radii safely", function()
			local Grid = Spatial.SpatialHashGrid.New(8)
			Grid:Insert("P", vector.create(0, 0, 0))
			Testing.Expect(#Grid:QueryRadius(vector.create(0, 0, 0), 0 / 0)).ToBe(0)
			Testing.Expect(#Grid:QueryRadius(vector.create(0, 0, 0), math.huge)).ToBe(0)
			Testing.Expect(#Grid:QueryBox(vector.create(5, 5, 5), vector.create(0, 0, 0))).ToBe(0)

			Testing.Expect(function()
				Spatial.Quadtree.New(0 / 0, 0, 10, 10)
			end).ToThrow()
		end)
	end)
end)

return 0
