--!strict
--!optimize 2

--[=[
	DataStructures: lazy group exposing core data structures (RingBuffer,
	SinglyLinkedList, DoublyLinkedList, BinaryHeap, BitSet, LRUCache,
	DisjointSet, SlotMap, Trie, BloomFilter, UltraLogLog).

	Return type: read-only DataStructures group table
	Example usage:
		local Queue = Algorithms.DataStructures.RingBuffer.New(64)
--]=]

local Lazy = require("./Lazy")

local DataStructures = Lazy.Group("DataStructures", {
	RingBuffer = function()
		return require("@self/RingBuffer")
	end,
	SinglyLinkedList = function()
		return require("@self/SinglyLinkedList")
	end,
	DoublyLinkedList = function()
		return require("@self/DoublyLinkedList")
	end,
	BinaryHeap = function()
		return require("@self/BinaryHeap")
	end,
	BitSet = function()
		return require("@self/BitSet")
	end,
	LRUCache = function()
		return require("@self/LRUCache")
	end,
	DisjointSet = function()
		return require("@self/DisjointSet")
	end,
	SlotMap = function()
		return require("@self/SlotMap")
	end,
	Trie = function()
		return require("@self/Trie")
	end,
	BloomFilter = function()
		return require("@self/BloomFilter")
	end,
	UltraLogLog = function()
		return require("@self/UltraLogLog")
	end,
})

export type DataStructures = typeof(DataStructures)

return DataStructures
