--!strict
--!optimize 2

--[=[
	FuzzySearch: zero-allocation string edit distance and fuzzy ranking
	(Levenshtein, DamerauLevenshtein, JaroWinkler, Rank) backed by reusable
	scratch buffers.

	Levenshtein (Myers 1999) and DamerauLevenshtein (Hyyro 2003) use 32-bit
	bit-parallel kernels whenever min(#A, #B) <= 32, falling back to two-row
	and three-row dynamic programming for longer strings.

	Return type: { Levenshtein, DamerauLevenshtein, JaroWinkler, Rank, ClearCaches }
	Example usage:
		local Dist = FuzzySearch.Levenshtein("kitten", "sitting")
		local Matches = FuzzySearch.Rank("swrd", { "Sword", "Shield", "Bow" })
--]=]

local Lazy = require("../Lazy")

export type RankedMatch = {
	Value: string,
	Score: number,
	Index: number,
}

local MAX_CACHED_SCRATCH = 16384

local RowBufA: buffer? = nil
local RowBufB: buffer? = nil
local RowBufC: buffer? = nil
local StrBufA: buffer? = nil
local StrBufB: buffer? = nil
local FlagBufA: buffer? = nil
local FlagBufB: buffer? = nil
local PeqBuf: buffer? = nil

local function GetPeqBuffer(): buffer
	local Peq = PeqBuf
	if Peq then
		return Peq
	end
	local Built = buffer.create(1024)
	PeqBuf = Built
	return Built
end

local function EnsureBuffer(Current: buffer?, Needed: number): (buffer, boolean)
	if Current and buffer.len(Current) >= Needed then
		return Current, true
	end
	local Size = 256
	while Size < Needed do
		Size *= 2
	end
	return buffer.create(Size), Size <= MAX_CACHED_SCRATCH
end

local function LoadStrings(A: string, B: string): (buffer, number, buffer, number)
	local LenA = string.len(A)
	local LenB = string.len(B)
	local BufA, KeepA = EnsureBuffer(StrBufA, math.max(1, LenA))
	if KeepA then
		StrBufA = BufA
	end
	local BufB, KeepB = EnsureBuffer(StrBufB, math.max(1, LenB))
	if KeepB then
		StrBufB = BufB
	end
	if LenA > 0 then
		buffer.writestring(BufA, 0, A, LenA)
	end
	if LenB > 0 then
		buffer.writestring(BufB, 0, B, LenB)
	end
	return BufA, LenA, BufB, LenB
end

@native
local function LevenshteinCore(BufA: buffer, LenA: number, BufB: buffer, LenB: number, Prev: buffer, Curr: buffer): number
	for J = 0, LenB do
		buffer.writeu32(Prev, bit32.lshift(J, 2), J)
	end

	for I = 1, LenA do
		local CharA = buffer.readu8(BufA, I - 1)
		buffer.writeu32(Curr, 0, I)
		for J = 1, LenB do
			local Off = bit32.lshift(J, 2)
			local PrevOff = Off - 4
			local Cost = if CharA == buffer.readu8(BufB, J - 1) then 0 else 1
			local Del = buffer.readu32(Prev, Off) + 1
			local Ins = buffer.readu32(Curr, PrevOff) + 1
			local Sub = buffer.readu32(Prev, PrevOff) + Cost
			local Best = if Del < Ins then Del else Ins
			if Sub < Best then
				Best = Sub
			end
			buffer.writeu32(Curr, Off, Best)
		end
		Prev, Curr = Curr, Prev
	end

	return buffer.readu32(Prev, bit32.lshift(LenB, 2))
end

@native
local function MyersLevenshteinCore(BufA: buffer, LenA: number, BufB: buffer, LenB: number, EqTbl: buffer): number
	for Index = 0, LenB - 1 do
		local Off = bit32.lshift(buffer.readu8(BufB, Index), 2)
		buffer.writeu32(EqTbl, Off, bit32.bor(buffer.readu32(EqTbl, Off), bit32.lshift(1, Index)))
	end

	local VP = 0xFFFFFFFF
	local VN = 0
	local Score = LenB
	local Mask = bit32.lshift(1, LenB - 1)

	for Index = 0, LenA - 1 do
		local Eq = buffer.readu32(EqTbl, bit32.lshift(buffer.readu8(BufA, Index), 2))
		local Xv = bit32.bor(Eq, VN)
		local Xh = bit32.bor(bit32.bxor(bit32.bor(bit32.band(Eq, VP) + VP, 0), VP), Eq)
		local Ph = bit32.bor(VN, bit32.bnot(bit32.bor(Xh, VP)))
		local Nh = bit32.band(VP, Xh)

		if bit32.btest(Ph, Mask) then
			Score += 1
		elseif bit32.btest(Nh, Mask) then
			Score -= 1
		end

		Ph = bit32.bor(bit32.lshift(Ph, 1), 1)
		Nh = bit32.lshift(Nh, 1)
		VP = bit32.bor(Nh, bit32.bnot(bit32.bor(Xv, Ph)))
		VN = bit32.band(Ph, Xv)
	end

	for Index = 0, LenB - 1 do
		buffer.writeu32(EqTbl, bit32.lshift(buffer.readu8(BufB, Index), 2), 0)
	end

	return Score
end

@native
local function HyyroDamerauCore(BufA: buffer, LenA: number, BufB: buffer, LenB: number, EqTbl: buffer): number
	for Index = 0, LenB - 1 do
		local Off = bit32.lshift(buffer.readu8(BufB, Index), 2)
		buffer.writeu32(EqTbl, Off, bit32.bor(buffer.readu32(EqTbl, Off), bit32.lshift(1, Index)))
	end

	local VP = 0xFFFFFFFF
	local VN = 0
	local D0 = 0
	local PrevEq = 0
	local Score = LenB
	local Mask = bit32.lshift(1, LenB - 1)

	for Index = 0, LenA - 1 do
		local Eq = buffer.readu32(EqTbl, bit32.lshift(buffer.readu8(BufA, Index), 2))
		local Trans = bit32.band(bit32.lshift(bit32.band(bit32.bnot(D0), Eq), 1), PrevEq)
		local Xv = bit32.bor(Eq, VN)
		local NewD0 = bit32.bor(bit32.bor(bit32.bxor(bit32.bor(bit32.band(Eq, VP) + VP, 0), VP), Xv), Trans)
		local Ph = bit32.bor(VN, bit32.bnot(bit32.bor(NewD0, VP)))
		local Nh = bit32.band(VP, NewD0)

		if bit32.btest(Ph, Mask) then
			Score += 1
		elseif bit32.btest(Nh, Mask) then
			Score -= 1
		end

		Ph = bit32.bor(bit32.lshift(Ph, 1), 1)
		Nh = bit32.lshift(Nh, 1)
		VP = bit32.bor(Nh, bit32.bnot(bit32.bor(NewD0, Ph)))
		VN = bit32.band(Ph, NewD0)
		D0 = NewD0
		PrevEq = Eq
	end

	for Index = 0, LenB - 1 do
		buffer.writeu32(EqTbl, bit32.lshift(buffer.readu8(BufB, Index), 2), 0)
	end

	return Score
end

local function Levenshtein(A: string, B: string): number
	if A == B then
		return 0
	end
	local LenA = string.len(A)
	local LenB = string.len(B)
	if LenA == 0 then
		return LenB
	end
	if LenB == 0 then
		return LenA
	end
	if LenA < LenB then
		A, B = B, A
		LenA, LenB = LenB, LenA
	end

	local BufA, _, BufB, _ = LoadStrings(A, B)
	if LenB <= 32 then
		return MyersLevenshteinCore(BufA, LenA, BufB, LenB, GetPeqBuffer())
	end

	local RowBytes = bit32.lshift(LenB + 1, 2)
	local Prev, KeepP = EnsureBuffer(RowBufA, RowBytes)
	if KeepP then
		RowBufA = Prev
	end
	local Curr, KeepC = EnsureBuffer(RowBufB, RowBytes)
	if KeepC then
		RowBufB = Curr
	end

	return LevenshteinCore(BufA, LenA, BufB, LenB, Prev, Curr)
end

@native
local function DamerauCore(
	BufA: buffer,
	LenA: number,
	BufB: buffer,
	LenB: number,
	Prev2: buffer,
	Prev1: buffer,
	Curr: buffer
): number
	for J = 0, LenB do
		buffer.writeu32(Prev1, bit32.lshift(J, 2), J)
	end

	local LastCharA = -1
	for I = 1, LenA do
		local CharA = buffer.readu8(BufA, I - 1)
		buffer.writeu32(Curr, 0, I)
		local LastCharB = -1
		for J = 1, LenB do
			local CharB = buffer.readu8(BufB, J - 1)
			local Off = bit32.lshift(J, 2)
			local PrevOff = Off - 4
			local Cost = if CharA == CharB then 0 else 1
			local Del = buffer.readu32(Prev1, Off) + 1
			local Ins = buffer.readu32(Curr, PrevOff) + 1
			local Sub = buffer.readu32(Prev1, PrevOff) + Cost
			local Best = if Del < Ins then Del else Ins
			if Sub < Best then
				Best = Sub
			end
			if I > 1 and J > 1 and CharA == LastCharB and LastCharA == CharB then
				local Trans = buffer.readu32(Prev2, Off - 8) + 1
				if Trans < Best then
					Best = Trans
				end
			end
			buffer.writeu32(Curr, Off, Best)
			LastCharB = CharB
		end
		LastCharA = CharA
		Prev2, Prev1, Curr = Prev1, Curr, Prev2
	end

	return buffer.readu32(Prev1, bit32.lshift(LenB, 2))
end

local function DamerauLevenshtein(A: string, B: string): number
	if A == B then
		return 0
	end
	local LenA = string.len(A)
	local LenB = string.len(B)
	if LenA == 0 then
		return LenB
	end
	if LenB == 0 then
		return LenA
	end
	if LenA < LenB then
		A, B = B, A
		LenA, LenB = LenB, LenA
	end

	local BufA, _, BufB, _ = LoadStrings(A, B)
	if LenB <= 32 then
		return HyyroDamerauCore(BufA, LenA, BufB, LenB, GetPeqBuffer())
	end
	local RowBytes = bit32.lshift(LenB + 1, 2)
	local P2, K2 = EnsureBuffer(RowBufA, RowBytes)
	if K2 then
		RowBufA = P2
	end
	local P1, K1 = EnsureBuffer(RowBufB, RowBytes)
	if K1 then
		RowBufB = P1
	end
	local Cu, Kc = EnsureBuffer(RowBufC, RowBytes)
	if Kc then
		RowBufC = Cu
	end

	return DamerauCore(BufA, LenA, BufB, LenB, P2, P1, Cu)
end

@native
local function JaroWinklerCore(
	BufA: buffer,
	LenA: number,
	BufB: buffer,
	LenB: number,
	FlagsA: buffer,
	FlagsB: buffer,
	PrefixScale: number
): number
	local MaxLen = if LenA > LenB then LenA else LenB
	local MatchDist = math.max(0, bit32.rshift(MaxLen, 1) - 1)

	buffer.fill(FlagsA, 0, 0, LenA)
	buffer.fill(FlagsB, 0, 0, LenB)

	local Matches = 0
	for I = 0, LenA - 1 do
		local CharA = buffer.readu8(BufA, I)
		local Start = I - MatchDist
		if Start < 0 then
			Start = 0
		end
		local Stop = I + MatchDist
		if Stop >= LenB then
			Stop = LenB - 1
		end
		for J = Start, Stop do
			if buffer.readu8(FlagsB, J) == 0 and buffer.readu8(BufB, J) == CharA then
				buffer.writeu8(FlagsA, I, 1)
				buffer.writeu8(FlagsB, J, 1)
				Matches += 1
				break
			end
		end
	end

	if Matches == 0 then
		return 0
	end

	local Transpositions = 0
	local K = 0
	for I = 0, LenA - 1 do
		if buffer.readu8(FlagsA, I) ~= 0 then
			while buffer.readu8(FlagsB, K) == 0 do
				K += 1
			end
			if buffer.readu8(BufA, I) ~= buffer.readu8(BufB, K) then
				Transpositions += 1
			end
			K += 1
		end
	end

	local Jaro = (Matches / LenA + Matches / LenB + (Matches - Transpositions * 0.5) / Matches) / 3

	local PrefixLimit = math.min(4, math.min(LenA, LenB))
	local Prefix = 0
	for I = 0, PrefixLimit - 1 do
		if buffer.readu8(BufA, I) ~= buffer.readu8(BufB, I) then
			break
		end
		Prefix += 1
	end

	return Jaro + Prefix * PrefixScale * (1 - Jaro)
end

local function JaroWinkler(A: string, B: string, PrefixScale: number?): number
	if A == B then
		return 1
	end
	local LenA = string.len(A)
	local LenB = string.len(B)
	if LenA == 0 or LenB == 0 then
		return 0
	end

	local Scale = if PrefixScale ~= nil then math.clamp(PrefixScale, 0, 0.25) else 0.1
	local BufA, _, BufB, _ = LoadStrings(A, B)
	local FA, KA = EnsureBuffer(FlagBufA, LenA)
	if KA then
		FlagBufA = FA
	end
	local FB, KB = EnsureBuffer(FlagBufB, LenB)
	if KB then
		FlagBufB = FB
	end

	return JaroWinklerCore(BufA, LenA, BufB, LenB, FA, FB, Scale)
end

local function Rank(
	Query: string,
	Candidates: { string },
	MaxResults: number?,
	MinScore: number?
): { RankedMatch }
	local Threshold = if MinScore ~= nil then MinScore else 0
	local Limit = if MaxResults ~= nil then MaxResults else #Candidates
	local LowerQuery = string.lower(Query)
	local Results: { RankedMatch } = {}
	local OutCount = 0

	for Index = 1, #Candidates do
		local Candidate = Candidates[Index]
		local Score = JaroWinkler(LowerQuery, string.lower(Candidate))
		if Score >= Threshold then
			OutCount += 1
			Results[OutCount] = {
				Value = Candidate,
				Score = Score,
				Index = Index,
			}
		end
	end

	table.sort(Results, function(Left: RankedMatch, Right: RankedMatch): boolean
		if Left.Score ~= Right.Score then
			return Left.Score > Right.Score
		end
		return Left.Index < Right.Index
	end)

	if OutCount > Limit then
		for Index = Limit + 1, OutCount do
			Results[Index] = nil :: any
		end
	end

	return Results
end

local function ClearCaches(): ()
	RowBufA = nil
	RowBufB = nil
	RowBufC = nil
	StrBufA = nil
	StrBufB = nil
	FlagBufA = nil
	FlagBufB = nil
	PeqBuf = nil
end

Lazy.RegisterCacheCleaner(ClearCaches)

return table.freeze({
	Levenshtein = Levenshtein,
	DamerauLevenshtein = DamerauLevenshtein,
	JaroWinkler = JaroWinkler,
	Rank = Rank,
	ClearCaches = ClearCaches,
})
