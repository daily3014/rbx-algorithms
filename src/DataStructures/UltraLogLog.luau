--!strict
--!optimize 2

--[=[
	UltraLogLog: approximate distinct counter based on Otmar Ertl's VLDB 2024
	UltraLogLog sketch with the closed-form Optimal FGRA estimator.

	Each dense register is one byte packing a 6-bit shifted rank (k = nlz + p - 1)
	in the top 6 bits and 2 history bits in the low 2 bits recording whether
	ranks k - 1 and k - 2 were observed. Small cardinalities stay in a compact
	25-bit sparse open-addressing hash buffer and promote losslessly to the
	fixed 2^p-byte dense buffer once full.

	Return type: { New, Deserialize, ClearCaches }
	Example usage:
		local Counter = UltraLogLog.New(14)
		Counter:Add("Player_42")
		local Unique = Counter:Estimate()
--]=]

local Lazy = require("../Lazy")

local MIN_PRECISION = 4
local MAX_PRECISION = 18
local DEFAULT_PRECISION = 14
local SPARSE_PRECISION = 25
local SPARSE_REGISTERS = bit32.lshift(1, SPARSE_PRECISION)
local SPARSE_MAX_NLZ = 64 - SPARSE_PRECISION
local INITIAL_SPARSE_BYTES = 256
local MAX_CACHED_SCRATCH = 65536

local SEED_A = 0xDEADBEEF
local SEED_B = 0x9E3779B9
local SEED_C = 0x85EBCA6B
local SEED_NUM_A = 0x517CC1B7
local SEED_NUM_B = 0x27D4EB2D
local CANONICAL_NAN_HI = 0x7FF80000

local ETA_0 = 4.663135422063788
local ETA_1 = 2.1378502137958524
local ETA_2 = 2.781144650979996
local ETA_3 = 0.9824082545153715
local TAU = 0.8194911375910897

local POW_2_TAU = 2 ^ TAU
local POW_2_MINUS_TAU = 2 ^ -TAU
local POW_4_MINUS_TAU = 4 ^ -TAU
local MINUS_INV_TAU = -1 / TAU
local ETA_X = ETA_0 - ETA_1 - ETA_2 + ETA_3
local ETA23X = (ETA_2 - ETA_3) / ETA_X
local ETA13X = (ETA_1 - ETA_3) / ETA_X
local ETA3012XX = (ETA_3 * ETA_0 - ETA_1 * ETA_2) / (ETA_X * ETA_X)
local POW_4_MINUS_TAU_ETA_23 = POW_4_MINUS_TAU * (ETA_2 - ETA_3)
local POW_4_MINUS_TAU_ETA_01 = POW_4_MINUS_TAU * (ETA_0 - ETA_1)
local POW_4_MINUS_TAU_ETA_3 = POW_4_MINUS_TAU * ETA_3
local POW_4_MINUS_TAU_ETA_1 = POW_4_MINUS_TAU * ETA_1
local POW_2_MINUS_TAU_ETA_X = POW_2_MINUS_TAU * ETA_X
local PHI_1 = ETA_0 / (POW_2_TAU * (2 * POW_2_TAU - 1))
local P_INITIAL = ETA_X * (POW_4_MINUS_TAU / (2 - POW_2_MINUS_TAU))
local POW_2_MINUS_TAU_ETA_02 = POW_2_MINUS_TAU * (ETA_0 - ETA_2)
local POW_2_MINUS_TAU_ETA_13 = POW_2_MINUS_TAU * (ETA_1 - ETA_3)
local POW_2_MINUS_TAU_ETA_2 = POW_2_MINUS_TAU * ETA_2
local POW_2_MINUS_TAU_ETA_3 = POW_2_MINUS_TAU * ETA_3

local ESTIMATION_FACTORS: { number } = {
	0,
	0,
	0,
	455.6358404615186,
	2159.476860400962,
	10149.51036338182,
	47499.52712820488,
	221818.76564766388,
	1034754.6840013304,
	4824374.384717942,
	2.2486750611989766e7,
	1.0479810199493326e8,
	4.8837185623048025e8,
	2.275794725435168e9,
	1.0604938814719946e10,
	4.9417362104242645e10,
	2.30276227770117e11,
	1.0730444972228585e12,
}

local FastBuf = buffer.create(16)
local CachedHist: buffer? = nil
local CachedScratch: buffer? = nil
local CachedContrib: buffer? = nil

type UltraLogLogData = {
	P: number,
	M: number,
	Dense: buffer | false, -- false instead of nil keeps hash slot alive in native code
	Sparse: buffer | false,
	SparseCount: number,
	CachedEstimate: number, -- -1 when dirty instead of nil keeps hash slot alive
	FgraSum: number, -- -1 when dirty; tracks incremental FGRA sufficient statistics
	C0: number,
	C4: number,
	C8: number,
	C10: number,
}

type UltraLogLogImpl = {
	__index: UltraLogLogImpl,
	Add: (self: UltraLogLog, Item: buffer | number | string) -> (),
	AddHash: (self: UltraLogLog, Hi: number, Lo: number) -> (),
	Estimate: (self: UltraLogLog) -> number,
	Merge: (self: UltraLogLog, Other: UltraLogLog) -> (),
	Downsize: (self: UltraLogLog, NewPrecision: number) -> UltraLogLog,
	Clone: (self: UltraLogLog) -> UltraLogLog,
	Clear: (self: UltraLogLog) -> (),
	Serialize: (self: UltraLogLog) -> buffer,
	Precision: (self: UltraLogLog) -> number,
	IsEmpty: (self: UltraLogLog) -> boolean,
}

export type UltraLogLog = setmetatable<UltraLogLogData, UltraLogLogImpl>

local UltraLogLog = {} :: UltraLogLogImpl
UltraLogLog.__index = UltraLogLog

local function GetContribBuffer(): buffer
	local Buf = CachedContrib
	if Buf then
		return Buf
	end
	local Built = buffer.create(240 * 8)
	local Scale = 2 ^ (-TAU * 3)
	for K = 0, 59 do
		local Base = K * 32
		buffer.writef64(Built, Base, ETA_0 * Scale)
		buffer.writef64(Built, Base + 8, ETA_1 * Scale)
		buffer.writef64(Built, Base + 16, ETA_2 * Scale)
		buffer.writef64(Built, Base + 24, ETA_3 * Scale)
		Scale *= POW_2_MINUS_TAU
	end
	CachedContrib = Built
	return Built
end

local function GetHistBuffer(): buffer
	local Buf = CachedHist
	if Buf then
		return Buf
	end
	local Built = buffer.create(1024)
	CachedHist = Built
	return Built
end

local function AcquireScratch(Needed: number): buffer
	local Scratch = CachedScratch
	if Scratch and buffer.len(Scratch) >= Needed then
		return Scratch
	end
	local Size = 256
	while Size < Needed do
		Size *= 2
	end
	local Built = buffer.create(Size)
	if Size <= MAX_CACHED_SCRATCH then
		CachedScratch = Built
	end
	return Built
end

