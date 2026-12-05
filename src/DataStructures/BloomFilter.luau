--!strict
--!optimize 2

--[=[
	BloomFilter: buffer-backed probabilistic set using Kirsch-Mitzenmacher
	double hashing over fast 32-bit FNV-1a / Murmur3 mixing.

	Supports string and buffer keys. Zero false negatives; configurable false
	positive rate (default 0.01).

	Return type: the BloomFilter class
	Example usage:
		local Seen = BloomFilter.New(10000, 0.01)
		Seen:Add("item_42")
		if Seen:MightContain("item_42") then ... end
--]=]

local STRING_SCRATCH_SIZE = 256
local LN2 = math.log(2)
local LN2_SQ = LN2 * LN2

local StringScratch = buffer.create(STRING_SCRATCH_SIZE)

type BloomFilterData = {
	Bits: buffer,
	BitCount: number,
	HashCount: number,
	InvBitCount: number,
}

type BloomFilterImpl = {
	__index: BloomFilterImpl,
	New: (ExpectedItems: number, FalsePositiveRate: number?) -> BloomFilter,
	Add: (self: BloomFilter, Key: string | buffer) -> (),
	MightContain: (self: BloomFilter, Key: string | buffer) -> boolean,
	Clear: (self: BloomFilter) -> (),
	GetBitCount: (self: BloomFilter) -> number,
	GetHashCount: (self: BloomFilter) -> number,
}

export type BloomFilter = setmetatable<BloomFilterData, BloomFilterImpl>

@native
local function HashPair(Data: buffer, Length: number): (number, number)
	local H1 = 0x811C9DC5
	local H2 = 0x9E3779B9
	local Offset = 0
	local Stop4 = Length - 4

	while Offset <= Stop4 do
		local W = buffer.readu32(Data, Offset)
		H1 = bit32.bxor(H1, W)
		H1 = bit32.bor(bit32.lrotate(H1, 13) + H2, 0)
		H2 = bit32.bxor(H2, bit32.lrotate(W, 15))
		H2 = bit32.bor(bit32.lrotate(H2, 11) + H1, 0)
		Offset += 4
	end

	while Offset < Length do
		local B = buffer.readu8(Data, Offset)
		H1 = bit32.bxor(H1, B)
		H1 = bit32.bor(bit32.lrotate(H1, 7) + 0x9E3779B1, 0)
		H2 = bit32.bxor(H2, bit32.lshift(B, 17))
		H2 = bit32.bor(bit32.lrotate(H2, 13) + 0x85EBCA77, 0)
		Offset += 1
	end

	H1 = bit32.bxor(H1, Length)
	H1 = bit32.bxor(H1, bit32.rshift(H1, 16))
	H1 = bit32.bor(H1 + bit32.lshift(H1, 3), 0)
	H1 = bit32.bxor(H1, bit32.rshift(H1, 11))

	H2 = bit32.bxor(H2, bit32.lshift(Length, 1))
	H2 = bit32.bxor(H2, bit32.rshift(H2, 15))
	H2 = bit32.bor(H2 + bit32.lshift(H2, 5), 0)
	H2 = bit32.bxor(H2, bit32.rshift(H2, 12))
	H2 = bit32.bor(H2, 1)

	return H1, H2
end

@native
local function SetBits(Bits: buffer, BitCount: number, InvBitCount: number, HashCount: number, H1: number, H2: number): ()
	local Acc = H1
	for _ = 1, HashCount do
		local Index = Acc - math.floor(Acc * InvBitCount) * BitCount
		local ByteOff = bit32.lshift(bit32.rshift(Index, 5), 2)
		buffer.writeu32(Bits, ByteOff, bit32.bor(buffer.readu32(Bits, ByteOff), bit32.lshift(1, bit32.band(Index, 31))))
		Acc = bit32.bor(Acc + H2, 0)
	end
end

@native
local function TestBits(Bits: buffer, BitCount: number, InvBitCount: number, HashCount: number, H1: number, H2: number): boolean
	local Acc = H1
	for _ = 1, HashCount do
		local Index = Acc - math.floor(Acc * InvBitCount) * BitCount
		local ByteOff = bit32.lshift(bit32.rshift(Index, 5), 2)
		if not bit32.btest(buffer.readu32(Bits, ByteOff), bit32.lshift(1, bit32.band(Index, 31))) then
			return false
		end
		Acc = bit32.bor(Acc + H2, 0)
	end
	return true
end

local BloomFilter = {} :: BloomFilterImpl
BloomFilter.__index = BloomFilter

function BloomFilter.New(ExpectedItems: number, FalsePositiveRate: number?): BloomFilter
	if type(ExpectedItems) ~= "number" or ExpectedItems ~= ExpectedItems or ExpectedItems < 1 or ExpectedItems == math.huge then
		error(`BloomFilter.New expected a positive item count, got {ExpectedItems}`, 2)
	end
	local Rate = if FalsePositiveRate ~= nil then FalsePositiveRate else 0.01
	if type(Rate) ~= "number" or Rate ~= Rate or Rate <= 0 or Rate >= 1 then
		error(`BloomFilter.New expected FalsePositiveRate in (0, 1), got {Rate}`, 2)
	end

	local BitCount = math.max(64, math.ceil(-(ExpectedItems * math.log(Rate)) / LN2_SQ))
	local HashCount = math.clamp(math.round((BitCount / ExpectedItems) * LN2), 1, 16)
	local WordCount = bit32.rshift(BitCount + 31, 5)

	local Data: BloomFilterData = {
		Bits = buffer.create(bit32.lshift(WordCount, 2)),
		BitCount = BitCount,
		HashCount = HashCount,
		InvBitCount = 1 / BitCount,
	}
	return setmetatable(Data, BloomFilter) :: BloomFilter
end

@native
local function Add(self: BloomFilterData, Key: string | buffer): ()
	local H1: number, H2: number
	if type(Key) == "string" then
		local Len = string.len(Key)
		if Len <= STRING_SCRATCH_SIZE then
			local Scratch = StringScratch
			buffer.writestring(Scratch, 0, Key)
			H1, H2 = HashPair(Scratch, Len)
		else
			H1, H2 = HashPair(buffer.fromstring(Key), Len)
		end
	else
		H1, H2 = HashPair(Key, buffer.len(Key))
	end
	SetBits(self.Bits, self.BitCount, self.InvBitCount, self.HashCount, H1, H2)
end

@native
local function MightContain(self: BloomFilterData, Key: string | buffer): boolean
	local H1: number, H2: number
	if type(Key) == "string" then
		local Len = string.len(Key)
		if Len <= STRING_SCRATCH_SIZE then
			local Scratch = StringScratch
			buffer.writestring(Scratch, 0, Key)
			H1, H2 = HashPair(Scratch, Len)
		else
			H1, H2 = HashPair(buffer.fromstring(Key), Len)
		end
	else
		H1, H2 = HashPair(Key, buffer.len(Key))
	end
	return TestBits(self.Bits, self.BitCount, self.InvBitCount, self.HashCount, H1, H2)
end

function BloomFilter.Clear(self: BloomFilter): ()
	buffer.fill(self.Bits, 0, 0)
end

@native
local function GetBitCount(self: BloomFilterData): number
	return self.BitCount
end

@native
local function GetHashCount(self: BloomFilterData): number
	return self.HashCount
end

BloomFilter.Add = Add :: any
BloomFilter.MightContain = MightContain :: any
BloomFilter.GetBitCount = GetBitCount :: any
BloomFilter.GetHashCount = GetHashCount :: any

table.freeze(BloomFilter)
return BloomFilter
