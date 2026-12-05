--!strict
local Testing = require("./")
local DataStructures = require("../src/DataStructures")

Testing.Describe("DataStructures", function()
	Testing.Describe("RingBuffer", function()
		Testing.Test("FIFO push, pop, wraparound, and auto-grow", function()
			local Queue = DataStructures.RingBuffer.New(4)
			Testing.Expect(Queue:IsEmpty()).ToBe(true)
			for Index = 1, 10 do
				Testing.Expect(Queue:Push(Index)).ToBe(true)
			end
			Testing.Expect(Queue:Size()).ToBe(10)
			Testing.Expect(Queue:Peek()).ToBe(1)
			Testing.Expect(Queue:PeekBack()).ToBe(10)
			Testing.Expect(Queue:At(5)).ToBe(5)

			for Index = 1, 5 do
				Testing.Expect(Queue:Pop()).ToBe(Index)
			end
			for Index = 11, 16 do
				Queue:Push(Index)
			end
			local Collected = {}
			for _, Value in Queue do
				table.insert(Collected, Value)
			end
			Testing.Expect(#Collected).ToBe(11)
			Testing.Expect(Collected[1]).ToBe(6)
			Testing.Expect(Collected[11]).ToBe(16)
		end)

		Testing.Test("Fixed capacity rejects overflow and PushBatch counts inserted", function()
			local Queue = DataStructures.RingBuffer.New(4, true)
			Testing.Expect(Queue:PushBatch(1, 2, 3, 4, 5)).ToBe(4)
			Testing.Expect(Queue:IsFull()).ToBe(true)
			Testing.Expect(Queue:Push(99)).ToBe(false)
			Queue:Clear()
			Testing.Expect(Queue:IsEmpty()).ToBe(true)
		end)
	end)

	Testing.Describe("SinglyLinkedList", function()
		Testing.Test("PushFront, PushBack, InsertAfter, RemoveAfter, PopFront, iter", function()
			local List = DataStructures.SinglyLinkedList.New()
			local N1 = List:PushBack("A")
			local N3 = List:PushBack("C")
			List:PushFront("Start")
			local N2 = List:InsertAfter(N1, "B")
			Testing.Expect(List:Size()).ToBe(4)
			Testing.Expect(List:PeekFront()).ToBe("Start")
			Testing.Expect(List:PeekBack()).ToBe("C")

			Testing.Expect(List:RemoveAfter(N2)).ToBe("C")
			Testing.Expect(N3.Value).ToBe("C")
			Testing.Expect(List:PeekBack()).ToBe("B")

			local Out = {}
			for _, Value in List do
				table.insert(Out, Value)
			end
			Testing.Expect(table.concat(Out, ",")).ToBe("Start,A,B")
			Testing.Expect(List:PopFront()).ToBe("Start")
			Testing.Expect(List:PopFront()).ToBe("A")
			Testing.Expect(List:PopFront()).ToBe("B")
			Testing.Expect(List:PopFront()).ToBeNil()
			Testing.Expect(List:IsEmpty()).ToBe(true)
		end)
	end)

	Testing.Describe("DoublyLinkedList", function()
		Testing.Test("Push, Pop, Remove middle, MoveToFront, MoveToBack, idempotent remove", function()
			local List = DataStructures.DoublyLinkedList.New()
			local A = List:PushBack("A")
			local B = List:PushBack("B")
			local C = List:PushBack("C")
			List:InsertBefore(B, "AB")
			List:InsertAfter(B, "BC")
			Testing.Expect(List:Size()).ToBe(5)

			List:MoveToFront(C)
			List:MoveToBack(A)
			Testing.Expect(List:PeekFront()).ToBe("C")
			Testing.Expect(List:PeekBack()).ToBe("A")

			Testing.Expect(List:Remove(B)).ToBe(true)
			Testing.Expect(List:Remove(B)).ToBe(false)
			Testing.Expect(List:PopFront()).ToBe("C")
			Testing.Expect(List:PopBack()).ToBe("A")

			local Out = {}
			for _, Value in List do
				table.insert(Out, Value)
			end
			Testing.Expect(table.concat(Out, ",")).ToBe("AB,BC")
		end)
	end)

	Testing.Describe("BinaryHeap", function()
		Testing.Test("Min-heap ordering and ReplaceTop", function()
			local Heap = DataStructures.BinaryHeap.New(8)
			local Inputs = { 42, 7, 19, 1, 88, 3, 15, 7, -5, 100 }
			for _, Value in Inputs do
				Heap:Push(Value, Value)
			end
			local ReplacedItem, ReplacedPrio = Heap:ReplaceTop(20, 20)
			Testing.Expect(ReplacedItem).ToBe(-5)
			Testing.Expect(ReplacedPrio).ToBe(-5)

			local Previous = -math.huge
			local Popped = 0
			while not Heap:IsEmpty() do
				local Item, Prio = Heap:Pop()
				Testing.Expect(Item).ToBe(Prio)
				Testing.Expect(Prio :: number).ToBeGreaterThanOrEqual(Previous)
				Previous = Prio :: number
				Popped += 1
			end
			Testing.Expect(Popped).ToBe(#Inputs)
		end)
	end)

	Testing.Describe("BitSet", function()
		Testing.Test("Set, Clear, Toggle, PopCount, NextSetBit, bitwise ops", function()
			local A = DataStructures.BitSet.New(130)
			A:Set(0)
			A:Set(31)
			A:Set(32)
			A:Set(129)
			Testing.Expect(A:Test(32)).ToBe(true)
			Testing.Expect(A:Test(33)).ToBe(false)
			Testing.Expect(A:PopCount()).ToBe(4)

			local Found = {}
			local Cursor = A:NextSetBit(0)
			while Cursor ~= nil do
				table.insert(Found, Cursor)
				Cursor = A:NextSetBit(Cursor + 1)
			end
			Testing.Expect(table.concat(Found, ",")).ToBe("0,31,32,129")

			local B = A:Clone()
			B:Toggle(32)
			B:Set(64)
			A:And(B)
			Testing.Expect(A:PopCount()).ToBe(3)
			A:Or(B)
			Testing.Expect(A:Test(64)).ToBe(true)
			A:Not()
			Testing.Expect(A:PopCount()).ToBe(130 - 4)
			A:Fill()
			Testing.Expect(A:PopCount()).ToBe(130)
		end)
	end)

	Testing.Describe("LRUCache", function()
		Testing.Test("Evicts least recently used and recycles nodes", function()
			local Cache = DataStructures.LRUCache.New(3)
			Cache:Set("A", 1)
			Cache:Set("B", 2)
			Cache:Set("C", 3)
			Testing.Expect(Cache:Get("A")).ToBe(1)
			Cache:Set("D", 4)
			Testing.Expect(Cache:Has("B")).ToBe(false)
			Testing.Expect(Cache:Get("A")).ToBe(1)
			Testing.Expect(Cache:Get("C")).ToBe(3)
			Testing.Expect(Cache:Get("D")).ToBe(4)
			Testing.Expect(Cache:Delete("C")).ToBe(true)
			Testing.Expect(Cache:Size()).ToBe(2)
		end)
	end)

	Testing.Describe("DisjointSet", function()
		Testing.Test("Union, Find, Connected, ComponentCount, Reset", function()
			local Sets = DataStructures.DisjointSet.New(10)
			Testing.Expect(Sets:ComponentCount()).ToBe(10)
			Testing.Expect(Sets:Union(1, 2)).ToBe(true)
			Testing.Expect(Sets:Union(2, 3)).ToBe(true)
			Testing.Expect(Sets:Union(1, 3)).ToBe(false)
			Testing.Expect(Sets:Connected(1, 3)).ToBe(true)
			Testing.Expect(Sets:Connected(1, 4)).ToBe(false)
			Testing.Expect(Sets:ComponentCount()).ToBe(8)
			Sets:Reset()
			Testing.Expect(Sets:Connected(1, 3)).ToBe(false)
			Testing.Expect(Sets:ComponentCount()).ToBe(10)
		end)
	end)

	Testing.Describe("SlotMap", function()
		Testing.Test("Generational handles reject stale access after slot reuse", function()
			local Pool = DataStructures.SlotMap.New(2)
			local H1 = Pool:Insert("First")
			local H2 = Pool:Insert("Second")
			local H3 = Pool:Insert("Third")
			Testing.Expect(Pool:Get(H1)).ToBe("First")
			Testing.Expect(Pool:Remove(H1)).ToBe("First")
			Testing.Expect(Pool:IsValid(H1)).ToBe(false)
			Testing.Expect(Pool:Get(H1)).ToBeNil()

			local H4 = Pool:Insert("Reused")
			Testing.Expect(Pool:Get(H1)).ToBeNil()
			Testing.Expect(Pool:Get(H4)).ToBe("Reused")
			Testing.Expect(Pool:Set(H2, "Updated")).ToBe(true)
			Testing.Expect(Pool:Get(H2)).ToBe("Updated")
			Testing.Expect(Pool:Size()).ToBe(3)

			local Count = 0
			for Handle, _ in Pool do
				Testing.Expect(Pool:IsValid(Handle)).ToBe(true)
				Count += 1
			end
			Testing.Expect(Count).ToBe(3)
			Testing.Expect(Pool:Get(H3)).ToBe("Third")
		end)
	end)

	Testing.Describe("Trie", function()
		Testing.Test("Insert, Get, HasPrefix, CollectPrefix, Remove with pruning", function()
			local Tree = DataStructures.Trie.New()
			Tree:Insert("apple", 1)
			Tree:Insert("app", 2)
			Tree:Insert("apricot", 3)
			Tree:Insert("banana", 4)
			Testing.Expect(Tree:Size()).ToBe(4)
			Testing.Expect(Tree:Get("app")).ToBe(2)
			Testing.Expect(Tree:HasPrefix("apr")).ToBe(true)
			Testing.Expect(Tree:HasPrefix("cat")).ToBe(false)

			local Matches = Tree:CollectPrefix("ap")
			Testing.Expect(#Matches).ToBe(3)
			Testing.Expect(Tree:Remove("apricot")).ToBe(true)
			Testing.Expect(Tree:HasPrefix("apr")).ToBe(false)
			Testing.Expect(Tree:Size()).ToBe(3)
		end)
	end)

	Testing.Describe("BloomFilter", function()
		Testing.Test("Zero false negatives and low false positive rate", function()
			local Filter = DataStructures.BloomFilter.New(500, 0.01)
			for Index = 1, 500 do
				Filter:Add(`key_{Index}`)
			end
			for Index = 1, 500 do
				Testing.Expect(Filter:MightContain(`key_{Index}`)).ToBe(true)
			end
			local FalsePositives = 0
			for Index = 501, 1500 do
				if Filter:MightContain(`key_{Index}`) then
					FalsePositives += 1
				end
			end
			Testing.Expect(FalsePositives).ToBeLessThan(35)
		end)
	end)

	Testing.Describe("Bounds Validations", function()
		Testing.Test("BitSet and DisjointSet reject out-of-bounds indices", function()
			local Bits = DataStructures.BitSet.New(10)
			Testing.Expect(function()
				Bits:Set(10)
			end).ToThrow()
			Testing.Expect(function()
				Bits:Clear(-1)
			end).ToThrow()
			Testing.Expect(Bits:Test(10)).ToBe(false)
			Testing.Expect(Bits:PopCount()).ToBe(0)

			local Sets = DataStructures.DisjointSet.New(5)
			Testing.Expect(function()
				Sets:Find(0)
			end).ToThrow()
			Testing.Expect(function()
				Sets:Union(1, 6)
			end).ToThrow()
			Testing.Expect(Sets:ComponentCount()).ToBe(5)
		end)
	end)
end)

return 0