@native
local function HashLongBuffer(Buf: buffer, Len: number): (number, number, number)
	local A = SEED_A + Len
	local B = SEED_B + Len
	local C = SEED_C + Len

	if Len <= 12 then
		A = bit32.bor(A + buffer.readu32(Buf, 0), 0)
		B = bit32.bor(B + buffer.readu32(Buf, 4), 0)
		C = bit32.bor(C + buffer.readu32(Buf, Len - 4), 0)
	else
		local Limit = Len - 12
		local Offset = 0
		while Offset < Limit do
			A = bit32.bor(A + buffer.readu32(Buf, Offset), 0)
			B = bit32.bor(B + buffer.readu32(Buf, Offset + 4), 0)
			C = bit32.bor(C + buffer.readu32(Buf, Offset + 8), 0)

			A = bit32.bxor(A - C, bit32.lrotate(C, 4))
			C = bit32.bor(C + B, 0)
			B = bit32.bxor(B - A, bit32.lrotate(A, 6))
			A = bit32.bor(A + C, 0)
			C = bit32.bxor(C - B, bit32.lrotate(B, 8))
			B = bit32.bor(B + A, 0)
			A = bit32.bxor(A - C, bit32.lrotate(C, 16))
			C = bit32.bor(C + B, 0)
			B = bit32.bxor(B - A, bit32.lrotate(A, 19))
			A = bit32.bor(A + C, 0)
			C = bit32.bxor(C - B, bit32.lrotate(B, 4))
			B = bit32.bor(B + A, 0)

			Offset += 12
		end

		A = bit32.bor(A + buffer.readu32(Buf, Limit), 0)
		B = bit32.bor(B + buffer.readu32(Buf, Limit + 4), 0)
		C = bit32.bor(C + buffer.readu32(Buf, Limit + 8), 0)
	end

	C = bit32.bxor(C, B) - bit32.lrotate(B, 14)
	A = bit32.bxor(A, C) - bit32.lrotate(C, 11)
	B = bit32.bxor(B, A) - bit32.lrotate(A, 25)
	C = bit32.bxor(C, B) - bit32.lrotate(B, 16)
	A = bit32.bxor(A, C) - bit32.lrotate(C, 4)
	B = bit32.bxor(B, A) - bit32.lrotate(A, 14)
	local Hi = bit32.bxor(C, B) - bit32.lrotate(B, 24)
	return Hi, A, B
end

local function UpdateDenseRegister(Dense: buffer, Index: number, NewK: number): boolean
	local Old = buffer.readu8(Dense, Index)
	if Old == 0 then
		buffer.writeu8(Dense, Index, bit32.lshift(NewK, 2))
		return true
	end
	local OldK = bit32.rshift(Old, 2)
	if NewK > OldK then
		local Delta = NewK - OldK
		local NewVal = bit32.bor(bit32.lshift(NewK, 2), bit32.rshift(bit32.bor(4, bit32.band(Old, 3)), Delta))
		buffer.writeu8(Dense, Index, NewVal)
		return true
	elseif NewK < OldK then
		local Diff = OldK - NewK
		if Diff <= 2 then
			local NewVal = bit32.bor(Old, bit32.rshift(4, Diff))
			if NewVal ~= Old then
				buffer.writeu8(Dense, Index, NewVal)
				return true
			end
		end
	end
	return false
end

local function MergeRegisterByte(A: number, B: number): number
	if A == 0 then
		return B
	end
	if B == 0 then
		return A
	end
	if A < B then
		A, B = B, A
	end
	local Diff = bit32.rshift(A, 2) - bit32.rshift(B, 2)
	if Diff <= 2 then
		return bit32.bor(A, bit32.band(bit32.rshift(bit32.bor(4, bit32.band(B, 3)), Diff), 3))
	end
	return A
end

local function MergeWordSlow(W1: number, W2: number): number
	local B0 = MergeRegisterByte(bit32.band(W1, 0xFF), bit32.band(W2, 0xFF))
	local B1 = MergeRegisterByte(bit32.band(bit32.rshift(W1, 8), 0xFF), bit32.band(bit32.rshift(W2, 8), 0xFF))
	local B2 = MergeRegisterByte(bit32.band(bit32.rshift(W1, 16), 0xFF), bit32.band(bit32.rshift(W2, 16), 0xFF))
	local B3 = MergeRegisterByte(bit32.rshift(W1, 24), bit32.rshift(W2, 24))
	return bit32.bor(B0, bit32.lshift(B1, 8), bit32.lshift(B2, 16), bit32.lshift(B3, 24))
end

local function FoldSparseIntoDense(Dense: buffer, P: number, Sparse: buffer, StartOff: number, EndOff: number): ()
	local Diff = SPARSE_PRECISION - P
	local DiffMask = bit32.lshift(1, Diff) - 1
	local SubShift = 32 - Diff
	local PMinus1 = P - 1

	for Offset = StartOff, EndOff - 4, 4 do
		local Entry = buffer.readu32(Sparse, Offset)
		if Entry ~= 0 then
			local SparseIdx = bit32.rshift(Entry, 6)
			local DenseIdx = bit32.rshift(SparseIdx, Diff)
			local SubBits = bit32.band(SparseIdx, DiffMask)
			local Nlz: number
			if SubBits ~= 0 then
				Nlz = bit32.countlz(bit32.lshift(SubBits, SubShift))
			else
				Nlz = Diff + bit32.band(Entry, 63) - 1
			end
			UpdateDenseRegister(Dense, DenseIdx, Nlz + PMinus1)
		end
	end
end

local function PromoteToDense(self: UltraLogLogData): ()
	local Sparse = self.Sparse :: buffer
	local Dense = buffer.create(self.M)
	FoldSparseIntoDense(Dense, self.P, Sparse, 0, buffer.len(Sparse))
	self.Dense = Dense
	self.Sparse = false
	self.SparseCount = 0
	self.CachedEstimate = -1
	self.FgraSum = -1
end

@native
local function GrowSparse(self: UltraLogLogData, CapBytes: number): ()
	local OldBuf = self.Sparse :: buffer
	local NewCap = CapBytes * 4
	if NewCap > self.M then
		NewCap = self.M
	end
	local NewBuf = buffer.create(NewCap)
	local ByteMask = NewCap - 4

	for Offset = 0, CapBytes - 4, 4 do
		local Entry = buffer.readu32(OldBuf, Offset)
		if Entry ~= 0 then
			local SparseIdx = bit32.rshift(Entry, 6)
			local Slot = bit32.band(bit32.lshift(bit32.bxor(SparseIdx, bit32.rshift(SparseIdx, 13)), 2), ByteMask)
			while buffer.readu32(NewBuf, Slot) ~= 0 do
				Slot = bit32.band(Slot + 4, ByteMask)
			end
			buffer.writeu32(NewBuf, Slot, Entry)
		end
	end

	self.Sparse = NewBuf
end

local function GrowOrPromoteSparse(self: UltraLogLogData, CapBytes: number): ()
	if CapBytes >= self.M then
		PromoteToDense(self)
		return
	end
	GrowSparse(self, CapBytes)
end

@native
local function InsertSparseEntry(self: UltraLogLogData, Sparse: buffer, SparseIdx: number, Entry: number): ()
	local CapBytes = buffer.len(Sparse)
	local ByteMask = CapBytes - 4
	local Slot = bit32.band(bit32.lshift(bit32.bxor(SparseIdx, bit32.rshift(SparseIdx, 13)), 2), ByteMask)

	while true do
		local Cur = buffer.readu32(Sparse, Slot)
		if Cur == 0 then
			buffer.writeu32(Sparse, Slot, Entry)
			local Count = self.SparseCount + 1
			self.SparseCount = Count
			self.CachedEstimate = -1
			if Count * 16 > CapBytes * 3 then
				GrowOrPromoteSparse(self, CapBytes)
			end
			return
		elseif bit32.rshift(Cur, 6) == SparseIdx then
			if Entry > Cur then
				buffer.writeu32(Sparse, Slot, Entry)
			end
			return
		end
		Slot = bit32.band(Slot + 4, ByteMask)
	end
end

