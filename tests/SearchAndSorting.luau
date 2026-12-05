--!strict
local Testing = require("./")
local Search = require("../src/Search")
local Sorting = require("../src/Sorting")

Testing.Describe("Search & Sorting", function()
	Testing.Describe("BinarySearch", function()
		Testing.Test("Find, LowerBound, UpperBound on numbers and custom records", function()
			local Data = { 1, 3, 5, 5, 5, 9, 12 }
			Testing.Expect(Search.BinarySearch.Find(Data, 9)).ToBe(6)
			Testing.Expect(Search.BinarySearch.Find(Data, 4)).ToBeNil()
			Testing.Expect(Search.BinarySearch.LowerBound(Data, 5)).ToBe(3)
			Testing.Expect(Search.BinarySearch.UpperBound(Data, 5)).ToBe(6)
			Testing.Expect(Search.BinarySearch.LowerBound(Data, 100)).ToBe(8)

			local Records = { { Id = 10 }, { Id = 20 }, { Id = 30 } }
			local Idx = Search.BinarySearch.Find(Records, { Id = 20 }, function(A, B)
				return A.Id - B.Id
			end)
			Testing.Expect(Idx).ToBe(2)
		end)
	end)

	Testing.Describe("RadixSort", function()
		Testing.Test("SortU32, SortI32, SortF32, and SortIndicesF32 match table.sort", function()
			local N = 500
			local U32Buf = buffer.create(N * 4)
			local U32Ref: { number } = table.create(N) :: { number }
			for Index = 0, N - 1 do
				local Val = ((Index * 2654435761) % 4294967296)
				buffer.writeu32(U32Buf, Index * 4, Val)
				U32Ref[Index + 1] = Val
			end
			Sorting.RadixSort.SortU32(U32Buf)
			table.sort(U32Ref)
			for Index = 0, N - 1 do
				Testing.Expect(buffer.readu32(U32Buf, Index * 4)).ToBe(U32Ref[Index + 1])
			end

			local I32Buf = buffer.create(6 * 4)
			local I32Input = { -100000, 50, -1, 0, 2147483647, -2147483648 }
			for Index, Val in I32Input do
				buffer.writei32(I32Buf, (Index - 1) * 4, Val)
			end
			Sorting.RadixSort.SortI32(I32Buf)
			table.sort(I32Input)
			for Index, Expected in I32Input do
				Testing.Expect(buffer.readi32(I32Buf, (Index - 1) * 4)).ToBe(Expected)
			end

			local F32Buf = buffer.create(7 * 4)
			local F32Input = { 3.5, -100.25, 0.0, -0.5, 1024.0, -1.0, 0.125 }
			for Index, Val in F32Input do
				buffer.writef32(F32Buf, (Index - 1) * 4, Val)
			end
			Sorting.RadixSort.SortF32(F32Buf)
			table.sort(F32Input)
			for Index, Expected in F32Input do
				Testing.Expect(buffer.readf32(F32Buf, (Index - 1) * 4)).ToBe(Expected)
			end

			local Keys = buffer.create(4 * 4)
			local Indices = buffer.create(4 * 4)
			buffer.writef32(Keys, 0, 30.0)
			buffer.writef32(Keys, 4, -5.0)
			buffer.writef32(Keys, 8, 10.0)
			buffer.writef32(Keys, 12, -20.0)
			for I = 0, 3 do
				buffer.writeu32(Indices, I * 4, I)
			end
			Sorting.RadixSort.SortIndicesF32(Keys, Indices, 4)
			Testing.Expect(buffer.readu32(Indices, 0)).ToBe(3)
			Testing.Expect(buffer.readu32(Indices, 4)).ToBe(1)
			Testing.Expect(buffer.readu32(Indices, 8)).ToBe(2)
			Testing.Expect(buffer.readu32(Indices, 12)).ToBe(0)
		end)
	end)

	Testing.Describe("FuzzySearch", function()
		Testing.Test("Levenshtein, DamerauLevenshtein, JaroWinkler, Rank", function()
			Testing.Expect(Search.FuzzySearch.Levenshtein("kitten", "sitting")).ToBe(3)
			Testing.Expect(Search.FuzzySearch.Levenshtein("flaw", "lawn")).ToBe(2)
			Testing.Expect(Search.FuzzySearch.DamerauLevenshtein("hte", "the")).ToBe(1)
			Testing.Expect(Search.FuzzySearch.DamerauLevenshtein("ca", "abc")).ToBe(3)
			Testing.Expect(Search.FuzzySearch.Levenshtein("hte", "the")).ToBe(2)

			local LongA = string.rep("abcdefghij", 4) .. "xy"
			local LongB = string.rep("abcdefghij", 4) .. "yx"
			Testing.Expect(Search.FuzzySearch.Levenshtein(LongA, LongB)).ToBe(2)
			Testing.Expect(Search.FuzzySearch.DamerauLevenshtein(LongA, LongB)).ToBe(1)
			Testing.Expect(Search.FuzzySearch.Levenshtein("short", LongA)).ToBe(Search.FuzzySearch.Levenshtein(LongA, "short"))
			Testing.Expect(Search.FuzzySearch.DamerauLevenshtein("short", LongA)).ToBe(Search.FuzzySearch.DamerauLevenshtein(LongA, "short"))

			local JW = Search.FuzzySearch.JaroWinkler("MARTHA", "MARHTA")
			Testing.Expect(JW).ToBeCloseTo(0.9611, 3)

			local Ranked = Search.FuzzySearch.Rank("swrd", { "Shield", "Sword", "Bow", "Swordfish" }, 2)
			Testing.Expect(#Ranked).ToBe(2)
			Testing.Expect(Ranked[1].Value).ToBe("Sword")
		end)
	end)

	Testing.Describe("StringSearch", function()
		Testing.Test("FindBMH, FindKMP, and FindAll match on strings and buffers", function()
			local Text = "abracadabra abracadabra"
			local Buf = buffer.fromstring(Text)
			Testing.Expect(Search.StringSearch.FindSunday(Text, "cadabra")).ToBe(4)
			Testing.Expect(Search.StringSearch.FindSunday(Buf, "cadabra", 5)).ToBe(16)
			Testing.Expect(Search.StringSearch.FindSunday(Text, "missing")).ToBeNil()
			Testing.Expect(Search.StringSearch.FindBMH(Text, "cadabra")).ToBe(4)
			Testing.Expect(Search.StringSearch.FindKMP(Buf, "cadabra")).ToBe(4)
			Testing.Expect(Search.StringSearch.FindBMH(Buf, "cadabra", 5)).ToBe(16)
			Testing.Expect(Search.StringSearch.FindKMP(Text, "missing")).ToBeNil()

			local All = Search.StringSearch.FindAll("aaaaa", "aa")
			Testing.Expect(#All).ToBe(4)
			Testing.Expect(All[1]).ToBe(0)
			Testing.Expect(All[4]).ToBe(3)
			Testing.Expect(Search.StringSearch.FindBMH(Text, "cadabra", 0 / 0)).ToBe(4)

			Testing.Expect(function()
				Sorting.RadixSort.SortU32(buffer.create(8), 4)
			end).ToThrow()
			Testing.Expect(function()
				Sorting.RadixSort.SortIndicesF32(buffer.create(16), buffer.create(8), 4)
			end).ToThrow()
		end)
	end)
end)

return 0
