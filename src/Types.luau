--!strict

--[=[
	Types: re-exports the library's public group types from their owners.

	Return type: 0
--]=]

local Root = require("./")
local Checksums = require("./Checksums")
local Compression = require("./Compression")
local DataStructures = require("./DataStructures")
local Encoding = require("./Encoding")
local Pathfinding = require("./Pathfinding")
local Search = require("./Search")
local Sorting = require("./Sorting")
local Spatial = require("./Spatial")

export type Checksums = Checksums.Checksums
export type Compression = Compression.Compression
export type DataStructures = DataStructures.DataStructures
export type Encoding = Encoding.Encoding
export type Pathfinding = Pathfinding.Pathfinding
export type Search = Search.Search
export type Sorting = Sorting.Sorting
export type Spatial = Spatial.Spatial
export type Groups = Root.Algorithms

return 0