local function UpdateIncrementalFgra(self: UltraLogLogData, Old: number, NewVal: number): ()
	if Old >= 252 or NewVal >= 252 then
		self.FgraSum = -1
		return
	end
	local Off = bit32.lshift(self.P, 2) + 4
	local Contrib = GetContribBuffer()
	if Old == 0 then
		self.C0 -= 1
	elseif Old == Off - 8 then
		self.C4 -= 1
	elseif Old == Off - 4 then
		self.C8 -= 1
	elseif Old == Off - 2 then
		self.C10 -= 1
	elseif Old >= Off then
		self.FgraSum -= buffer.readf64(Contrib, bit32.lshift(Old - Off, 3))
	end

	if NewVal == Off - 8 then
		self.C4 += 1
	elseif NewVal == Off - 4 then
		self.C8 += 1
	elseif NewVal == Off - 2 then
		self.C10 += 1
	elseif NewVal >= Off then
		self.FgraSum += buffer.readf64(Contrib, bit32.lshift(NewVal - Off, 3))
	end
end

local function New(Precision: number?): UltraLogLog
	local P = DEFAULT_PRECISION
	if Precision ~= nil then
		if type(Precision) ~= "number" or Precision ~= Precision or Precision < MIN_PRECISION or Precision > MAX_PRECISION then
			error(`UltraLogLog.New expected Precision in [{MIN_PRECISION}, {MAX_PRECISION}], got {Precision}`, 2)
		end
		P = math.floor(Precision)
	end
	local M = bit32.lshift(1, P)
	local InitBytes = if M < INITIAL_SPARSE_BYTES then M else INITIAL_SPARSE_BYTES
	local Data: UltraLogLogData = {
		P = P,
		M = M,
		Dense = false,
		Sparse = buffer.create(InitBytes),
		SparseCount = 0,
		CachedEstimate = 0,
		FgraSum = -1,
		C0 = 0,
		C4 = 0,
		C8 = 0,
		C10 = 0,
	}
	return setmetatable(Data, UltraLogLog) :: UltraLogLog
end

@native
local function AddHash(self: UltraLogLogData, Hi: number, Lo: number): ()
	local Dense = self.Dense
	local P = self.P
	if Dense then
		local Index = bit32.rshift(Hi, 32 - P)
		local Rest = bit32.lshift(Hi, P)
		local Nlz: number
		if Rest ~= 0 then
			Nlz = bit32.countlz(Rest)
		else
			Nlz = 32 - P + bit32.countlz(Lo)
		end
		local Old = buffer.readu8(Dense, Index)
		if UpdateDenseRegister(Dense, Index, Nlz + P - 1) then
			self.CachedEstimate = -1
			if self.FgraSum >= 0 then
				UpdateIncrementalFgra(self, Old, buffer.readu8(Dense, Index))
			end
		end
		return
	end

	local SparseIdx = bit32.rshift(Hi, 32 - SPARSE_PRECISION)
	local Nlz25: number
	if bit32.btest(SparseIdx, bit32.lshift(1, SPARSE_PRECISION - P) - 1) then
		Nlz25 = 0
	else
		local Rest = bit32.lshift(Hi, SPARSE_PRECISION)
		if Rest ~= 0 then
			Nlz25 = bit32.countlz(Rest)
		else
			Nlz25 = 32 - SPARSE_PRECISION + bit32.countlz(Lo)
		end
	end
	InsertSparseEntry(self, self.Sparse :: buffer, SparseIdx, bit32.bor(bit32.lshift(SparseIdx, 6), Nlz25 + 1))
end

local function HashFloat(Item: number): (number, number, number)
	local A: number
	local B: number
	if Item == Item then
		buffer.writef64(FastBuf, 0, Item + 0)
		A = bit32.bxor(buffer.readu32(FastBuf, 0), SEED_NUM_A)
		B = bit32.bxor(buffer.readu32(FastBuf, 4), SEED_NUM_B)
	else
		A = SEED_NUM_A
		B = bit32.bxor(CANONICAL_NAN_HI, SEED_NUM_B)
	end
	A = bit32.bxor(A + B, bit32.lrotate(B, 13))
	B = bit32.bxor(B + A, bit32.lrotate(A, 17))
	A = bit32.bxor(A + B, bit32.lrotate(B, 5))
	B = bit32.bxor(B + A, bit32.lrotate(A, 23))
	local Hi = bit32.bxor(A + B, bit32.lrotate(B, 11))
	return Hi, A, B
end

local function HashTinyString(Item: string, Len: number): (number, number, number)
	local A = SEED_A + Len
	local B = SEED_B + Len
	if Len > 0 then
		local B0, B1, B2 = string.byte(Item, 1, 3)
		local Mid = if Len == 1 then B0 else B1
		local Last = if Len == 1 then B0 elseif Len == 2 then B1 else B2
		A = bit32.bxor(A, B0 + bit32.lshift(Mid, 8) + bit32.lshift(Last, 16))
	end
	A = bit32.bxor(A + B, bit32.lrotate(B, 13))
	B = bit32.bxor(B + A, bit32.lrotate(A, 17))
	A = bit32.bxor(A + B, bit32.lrotate(B, 5))
	B = bit32.bxor(B + A, bit32.lrotate(A, 23))
	local Hi = bit32.bxor(A + B, bit32.lrotate(B, 11))
	return Hi, A, B
end

@native
local function HashLongString(Item: string, Len: number): (number, number, number)
	if Len <= 12 then
		buffer.writestring(FastBuf, 0, Item)
		return HashLongBuffer(FastBuf, Len)
	end
	local Scratch = AcquireScratch(Len)
	buffer.writestring(Scratch, 0, Item)
	return HashLongBuffer(Scratch, Len)
end

@native
local function HashBuffer(Item: buffer): (number, number, number)
	local Len = buffer.len(Item)
	if Len <= 8 then
		local A = SEED_A + Len
		local B = SEED_B + Len
		if Len >= 4 then
			A = bit32.bxor(A, buffer.readu32(Item, 0))
			B = bit32.bxor(B, buffer.readu32(Item, Len - 4))
		elseif Len > 0 then
			A = bit32.bxor(
				A,
				buffer.readu8(Item, 0)
					+ bit32.lshift(buffer.readu8(Item, bit32.rshift(Len, 1)), 8)
					+ bit32.lshift(buffer.readu8(Item, Len - 1), 16)
			)
		end
		A = bit32.bxor(A + B, bit32.lrotate(B, 13))
		B = bit32.bxor(B + A, bit32.lrotate(A, 17))
		A = bit32.bxor(A + B, bit32.lrotate(B, 5))
		B = bit32.bxor(B + A, bit32.lrotate(A, 23))
		local Hi = bit32.bxor(A + B, bit32.lrotate(B, 11))
		return Hi, A, B
	end
	return HashLongBuffer(Item, Len)
end

@native
local function AddSparse(self: UltraLogLogData, Hi: number, A: number, B: number): ()
	local P = self.P
	local SparseIdx = bit32.rshift(Hi, 32 - SPARSE_PRECISION)
	local Nlz25: number
	if bit32.btest(SparseIdx, bit32.lshift(1, SPARSE_PRECISION - P) - 1) then
		Nlz25 = 0
	else
		local Rest = bit32.lshift(Hi, SPARSE_PRECISION)
		if Rest ~= 0 then
			Nlz25 = bit32.countlz(Rest)
		else
			local NextA = bit32.bxor(A + Hi, bit32.lrotate(Hi, 11))
			local Lo = bit32.bxor(B + NextA, bit32.lrotate(NextA, 19))
			Nlz25 = 32 - SPARSE_PRECISION + bit32.countlz(Lo)
		end
	end
	InsertSparseEntry(self, self.Sparse :: buffer, SparseIdx, bit32.bor(bit32.lshift(SparseIdx, 6), Nlz25 + 1))
