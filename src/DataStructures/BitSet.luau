--!strict
--!optimize 2

--[=[
	BitSet: buffer-backed dense bit array (0-indexed: 0 .. BitCount - 1).

	Packs 32 bits per u32 word. PopCount uses SWAR bit-counting across u32 words
	(passing ARM-unfriendly masks as parameters so they stay in registers), and
	NextSetBit skips zero words using bit32.countrz.

	Return type: the BitSet class
	Example usage:
		local Bits = BitSet.New(1024)
		Bits:Set(42)
		if Bits:Test(42) then ... end
--]=]

type BitSetData = {
	Data: buffer,
	BitCount: number,
	WordCount: number,
	TailMask: number,
}

type BitSetImpl = {
	__index: BitSetImpl,
	New: (BitCount: number) -> BitSet,
	Set: (self: BitSet, Index: number) -> (),
	Clear: (self: BitSet, Index: number) -> (),
	Toggle: (self: BitSet, Index: number) -> (),
	Test: (self: BitSet, Index: number) -> boolean,
	Fill: (self: BitSet) -> (),
	ClearAll: (self: BitSet) -> (),
	PopCount: (self: BitSet) -> number,
	NextSetBit: (self: BitSet, FromIndex: number) -> number?,
	And: (self: BitSet, Other: BitSet) -> (),
	Or: (self: BitSet, Other: BitSet) -> (),
	Xor: (self: BitSet, Other: BitSet) -> (),
	Not: (self: BitSet) -> (),
	Clone: (self: BitSet) -> BitSet,
	Capacity: (self: BitSet) -> number,
}

export type BitSet = setmetatable<BitSetData, BitSetImpl>

local BitSet = {} :: BitSetImpl
BitSet.__index = BitSet

function BitSet.New(BitCount: number): BitSet
	if type(BitCount) ~= "number" or BitCount ~= BitCount or BitCount < 1 or BitCount == math.huge then
		error(`BitSet.New expected a positive bit count, got {BitCount}`, 2)
	end

	local Bits = math.floor(BitCount)
	local WordCount = bit32.rshift(Bits + 31, 5)
	local Remainder = bit32.band(Bits, 31)
	local TailMask = if Remainder == 0 then 0xFFFFFFFF else bit32.lshift(1, Remainder) - 1

	local Data: BitSetData = {
		Data = buffer.create(bit32.lshift(WordCount, 2)),
		BitCount = Bits,
		WordCount = WordCount,
		TailMask = TailMask,
	}
	return setmetatable(Data, BitSet) :: BitSet
end

@native
local function Set(self: BitSetData, Index: number): ()
	if Index < 0 or Index >= self.BitCount or Index ~= Index then
		error(`BitSet.Set index {Index} out of bounds [0, {self.BitCount - 1}]`, 2)
	end
	local ByteOff = bit32.lshift(bit32.rshift(Index, 5), 2)
	local Data = self.Data
	buffer.writeu32(Data, ByteOff, bit32.bor(buffer.readu32(Data, ByteOff), bit32.lshift(1, bit32.band(Index, 31))))
end

@native
local function Clear(self: BitSetData, Index: number): ()
	if Index < 0 or Index >= self.BitCount or Index ~= Index then
		error(`BitSet.Clear index {Index} out of bounds [0, {self.BitCount - 1}]`, 2)
	end
	local ByteOff = bit32.lshift(bit32.rshift(Index, 5), 2)
	local Data = self.Data
	buffer.writeu32(Data, ByteOff, bit32.band(buffer.readu32(Data, ByteOff), bit32.bnot(bit32.lshift(1, bit32.band(Index, 31)))))
end

@native
local function Toggle(self: BitSetData, Index: number): ()
	if Index < 0 or Index >= self.BitCount or Index ~= Index then
		error(`BitSet.Toggle index {Index} out of bounds [0, {self.BitCount - 1}]`, 2)
	end
	local ByteOff = bit32.lshift(bit32.rshift(Index, 5), 2)
	local Data = self.Data
	buffer.writeu32(Data, ByteOff, bit32.bxor(buffer.readu32(Data, ByteOff), bit32.lshift(1, bit32.band(Index, 31))))
end

@native
local function Test(self: BitSetData, Index: number): boolean
	if Index < 0 or Index >= self.BitCount or Index ~= Index then
		return false
	end
	local ByteOff = bit32.lshift(bit32.rshift(Index, 5), 2)
	return bit32.btest(buffer.readu32(self.Data, ByteOff), bit32.lshift(1, bit32.band(Index, 31)))
end

-- Mask constants passed as parameters so ARM keeps them in registers across the word loop
@native
local function CountBitsBuffer(
	Data: buffer,
	ByteLen: number,
	M55: number,
	M33: number,
	M0F: number
): number
	local Total = 0
	for Offset = 0, ByteLen - 4, 4 do
		local W = buffer.readu32(Data, Offset)
		W = bit32.bor(W - bit32.band(bit32.rshift(W, 1), M55), 0)
		W = bit32.bor(bit32.band(W, M33) + bit32.band(bit32.rshift(W, 2), M33), 0)
		W = bit32.band(bit32.bor(W + bit32.rshift(W, 4), 0), M0F)
		W = bit32.bor(W + bit32.rshift(W, 8), 0)
		W = bit32.band(bit32.bor(W + bit32.rshift(W, 16), 0), 0x3F)
		Total += W
	end
	return Total
