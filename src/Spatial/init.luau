--!strict
--!optimize 2

--[=[
	Spatial: lazy group exposing spatial partitioning structures
	(SpatialHashGrid, Quadtree, Octree, BVH).

	Return type: read-only Spatial group table
	Example usage:
		local Grid = Algorithms.Spatial.SpatialHashGrid.New(16)
--]=]

local Lazy = require("./Lazy")

local Spatial = Lazy.Group("Spatial", {
	SpatialHashGrid = function()
		return require("@self/SpatialHashGrid")
	end,
	Quadtree = function()
		return require("@self/Quadtree")
	end,
	Octree = function()
		return require("@self/Octree")
	end,
	BVH = function()
		return require("@self/BVH")
	end,
})

export type Spatial = typeof(Spatial)

return Spatial