end

@native
local function Add(self: UltraLogLogData, Item: buffer | number | string): ()
	local Hi: number
	local A: number
	local B: number

	if type(Item) == "number" then
		local Int = bit32.bor(Item, 0)
		if Int == Item then
			local H0 = bit32.bxor(Int, SEED_NUM_A)
			local H1 = SEED_NUM_B
			H0 = bit32.bxor(H0 + H1, bit32.lrotate(H1, 13))
			H1 = bit32.bxor(H1 + H0, bit32.lrotate(H0, 17))
			H0 = bit32.bxor(H0 + H1, bit32.lrotate(H1, 5))
			H1 = bit32.bxor(H1 + H0, bit32.lrotate(H0, 23))
			Hi = bit32.bxor(H0 + H1, bit32.lrotate(H1, 11))
			A = H0
			B = H1
		else
			Hi, A, B = HashFloat(Item)
		end
	elseif type(Item) == "string" then
		local Len = #Item
		if Len <= 8 then
			if Len >= 4 then
				local FB = FastBuf
				buffer.writestring(FB, 0, Item)
				local H0 = bit32.bxor(SEED_A + Len, buffer.readu32(FB, 0))
				local H1 = bit32.bxor(SEED_B + Len, buffer.readu32(FB, Len - 4))
				H0 = bit32.bxor(H0 + H1, bit32.lrotate(H1, 13))
				H1 = bit32.bxor(H1 + H0, bit32.lrotate(H0, 17))
				H0 = bit32.bxor(H0 + H1, bit32.lrotate(H1, 5))
				H1 = bit32.bxor(H1 + H0, bit32.lrotate(H0, 23))
				Hi = bit32.bxor(H0 + H1, bit32.lrotate(H1, 11))
				A = H0
				B = H1
			else
				Hi, A, B = HashTinyString(Item, Len)
			end
		else
			Hi, A, B = HashLongString(Item, Len)
		end
	else
		Hi, A, B = HashBuffer(Item)
	end

	local Dense = self.Dense
	if Dense then
		local P = self.P
		local Index = bit32.rshift(Hi, 32 - P)
		local Rest = bit32.lshift(Hi, P)
		local Nlz: number
		if Rest ~= 0 then
			Nlz = bit32.countlz(Rest)
		else
			A = bit32.bxor(A + Hi, bit32.lrotate(Hi, 11))
			local Lo = bit32.bxor(B + A, bit32.lrotate(A, 19))
			Nlz = 32 - P + bit32.countlz(Lo)
		end
		local Old = buffer.readu8(Dense, Index)
		local NewK = Nlz + P - 1
		local Diff = bit32.rshift(Old, 2) - NewK
		if Diff < 0 then
			local NewVal = if Old == 0
				then bit32.lshift(NewK, 2)
				else bit32.bor(bit32.lshift(NewK, 2), bit32.rshift(bit32.bor(4, bit32.band(Old, 3)), -Diff))
			buffer.writeu8(Dense, Index, NewVal)
			self.CachedEstimate = -1
			if self.FgraSum >= 0 then
				UpdateIncrementalFgra(self, Old, NewVal)
			end
		else
			local NewVal = bit32.bor(Old, bit32.band(bit32.rshift(4, Diff), 3))
			if NewVal ~= Old then
				buffer.writeu8(Dense, Index, NewVal)
				self.CachedEstimate = -1
				if self.FgraSum >= 0 then
					UpdateIncrementalFgra(self, Old, NewVal)
				end
			end
		end
		return
	end

	AddSparse(self, Hi, A, B)
end

local function PsiPrime(Z: number, ZSquare: number): number
	return (Z + ETA23X) * (ZSquare + ETA13X) + ETA3012XX
end

local function Sigma(Z: number): number
	if Z <= 0 then
		return ETA_3
	end
	if Z >= 1 then
		return math.huge
	end
	local PowZ = Z
	local NextPowZ = PowZ * PowZ
	local Sum = 0
	local PowTau = ETA_X
	while true do
		local OldS = Sum
		local NextNextPowZ = NextPowZ * NextPowZ
		Sum += PowTau * (PowZ - NextPowZ) * PsiPrime(NextPowZ, NextNextPowZ)
		if not (Sum > OldS) then
			return Sum / Z
		end
		PowZ = NextPowZ
		NextPowZ = NextNextPowZ
		PowTau *= POW_2_TAU
	end
end

local function Phi(Z: number, ZSquare: number): number
	if Z <= 0 then
		return 0
	end
	if Z >= 1 then
		return PHI_1
	end
	local PrevPowZ = ZSquare
	local PowZ = Z
	local NextPowZ = math.sqrt(PowZ)
	local P = P_INITIAL / (1 + NextPowZ)
	local Ps = PsiPrime(PowZ, PrevPowZ)
	local Sum = NextPowZ * (Ps + Ps) * P
	while true do
		PrevPowZ = PowZ
		PowZ = NextPowZ
		local OldS = Sum
		NextPowZ = math.sqrt(PowZ)
		local NextPs = PsiPrime(PowZ, PrevPowZ)
		P *= POW_2_MINUS_TAU / (1 + NextPowZ)
		Sum += NextPowZ * ((NextPs + NextPs) - (PowZ + NextPowZ) * Ps) * P
		if not (Sum > OldS) then
			return Sum
		end
		Ps = NextPs
	end
end

local function FinalizeEstimate(
	M: number,
	P: number,
	BaseSum: number,
	C0: number,
	C4: number,
	C8: number,
	C10: number,
	C4W0: number,
	C4W1: number,
	C4W2: number,
	C4W3: number
): number
	local Sum = if BaseSum > 0 then BaseSum else 0
	if C0 > 0 or C4 > 0 or C8 > 0 or C10 > 0 then
		local Alpha = M + 3 * (C0 + C4 + C8 + C10)
		local Beta = M - C0 - C4
		local Gamma = 4 * C0 + 2 * C4 + 3 * C8 + C10
		local QuadRootZ = (math.sqrt(Beta * Beta + 4 * Alpha * Gamma) - Beta) / (2 * Alpha)
		local RootZ = QuadRootZ * QuadRootZ
		local Z = RootZ * RootZ
		if C0 > 0 then
			Sum += C0 * Sigma(Z)
		end
		if C4 > 0 then
			Sum += C4 * POW_2_MINUS_TAU_ETA_X * PsiPrime(Z, Z * Z)
		end
		if C8 > 0 then
			Sum += C8 * (Z * POW_4_MINUS_TAU_ETA_01 + POW_4_MINUS_TAU_ETA_1)
		end
		if C10 > 0 then
			Sum += C10 * (Z * POW_4_MINUS_TAU_ETA_23 + POW_4_MINUS_TAU_ETA_3)
		end
	end

	if C4W0 > 0 or C4W1 > 0 or C4W2 > 0 or C4W3 > 0 then
		local Alpha = M + 3 * (C4W0 + C4W1 + C4W2 + C4W3)
		local Beta = C4W0 + C4W1 + 2 * (C4W2 + C4W3)
		local Gamma = M + 2 * C4W0 + C4W2 - C4W3
		local Z = math.sqrt((math.sqrt(Beta * Beta + 4 * Alpha * Gamma) - Beta) / (2 * Alpha))
		local RootZ = math.sqrt(Z)
		local LargeSum = Phi(RootZ, Z) * (C4W0 + C4W1 + C4W2 + C4W3)
		LargeSum += Z * (1 + RootZ) * (C4W0 * ETA_0 + C4W1 * ETA_1 + C4W2 * ETA_2 + C4W3 * ETA_3)
		LargeSum += RootZ
			* (
				(C4W0 + C4W1) * (Z * POW_2_MINUS_TAU_ETA_02 + POW_2_MINUS_TAU_ETA_2)
				+ (C4W2 + C4W3) * (Z * POW_2_MINUS_TAU_ETA_13 + POW_2_MINUS_TAU_ETA_3)
			)
		Sum += LargeSum * (POW_2_MINUS_TAU ^ (65 - P)) / ((1 + RootZ) * (1 + Z))
	end

	if Sum <= 0 then
		return 0
	end
	return math.round(ESTIMATION_FACTORS[P] * (Sum ^ MINUS_INV_TAU))
