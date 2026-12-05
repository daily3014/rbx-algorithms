--!strict
local Testing = require("../tests/")

Testing.Describe("Checksums", function()
	require("../tests/CRC32")
	require("../tests/Adler32")
end)

Testing.Describe("Compression", function()
	require("../tests/Compression")
end)

Testing.Describe("Encoding", function()
	require("../tests/Base64")
	require("../tests/JSON")
	require("../tests/MessagePack")
end)

Testing.Describe("DataStructures", function()
	require("../tests/DataStructures")
end)

Testing.Describe("Spatial", function()
	require("../tests/Spatial")
end)

Testing.Describe("Pathfinding", function()
	require("../tests/Pathfinding")
end)

Testing.Describe("Search & Sorting", function()
	require("../tests/SearchAndSorting")
end)

Testing.Describe("Library", function()
	require("../tests/Lazy")
end)

Testing.Complete()