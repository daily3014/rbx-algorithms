--!strict
local Testing = require("./")
local Algorithms = require("../src")

Testing.Describe("Lazy & Entry", function()
	Testing.Test("Lazy group access returns modules on first index", function()
		Testing.Expect(Algorithms.Checksums.CRC32("The quick brown fox jumps over the lazy dog.")).ToBe(0x519025E9)
		Testing.Expect(Algorithms.Checksums.Adler32("Wikipedia")).ToBe(0x11e60398)
		Testing.Expect(Algorithms.Encoding.JSON.Encode({ A = 1 })).ToBe('{"A":1}')
		Testing.Expect(Algorithms.Encoding.Hexadecimal.ToHex(buffer.fromstring("Hello"))).ToBe("48656c6c6f")
		Testing.Expect(buffer.tostring(Algorithms.Compression.LZ4.Decompress(Algorithms.Compression.LZ4.Compress("Hello World!")))).ToBe("Hello World!")
		Testing.Expect(Algorithms.Encoding.MessagePack.Decode(Algorithms.Encoding.MessagePack.Encode({ A = 1 })).A).ToBe(1)
	end)

	Testing.Test("Preload loads wildcards and specific modules", function()
		Algorithms.Preload({ "Checksums/*", "Compression/*", "DataStructures/*", "Encoding/*", "Pathfinding/*", "Search/*", "Sorting/*", "Spatial/*" })
		Testing.Expect(Algorithms.Checksums.CRC32("")).ToBe(0)
	end)

	Testing.Test("ClearCaches runs cleanly and preserves functionality", function()
		Algorithms.ClearCaches()
		Testing.Expect(Algorithms.Checksums.CRC32("The quick brown fox jumps over the lazy dog.")).ToBe(0x519025E9)
		Testing.Expect(Algorithms.Encoding.JSON.Decode('{"ok":true}').ok).ToBe(true)
	end)

	Testing.Test("Groups are read-only and reject invalid keys", function()
		Testing.Expect(function()
			local _ = (Algorithms :: any).DoesNotExist
		end).ToThrow()

		Testing.Expect(function()
			(Algorithms.Checksums :: any).CRC32 = function() return 0 end
		end).ToThrow()
	end)
end)

return 0