end

@native
local function ScanDenseStats(Dense: buffer, M: number, P: number, Contrib: buffer, Hist: buffer): (number, number, number, number, number, number, number, number, number)
	buffer.fill(Hist, 0, 0)

	for Offset = 0, M - 16, 16 do
		do
			local W = buffer.readu32(Dense, Offset)
			local I0 = bit32.band(bit32.lshift(W, 2), 0x3FC)
			buffer.writeu32(Hist, I0, bit32.bor(buffer.readu32(Hist, I0) + 1, 0))
			local I1 = bit32.band(bit32.rshift(W, 6), 0x3FC)
			buffer.writeu32(Hist, I1, bit32.bor(buffer.readu32(Hist, I1) + 1, 0))
			local I2 = bit32.band(bit32.rshift(W, 14), 0x3FC)
			buffer.writeu32(Hist, I2, bit32.bor(buffer.readu32(Hist, I2) + 1, 0))
			local I3 = bit32.band(bit32.rshift(W, 22), 0x3FC)
			buffer.writeu32(Hist, I3, bit32.bor(buffer.readu32(Hist, I3) + 1, 0))
		end
		do
			local W = buffer.readu32(Dense, Offset + 4)
			local I0 = bit32.band(bit32.lshift(W, 2), 0x3FC)
			buffer.writeu32(Hist, I0, bit32.bor(buffer.readu32(Hist, I0) + 1, 0))
			local I1 = bit32.band(bit32.rshift(W, 6), 0x3FC)
			buffer.writeu32(Hist, I1, bit32.bor(buffer.readu32(Hist, I1) + 1, 0))
			local I2 = bit32.band(bit32.rshift(W, 14), 0x3FC)
			buffer.writeu32(Hist, I2, bit32.bor(buffer.readu32(Hist, I2) + 1, 0))
			local I3 = bit32.band(bit32.rshift(W, 22), 0x3FC)
			buffer.writeu32(Hist, I3, bit32.bor(buffer.readu32(Hist, I3) + 1, 0))
		end
		do
			local W = buffer.readu32(Dense, Offset + 8)
			local I0 = bit32.band(bit32.lshift(W, 2), 0x3FC)
			buffer.writeu32(Hist, I0, bit32.bor(buffer.readu32(Hist, I0) + 1, 0))
			local I1 = bit32.band(bit32.rshift(W, 6), 0x3FC)
			buffer.writeu32(Hist, I1, bit32.bor(buffer.readu32(Hist, I1) + 1, 0))
			local I2 = bit32.band(bit32.rshift(W, 14), 0x3FC)
			buffer.writeu32(Hist, I2, bit32.bor(buffer.readu32(Hist, I2) + 1, 0))
			local I3 = bit32.band(bit32.rshift(W, 22), 0x3FC)
			buffer.writeu32(Hist, I3, bit32.bor(buffer.readu32(Hist, I3) + 1, 0))
		end
		do
			local W = buffer.readu32(Dense, Offset + 12)
			local I0 = bit32.band(bit32.lshift(W, 2), 0x3FC)
			buffer.writeu32(Hist, I0, bit32.bor(buffer.readu32(Hist, I0) + 1, 0))
			local I1 = bit32.band(bit32.rshift(W, 6), 0x3FC)
			buffer.writeu32(Hist, I1, bit32.bor(buffer.readu32(Hist, I1) + 1, 0))
			local I2 = bit32.band(bit32.rshift(W, 14), 0x3FC)
			buffer.writeu32(Hist, I2, bit32.bor(buffer.readu32(Hist, I2) + 1, 0))
			local I3 = bit32.band(bit32.rshift(W, 22), 0x3FC)
			buffer.writeu32(Hist, I3, bit32.bor(buffer.readu32(Hist, I3) + 1, 0))
		end
	end

	local Off = bit32.lshift(P, 2) + 4
	local Sum = 0
	for R = Off, 251 do
		local Count = buffer.readu32(Hist, bit32.lshift(R, 2))
		if Count ~= 0 then
			Sum += Count * buffer.readf64(Contrib, bit32.lshift(R - Off, 3))
		end
	end

	return Sum,
		buffer.readu32(Hist, 0),
		buffer.readu32(Hist, bit32.lshift(Off - 8, 2)),
		buffer.readu32(Hist, bit32.lshift(Off - 4, 2)),
		buffer.readu32(Hist, bit32.lshift(Off - 2, 2)),
		buffer.readu32(Hist, 1008),
		buffer.readu32(Hist, 1012),
		buffer.readu32(Hist, 1016),
		buffer.readu32(Hist, 1020)
end

@native
local function Estimate(self: UltraLogLogData): number
	local Cached = self.CachedEstimate
	if Cached >= 0 then
		return Cached
	end

	local Dense = self.Dense
	if not Dense then
		local NonZeros = self.SparseCount
		local Result = math.round(SPARSE_REGISTERS * math.log(SPARSE_REGISTERS / (SPARSE_REGISTERS - NonZeros)))
		self.CachedEstimate = Result
		return Result
	end

	local FgraSum = self.FgraSum
	if FgraSum >= 0 then
		local Result = FinalizeEstimate(self.M, self.P, FgraSum, self.C0, self.C4, self.C8, self.C10, 0, 0, 0, 0)
		self.CachedEstimate = Result
		return Result
	end

	local Sum, C0, C4, C8, C10, C4W0, C4W1, C4W2, C4W3 =
		ScanDenseStats(Dense, self.M, self.P, GetContribBuffer(), GetHistBuffer())
	if C4W0 == 0 and C4W1 == 0 and C4W2 == 0 and C4W3 == 0 then
		self.FgraSum = Sum
		self.C0 = C0
		self.C4 = C4
		self.C8 = C8
		self.C10 = C10
	end
	local Result = FinalizeEstimate(self.M, self.P, Sum, C0, C4, C8, C10, C4W0, C4W1, C4W2, C4W3)
	self.CachedEstimate = Result
	return Result
end