end

@native
local function PopCount(self: BitSetData): number
	return CountBitsBuffer(self.Data, bit32.lshift(self.WordCount, 2), 0x55555555, 0x33333333, 0x0F0F0F0F)
end

@native
local function NextSetBitCore(Data: buffer, WordCount: number, FromIndex: number): number?
	local WordIndex = bit32.rshift(FromIndex, 5)
	if WordIndex >= WordCount then
		return nil
	end

	local BitOffset = bit32.band(FromIndex, 31)
	local FirstWord = bit32.band(buffer.readu32(Data, bit32.lshift(WordIndex, 2)), bit32.lshift(0xFFFFFFFF, BitOffset))
	if FirstWord ~= 0 then
		return bit32.bor(bit32.lshift(WordIndex, 5), bit32.countrz(FirstWord))
	end

	for Index = WordIndex + 1, WordCount - 1 do
		local W = buffer.readu32(Data, bit32.lshift(Index, 2))
		if W ~= 0 then
			return bit32.bor(bit32.lshift(Index, 5), bit32.countrz(W))
		end
	end

	return nil
end

@native
local function NextSetBit(self: BitSetData, FromIndex: number): number?
	local Start = if FromIndex < 0 then 0 else FromIndex
	if Start >= self.BitCount then
		return nil
	end
	return NextSetBitCore(self.Data, self.WordCount, Start)
end

@native
local function AndCore(Dst: buffer, Src: buffer, ByteLen: number): ()
	for Offset = 0, ByteLen - 4, 4 do
		buffer.writeu32(Dst, Offset, bit32.band(buffer.readu32(Dst, Offset), buffer.readu32(Src, Offset)))
	end
end

@native
local function OrCore(Dst: buffer, Src: buffer, ByteLen: number): ()
	for Offset = 0, ByteLen - 4, 4 do
		buffer.writeu32(Dst, Offset, bit32.bor(buffer.readu32(Dst, Offset), buffer.readu32(Src, Offset)))
	end
end

@native
local function XorCore(Dst: buffer, Src: buffer, ByteLen: number): ()
	for Offset = 0, ByteLen - 4, 4 do
		buffer.writeu32(Dst, Offset, bit32.bxor(buffer.readu32(Dst, Offset), buffer.readu32(Src, Offset)))
	end
end

@native
local function NotCore(Dst: buffer, ByteLen: number, TailMask: number): ()
	for Offset = 0, ByteLen - 4, 4 do
		buffer.writeu32(Dst, Offset, bit32.bnot(buffer.readu32(Dst, Offset)))
	end
	local LastOff = ByteLen - 4
	buffer.writeu32(Dst, LastOff, bit32.band(buffer.readu32(Dst, LastOff), TailMask))
end

function BitSet.Fill(self: BitSet): ()
	local ByteLen = bit32.lshift(self.WordCount, 2)
	buffer.fill(self.Data, 0, 0xFF, ByteLen)
	buffer.writeu32(self.Data, ByteLen - 4, self.TailMask)
end

function BitSet.ClearAll(self: BitSet): ()
	buffer.fill(self.Data, 0, 0)
end

function BitSet.And(self: BitSet, Other: BitSet): ()
	local Words = math.min(self.WordCount, Other.WordCount)
	AndCore(self.Data, Other.Data, bit32.lshift(Words, 2))
	if self.WordCount > Words then
		buffer.fill(self.Data, bit32.lshift(Words, 2), 0)
	end
end

function BitSet.Or(self: BitSet, Other: BitSet): ()
	local Words = math.min(self.WordCount, Other.WordCount)
	local ByteLen = bit32.lshift(Words, 2)
	OrCore(self.Data, Other.Data, ByteLen)
	local LastOff = bit32.lshift(self.WordCount - 1, 2)
	buffer.writeu32(self.Data, LastOff, bit32.band(buffer.readu32(self.Data, LastOff), self.TailMask))
end

function BitSet.Xor(self: BitSet, Other: BitSet): ()
	local Words = math.min(self.WordCount, Other.WordCount)
	local ByteLen = bit32.lshift(Words, 2)
	XorCore(self.Data, Other.Data, ByteLen)
	local LastOff = bit32.lshift(self.WordCount - 1, 2)
	buffer.writeu32(self.Data, LastOff, bit32.band(buffer.readu32(self.Data, LastOff), self.TailMask))
end

function BitSet.Not(self: BitSet): ()
	NotCore(self.Data, bit32.lshift(self.WordCount, 2), self.TailMask)
end

function BitSet.Clone(self: BitSet): BitSet
	local ByteLen = bit32.lshift(self.WordCount, 2)
	local Copy = buffer.create(ByteLen)
	buffer.copy(Copy, 0, self.Data, 0, ByteLen)
	local Data: BitSetData = {
		Data = Copy,
		BitCount = self.BitCount,
		WordCount = self.WordCount,
		TailMask = self.TailMask,
	}
	return setmetatable(Data, BitSet) :: BitSet
end

@native
local function Capacity(self: BitSetData): number
	return self.BitCount
end

BitSet.Set = Set :: any
BitSet.Clear = Clear :: any
BitSet.Toggle = Toggle :: any
BitSet.Test = Test :: any
BitSet.PopCount = PopCount :: any
BitSet.NextSetBit = NextSetBit :: any
BitSet.Capacity = Capacity :: any

table.freeze(BitSet)
return BitSet