@native
local function MergeDenseSameMixed(Dst: buffer, Src: buffer, M: number): ()
	for Offset = 0, M - 4, 4 do
		local W1 = buffer.readu32(Dst, Offset)
		local W2 = buffer.readu32(Src, Offset)
		local Ge = bit32.band(bit32.bor(W1, 0x80808080) - W2, 0x80808080)
		local Mask = Ge - bit32.rshift(Ge, 7)
		local Sel = bit32.band(bit32.bxor(W1, W2), Mask)
		local Hi = bit32.bxor(W2, Sel)
		local Lo = bit32.bxor(W1, Sel)
		local Diff4 = bit32.bor(bit32.band(Hi, 0x7C7C7C7C) - bit32.band(Lo, 0x7C7C7C7C), 0)
		local Le2 = bit32.rshift(bit32.band(bit32.bnot(Diff4 + 0x77777777), 0x80808080), 7)
		local Eq1 = bit32.band(bit32.rshift(Diff4, 2), Le2)
		local Eq2 = bit32.band(bit32.rshift(Diff4, 3), Le2)
		local Eq0 = bit32.bxor(Le2, bit32.bor(Eq1, Eq2))
		local Out = bit32.bor(
			Hi,
			bit32.band(Lo, bit32.bor(Eq0, bit32.lshift(Eq0, 1))),
			bit32.lshift(Eq1, 1),
			bit32.band(bit32.rshift(Lo, 1), Eq1),
			Eq2
		)
		if bit32.btest(bit32.bor(W1, W2), 0x80808080) then
			Out = MergeWordSlow(W1, W2)
		end
		buffer.writeu32(Dst, Offset, Out)
	end
end

@native
local function MergeDenseSameCore(Dst: buffer, Src: buffer, M: number): ()
	local AnyHi = 0
	for Offset = 0, M - 16, 16 do
		AnyHi = bit32.bor(
			AnyHi,
			bit32.bor(buffer.readu32(Dst, Offset), buffer.readu32(Src, Offset)),
			bit32.bor(buffer.readu32(Dst, Offset + 4), buffer.readu32(Src, Offset + 4)),
			bit32.bor(buffer.readu32(Dst, Offset + 8), buffer.readu32(Src, Offset + 8)),
			bit32.bor(buffer.readu32(Dst, Offset + 12), buffer.readu32(Src, Offset + 12))
		)
	end
	if bit32.btest(AnyHi, 0x80808080) then
		MergeDenseSameMixed(Dst, Src, M)
		return
	end
	for Offset = 0, M - 16, 16 do
		do
			local W1 = buffer.readu32(Dst, Offset)
			local W2 = buffer.readu32(Src, Offset)
			local Ge = bit32.band(bit32.bor(W1, 0x80808080) - W2, 0x80808080)
			local Mask = Ge - bit32.rshift(Ge, 7)
			local Sel = bit32.band(bit32.bxor(W1, W2), Mask)
			local Hi = bit32.bxor(W2, Sel)
			local Lo = bit32.bxor(W1, Sel)
			local Diff4 = bit32.bor(bit32.band(Hi, 0x7C7C7C7C) - bit32.band(Lo, 0x7C7C7C7C), 0)
			local Le2 = bit32.rshift(bit32.band(bit32.bnot(Diff4 + 0x77777777), 0x80808080), 7)
			local Eq1 = bit32.band(bit32.rshift(Diff4, 2), Le2)
			local Eq2 = bit32.band(bit32.rshift(Diff4, 3), Le2)
			local Eq0 = bit32.bxor(Le2, bit32.bor(Eq1, Eq2))
			buffer.writeu32(
				Dst,
				Offset,
				bit32.bor(
					Hi,
					bit32.band(Lo, bit32.bor(Eq0, bit32.lshift(Eq0, 1))),
					bit32.lshift(Eq1, 1),
					bit32.band(bit32.rshift(Lo, 1), Eq1),
					Eq2
				)
			)
		end
		do
			local W1 = buffer.readu32(Dst, Offset + 4)
			local W2 = buffer.readu32(Src, Offset + 4)
			local Ge = bit32.band(bit32.bor(W1, 0x80808080) - W2, 0x80808080)
			local Mask = Ge - bit32.rshift(Ge, 7)
			local Sel = bit32.band(bit32.bxor(W1, W2), Mask)
			local Hi = bit32.bxor(W2, Sel)
			local Lo = bit32.bxor(W1, Sel)
			local Diff4 = bit32.bor(bit32.band(Hi, 0x7C7C7C7C) - bit32.band(Lo, 0x7C7C7C7C), 0)
			local Le2 = bit32.rshift(bit32.band(bit32.bnot(Diff4 + 0x77777777), 0x80808080), 7)
			local Eq1 = bit32.band(bit32.rshift(Diff4, 2), Le2)
			local Eq2 = bit32.band(bit32.rshift(Diff4, 3), Le2)
			local Eq0 = bit32.bxor(Le2, bit32.bor(Eq1, Eq2))
			buffer.writeu32(
				Dst,
				Offset + 4,
				bit32.bor(
					Hi,
					bit32.band(Lo, bit32.bor(Eq0, bit32.lshift(Eq0, 1))),
					bit32.lshift(Eq1, 1),
					bit32.band(bit32.rshift(Lo, 1), Eq1),
					Eq2
				)
			)
		end
		do
			local W1 = buffer.readu32(Dst, Offset + 8)
			local W2 = buffer.readu32(Src, Offset + 8)
			local Ge = bit32.band(bit32.bor(W1, 0x80808080) - W2, 0x80808080)
			local Mask = Ge - bit32.rshift(Ge, 7)
			local Sel = bit32.band(bit32.bxor(W1, W2), Mask)
			local Hi = bit32.bxor(W2, Sel)
			local Lo = bit32.bxor(W1, Sel)
			local Diff4 = bit32.bor(bit32.band(Hi, 0x7C7C7C7C) - bit32.band(Lo, 0x7C7C7C7C), 0)
			local Le2 = bit32.rshift(bit32.band(bit32.bnot(Diff4 + 0x77777777), 0x80808080), 7)
			local Eq1 = bit32.band(bit32.rshift(Diff4, 2), Le2)
			local Eq2 = bit32.band(bit32.rshift(Diff4, 3), Le2)
			local Eq0 = bit32.bxor(Le2, bit32.bor(Eq1, Eq2))
			buffer.writeu32(
				Dst,
				Offset + 8,
				bit32.bor(
					Hi,
					bit32.band(Lo, bit32.bor(Eq0, bit32.lshift(Eq0, 1))),
					bit32.lshift(Eq1, 1),
					bit32.band(bit32.rshift(Lo, 1), Eq1),
					Eq2
				)
			)
		end
		do
			local W1 = buffer.readu32(Dst, Offset + 12)
			local W2 = buffer.readu32(Src, Offset + 12)
			local Ge = bit32.band(bit32.bor(W1, 0x80808080) - W2, 0x80808080)
			local Mask = Ge - bit32.rshift(Ge, 7)
			local Sel = bit32.band(bit32.bxor(W1, W2), Mask)
			local Hi = bit32.bxor(W2, Sel)
			local Lo = bit32.bxor(W1, Sel)
			local Diff4 = bit32.bor(bit32.band(Hi, 0x7C7C7C7C) - bit32.band(Lo, 0x7C7C7C7C), 0)
			local Le2 = bit32.rshift(bit32.band(bit32.bnot(Diff4 + 0x77777777), 0x80808080), 7)
			local Eq1 = bit32.band(bit32.rshift(Diff4, 2), Le2)
			local Eq2 = bit32.band(bit32.rshift(Diff4, 3), Le2)
			local Eq0 = bit32.bxor(Le2, bit32.bor(Eq1, Eq2))
			buffer.writeu32(
				Dst,
				Offset + 12,
				bit32.bor(
					Hi,
					bit32.band(Lo, bit32.bor(Eq0, bit32.lshift(Eq0, 1))),
					bit32.lshift(Eq1, 1),
					bit32.band(bit32.rshift(Lo, 1), Eq1),
					Eq2
				)
			)
		end
	end
end

local function MergeDenseDownCore(Dst: buffer, DstP: number, Src: buffer, SrcP: number): ()
	local DstM = bit32.lshift(1, DstP)
	local Ratio = bit32.lshift(1, SrcP - DstP)
	local BaseBit = 32 - (SrcP - DstP)
	local SrcIdx = 0

	for DstIdx = 0, DstM - 1 do
		local Reg = MergeRegisterByte(buffer.readu8(Dst, DstIdx), buffer.readu8(Src, SrcIdx))
		buffer.writeu8(Dst, DstIdx, Reg)
		SrcIdx += 1
		for Sub = 1, Ratio - 1 do
			if buffer.readu8(Src, SrcIdx) ~= 0 then
				local Nlz = bit32.countlz(bit32.bor(bit32.lshift(Sub, BaseBit), 1))
				UpdateDenseRegister(Dst, DstIdx, Nlz + DstP - 1)
			end
			SrcIdx += 1
		end
	end
end

local function Merge(self: UltraLogLogData, Other: UltraLogLogData): ()
	if Other.P < self.P then
		error(`UltraLogLog.Merge cannot merge lower precision ({Other.P}) into higher precision ({self.P})`, 2)
	end
	if self == Other then
		return
	end

	local OtherSparse = Other.Sparse
	if OtherSparse then
		if Other.SparseCount == 0 then
			return
		end
		local Dense = self.Dense
		if Dense then
			FoldSparseIntoDense(Dense, self.P, OtherSparse, 0, buffer.len(OtherSparse))
			self.CachedEstimate = -1
			self.FgraSum = -1
			return
		end

		if self.SparseCount == 0 and Other.P == self.P then
			local Copy = buffer.create(buffer.len(OtherSparse))
			buffer.copy(Copy, 0, OtherSparse)
			self.Sparse = Copy
			self.SparseCount = Other.SparseCount
			self.CachedEstimate = Other.CachedEstimate
			return
		end

		local OtherBytes = buffer.len(OtherSparse)
		local SelfDiffMask = bit32.lshift(1, SPARSE_PRECISION - self.P) - 1
		for Offset = 0, OtherBytes - 4, 4 do
			local Entry = buffer.readu32(OtherSparse, Offset)
			if Entry ~= 0 then
				local SparseIdx = bit32.rshift(Entry, 6)
				local NewEntry = if bit32.btest(SparseIdx, SelfDiffMask)
					then bit32.bor(bit32.lshift(SparseIdx, 6), 1)
					else Entry
				InsertSparseEntry(self, self.Sparse :: buffer, SparseIdx, NewEntry)
				if self.Dense then
					FoldSparseIntoDense(self.Dense, self.P, OtherSparse, Offset + 4, OtherBytes)
					self.CachedEstimate = -1
					self.FgraSum = -1
					return
				end
			end
		end
		return
	end

	local OtherDense = Other.Dense :: buffer
	if self.Sparse then
		local Dense = buffer.create(self.M)
		if Other.P == self.P then
			buffer.copy(Dense, 0, OtherDense, 0, self.M)
		else
			MergeDenseDownCore(Dense, self.P, OtherDense, Other.P)
		end
		local SelfSparse = self.Sparse
		self.Dense = Dense
		self.Sparse = false
		local Count = self.SparseCount
		self.SparseCount = 0
		if Count > 0 then
			FoldSparseIntoDense(Dense, self.P, SelfSparse, 0, buffer.len(SelfSparse))
		end
		self.CachedEstimate = -1
		self.FgraSum = -1
		return
	end

	if Other.P == self.P then
		MergeDenseSameCore(self.Dense :: buffer, OtherDense, self.M)
		self.CachedEstimate = -1
		self.FgraSum = -1
	else
		MergeDenseDownCore(self.Dense :: buffer, self.P, OtherDense, Other.P)
		self.CachedEstimate = -1
		self.FgraSum = -1
	end
end

local function Downsize(self: UltraLogLogData, NewPrecision: number): UltraLogLog
	if type(NewPrecision) ~= "number" or NewPrecision ~= NewPrecision or NewPrecision < MIN_PRECISION or NewPrecision > MAX_PRECISION then
		error(`UltraLogLog.Downsize expected Precision in [{MIN_PRECISION}, {MAX_PRECISION}], got {NewPrecision}`, 2)
	end
	local TargetP = math.floor(NewPrecision)
	if TargetP >= self.P then
		return (self :: any):Clone()
	end
	local Out = New(TargetP)
	Merge(Out :: any, self)
	return Out
end

local function Clone(self: UltraLogLogData): UltraLogLog
	local CopyDense: buffer | false = false
	local CopySparse: buffer | false = false
	if self.Dense then
		local B = buffer.create(self.M)
		buffer.copy(B, 0, self.Dense, 0, self.M)
		CopyDense = B
	else
		local Src = self.Sparse :: buffer
		local B = buffer.create(buffer.len(Src))
		buffer.copy(B, 0, Src)
		CopySparse = B
	end
	local Data: UltraLogLogData = {
		P = self.P,
		M = self.M,
		Dense = CopyDense,
		Sparse = CopySparse,
		SparseCount = self.SparseCount,
		CachedEstimate = self.CachedEstimate,
		FgraSum = self.FgraSum,
		C0 = self.C0,
		C4 = self.C4,
		C8 = self.C8,
		C10 = self.C10,
	}
	return setmetatable(Data, UltraLogLog) :: UltraLogLog
end

local function Clear(self: UltraLogLogData): ()
	local InitBytes = if self.M < INITIAL_SPARSE_BYTES then self.M else INITIAL_SPARSE_BYTES
	local Sparse = self.Sparse
	if Sparse and buffer.len(Sparse) == InitBytes then
		buffer.fill(Sparse, 0, 0)
	else
		self.Sparse = buffer.create(InitBytes)
	end
	self.Dense = false
	self.SparseCount = 0
	self.CachedEstimate = 0
	self.FgraSum = -1
	self.C0 = 0
	self.C4 = 0
	self.C8 = 0
	self.C10 = 0
end

local function WriteVarInt(Buf: buffer, Offset: number, Val: number): number
	while Val >= 128 do
		buffer.writeu8(Buf, Offset, bit32.bor(bit32.band(Val, 127), 128))
		Offset += 1
		Val = bit32.rshift(Val, 7)
	end
	buffer.writeu8(Buf, Offset, Val)
	return Offset + 1
end

local function ReadVarInt28(Data: buffer, Offset: number, Len: number): (number, number)
	local Val = 0
	local Shift = 0
	for _ = 1, 4 do
		if Offset >= Len then
			return -1, Offset
		end
		local Byte = buffer.readu8(Data, Offset)
		Offset += 1
		if Byte < 128 then
			return Val + bit32.lshift(Byte, Shift), Offset
		end
		Val += bit32.lshift(Byte - 128, Shift)
		Shift += 7
	end
	return -1, Offset
end

local function Serialize(self: UltraLogLogData): buffer
	local Dense = self.Dense
	if Dense then
		local Out = buffer.create(1 + self.M)
		buffer.writeu8(Out, 0, self.P)
		buffer.copy(Out, 1, Dense, 0, self.M)
		return Out
	end

	local Count = self.SparseCount
	if Count == 0 then
		local Out = buffer.create(2)
		buffer.writeu8(Out, 0, self.P + 128)
		return Out
	end

	local Sparse = self.Sparse :: buffer
	local Entries = table.create(Count) :: { number }
	local N = 0
	for Offset = 0, buffer.len(Sparse) - 4, 4 do
		local Entry = buffer.readu32(Sparse, Offset)
		if Entry ~= 0 then
			N += 1
			Entries[N] = Entry
		end
	end
	if Count > 1 then
		table.sort(Entries)
	end

	local Scratch = AcquireScratch(5 + Count * 5)
	local DiffMask = bit32.lshift(1, SPARSE_PRECISION - self.P) - 1
	buffer.writeu8(Scratch, 0, self.P + 128)
	local Cursor = WriteVarInt(Scratch, 1, Count)
	local PrevIdx = -1

	for Index = 1, Count do
		local Entry = Entries[Index]
		local SparseIdx = bit32.rshift(Entry, 6)
		local HasNlz = if bit32.band(SparseIdx, DiffMask) == 0 then 1 else 0
		local Val = (SparseIdx - PrevIdx - 1) * 2 + HasNlz
		if Val < 128 then
			buffer.writeu8(Scratch, Cursor, Val)
			Cursor += 1
		elseif Val < 16384 then
			buffer.writeu8(Scratch, Cursor, bit32.bor(bit32.band(Val, 127), 128))
			buffer.writeu8(Scratch, Cursor + 1, bit32.rshift(Val, 7))
			Cursor += 2
		else
			Cursor = WriteVarInt(Scratch, Cursor, Val)
		end
		if HasNlz == 1 then
			buffer.writeu8(Scratch, Cursor, bit32.band(Entry, 63))
			Cursor += 1
		end
		PrevIdx = SparseIdx
	end

	local Out = buffer.create(Cursor)
	buffer.copy(Out, 0, Scratch, 0, Cursor)
	return Out
end

local function Deserialize(Data: buffer): UltraLogLog?
	if typeof(Data) ~= "buffer" then
		return nil
	end
	local Len = buffer.len(Data)
	if Len < 2 then
		return nil
	end

	local Header = buffer.readu8(Data, 0)
	local P = bit32.band(Header, 0x7F)
	if P < MIN_PRECISION or P > MAX_PRECISION then
		return nil
	end
	local M = bit32.lshift(1, P)

	if Header < 128 then
		if Len ~= 1 + M then
			return nil
		end
		local MinNonZero = bit32.lshift(P - 1, 2)
		for Offset = 1, M do
			local Reg = buffer.readu8(Data, Offset)
			if Reg ~= 0 and Reg < MinNonZero then
				return nil
			end
		end
		local Dense = buffer.create(M)
		buffer.copy(Dense, 0, Data, 1, M)
		local State: UltraLogLogData = {
			P = P,
			M = M,
			Dense = Dense,
			Sparse = false,
			SparseCount = 0,
			CachedEstimate = -1,
			FgraSum = -1,
			C0 = 0,
			C4 = 0,
			C8 = 0,
			C10 = 0,
		}
		return setmetatable(State, UltraLogLog) :: UltraLogLog
	end

	local Count, Cursor = ReadVarInt28(Data, 1, Len)
	if Count < 0 or Count > SPARSE_REGISTERS or Count > Len - Cursor then
		return nil
	end

	local Diff = SPARSE_PRECISION - P
	local DiffMask = bit32.lshift(1, Diff) - 1
	local SubShift = 32 - Diff
	local Oversize = Count * 16 > M * 3

	local Dense: buffer? = nil
	local Sparse: buffer? = nil
	local ByteMask = 0

	if Oversize then
		Dense = buffer.create(M)
	else
		local CapBytes = if M < INITIAL_SPARSE_BYTES then M else INITIAL_SPARSE_BYTES
		while Count * 16 > CapBytes * 3 do
			CapBytes *= 4
			if CapBytes > M then
				CapBytes = M
			end
		end
		Sparse = buffer.create(CapBytes)
		ByteMask = CapBytes - 4
	end

	local PrevIdx = -1
	for _ = 1, Count do
		if Cursor >= Len then
			return nil
		end
		local DeltaCode = buffer.readu8(Data, Cursor)
		if DeltaCode < 128 then
			Cursor += 1
		elseif Cursor + 1 < Len then
			local B1 = buffer.readu8(Data, Cursor + 1)
			if B1 < 128 then
				DeltaCode = (DeltaCode - 128) + B1 * 128
				Cursor += 2
			else
				DeltaCode, Cursor = ReadVarInt28(Data, Cursor, Len)
				if DeltaCode < 0 then
					return nil
				end
			end
		else
			return nil
		end

		local HasNlz = bit32.band(DeltaCode, 1)
		local SparseIdx = PrevIdx + 1 + bit32.rshift(DeltaCode, 1)
		if SparseIdx >= SPARSE_REGISTERS then
			return nil
		end
		if (HasNlz == 1) ~= (bit32.band(SparseIdx, DiffMask) == 0) then
			return nil
		end

		local EncodedNlz = 1
		if HasNlz == 1 then
			if Cursor >= Len then
				return nil
			end
			EncodedNlz = buffer.readu8(Data, Cursor)
			Cursor += 1
			if EncodedNlz == 0 or EncodedNlz > SPARSE_MAX_NLZ + 1 then
				return nil
			end
		end

		if Dense then
			local DenseIdx = bit32.rshift(SparseIdx, Diff)
			local Nlz = if HasNlz == 1 then Diff + EncodedNlz - 1 else bit32.countlz(bit32.lshift(bit32.band(SparseIdx, DiffMask), SubShift))
			UpdateDenseRegister(Dense, DenseIdx, Nlz + P - 1)
		else
			local SparseBuf = Sparse :: buffer
			local Slot = bit32.band(bit32.lshift(bit32.bxor(SparseIdx, bit32.rshift(SparseIdx, 13)), 2), ByteMask)
			while buffer.readu32(SparseBuf, Slot) ~= 0 do
				Slot = bit32.band(Slot + 4, ByteMask)
			end
			buffer.writeu32(SparseBuf, Slot, bit32.bor(bit32.lshift(SparseIdx, 6), EncodedNlz))
		end

		PrevIdx = SparseIdx
	end

	if Cursor ~= Len then
		return nil
	end

	local State: UltraLogLogData = {
		P = P,
		M = M,
		Dense = if Dense then Dense else false,
		Sparse = if Sparse then Sparse else false,
		SparseCount = if Dense then 0 else Count,
		CachedEstimate = if Count == 0 then 0 else -1,
		FgraSum = -1,
		C0 = 0,
		C4 = 0,
		C8 = 0,
		C10 = 0,
	}
	return setmetatable(State, UltraLogLog) :: UltraLogLog
end

local function Precision(self: UltraLogLogData): number
	return self.P
end

local function IsEmpty(self: UltraLogLogData): boolean
	local Dense = self.Dense
	if not Dense then
		return self.SparseCount == 0
	end
	for Offset = 0, self.M - 4, 4 do
		if buffer.readu32(Dense, Offset) ~= 0 then
			return false
		end
	end
	return true
end

local function ClearCaches(): ()
	CachedHist = nil
	CachedScratch = nil
	CachedContrib = nil
end

Lazy.RegisterCacheCleaner(ClearCaches)

UltraLogLog.Add = Add :: any
UltraLogLog.AddHash = AddHash :: any
UltraLogLog.Estimate = Estimate :: any
UltraLogLog.Merge = Merge :: any
UltraLogLog.Downsize = Downsize :: any
UltraLogLog.Clone = Clone :: any
UltraLogLog.Clear = Clear :: any
UltraLogLog.Serialize = Serialize :: any
UltraLogLog.Precision = Precision :: any
UltraLogLog.IsEmpty = IsEmpty :: any
table.freeze(UltraLogLog)

return table.freeze({
	New = New,
	Deserialize = Deserialize,
	ClearCaches = ClearCaches,
})
