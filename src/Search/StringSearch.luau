--!strict
--!optimize 2

--[=[
	StringSearch: fast byte-level substring search over buffers or strings
	using Sunday QuickSearch (first+last byte prefilter), Boyer-Moore-Horspool,
	and Knuth-Morris-Pratt (guaranteed O(N + M) worst case).

	Offsets are 0-based byte indices. StartOffset defaults to 0.

	Return type: { FindSunday, FindBMH, FindKMP, FindAll, ClearCaches }
	Example usage:
		local Offset = StringSearch.FindSunday(PayloadBuffer, "MARKER")
--]=]

local Lazy = require("../Lazy")

local MAX_CACHED_SCRATCH = 65536

local CachedSkip: buffer? = nil
local CachedLps: buffer? = nil
local CachedHay: buffer? = nil
local CachedNdl: buffer? = nil

local function ToBuffer(Input: buffer | string, IsHaystack: boolean): (buffer, number)
	if typeof(Input) == "buffer" then
		return Input, buffer.len(Input)
	end
	local Len = string.len(Input)
	if Len == 0 then
		return buffer.create(0), 0
	end
	local Cached = if IsHaystack then CachedHay else CachedNdl
	if Cached and buffer.len(Cached) >= Len then
		buffer.writestring(Cached, 0, Input, Len)
		return Cached, Len
	end
	local Size = 256
	while Size < Len do
		Size *= 2
	end
	local Built = buffer.create(Size)
	buffer.writestring(Built, 0, Input, Len)
	if Size <= MAX_CACHED_SCRATCH then
		if IsHaystack then
			CachedHay = Built
		else
			CachedNdl = Built
		end
	end
	return Built, Len
end

local function GetSkipTable(): buffer
	local Skip = CachedSkip
	if Skip then
		return Skip
	end
	local Built = buffer.create(1024)
	CachedSkip = Built
	return Built
end

local function GetLpsTable(NeedleLen: number): buffer
	local Bytes = bit32.lshift(NeedleLen, 2)
	local Lps = CachedLps
	if Lps and buffer.len(Lps) >= Bytes then
		return Lps
	end
	local Size = 256
	while Size < Bytes do
		Size *= 2
	end
	local Built = buffer.create(Size)
	if Size <= MAX_CACHED_SCRATCH then
		CachedLps = Built
	end
	return Built
end

@native
local function BMHCore(
	Hay: buffer,
	HayLen: number,
	Ndl: buffer,
	NdlLen: number,
	StartOffset: number,
	Skip: buffer
): number?
	if NdlLen == 0 then
		return if StartOffset <= HayLen then StartOffset else nil
	end
	local Last = NdlLen - 1
	local Limit = HayLen - NdlLen
	if StartOffset > Limit then
		return nil
	end

	for Byte = 0, 255 do
		buffer.writeu32(Skip, bit32.lshift(Byte, 2), NdlLen)
	end
	for Index = 0, Last - 1 do
		local B = buffer.readu8(Ndl, Index)
		buffer.writeu32(Skip, bit32.lshift(B, 2), Last - Index)
	end

	local LastChar = buffer.readu8(Ndl, Last)
	local Pos = StartOffset
	while Pos <= Limit do
		local TailByte = buffer.readu8(Hay, Pos + Last)
		if TailByte == LastChar then
			local K = Last - 1
			while K >= 0 and buffer.readu8(Hay, Pos + K) == buffer.readu8(Ndl, K) do
				K -= 1
			end
			if K < 0 then
				return Pos
			end
		end
		Pos += buffer.readu32(Skip, bit32.lshift(TailByte, 2))
	end

	return nil
end

@native
local function BuildLps(Ndl: buffer, NdlLen: number, Lps: buffer): ()
	buffer.writeu32(Lps, 0, 0)
	local Len = 0
	local Index = 1
	while Index < NdlLen do
		if buffer.readu8(Ndl, Index) == buffer.readu8(Ndl, Len) then
			Len += 1
			buffer.writeu32(Lps, bit32.lshift(Index, 2), Len)
			Index += 1
		elseif Len ~= 0 then
			Len = buffer.readu32(Lps, bit32.lshift(Len - 1, 2))
		else
			buffer.writeu32(Lps, bit32.lshift(Index, 2), 0)
			Index += 1
		end
	end
end

@native
local function KMPCore(
	Hay: buffer,
	HayLen: number,
	Ndl: buffer,
	NdlLen: number,
	StartOffset: number,
	Lps: buffer
): number?
	if NdlLen == 0 then
		return if StartOffset <= HayLen then StartOffset else nil
	end
	if StartOffset + NdlLen > HayLen then
		return nil
	end

	BuildLps(Ndl, NdlLen, Lps)

	local I = StartOffset
	local J = 0
	while I < HayLen do
		if buffer.readu8(Hay, I) == buffer.readu8(Ndl, J) then
			I += 1
			J += 1
			if J == NdlLen then
				return I - NdlLen
			end
		elseif J ~= 0 then
			J = buffer.readu32(Lps, bit32.lshift(J - 1, 2))
		else
			I += 1
		end
	end

	return nil
end

@native
local function FindAllCore(
	Hay: buffer,
	HayLen: number,
	Ndl: buffer,
	NdlLen: number,
	Lps: buffer
): { number }
	local Results: { number } = {}
	if NdlLen == 0 or NdlLen > HayLen then
		return Results
	end

	BuildLps(Ndl, NdlLen, Lps)

	local OutCount = 0
	local I = 0
	local J = 0
	while I < HayLen do
		if buffer.readu8(Hay, I) == buffer.readu8(Ndl, J) then
			I += 1
			J += 1
			if J == NdlLen then
				OutCount += 1
				Results[OutCount] = I - NdlLen
				J = buffer.readu32(Lps, bit32.lshift(J - 1, 2))
			end
		elseif J ~= 0 then
			J = buffer.readu32(Lps, bit32.lshift(J - 1, 2))
		else
			I += 1
		end
	end

	return Results
end

@native
local function SundayCore(
	Hay: buffer,
	HayLen: number,
	Ndl: buffer,
	NdlLen: number,
	StartOffset: number,
	Skip: buffer
): number?
	if NdlLen == 0 then
		return if StartOffset <= HayLen then StartOffset else nil
	end
	local Limit = HayLen - NdlLen
	if StartOffset > Limit then
		return nil
	end

	local DefaultStep = NdlLen + 1
	for Byte = 0, 255 do
		buffer.writeu32(Skip, bit32.lshift(Byte, 2), DefaultStep)
	end
	for Index = 0, NdlLen - 1 do
		buffer.writeu32(Skip, bit32.lshift(buffer.readu8(Ndl, Index), 2), NdlLen - Index)
	end

	local Last = NdlLen - 1
	local FirstChar = buffer.readu8(Ndl, 0)
	local LastChar = buffer.readu8(Ndl, Last)
	local Pos = StartOffset
	while Pos <= Limit do
		if buffer.readu8(Hay, Pos) == FirstChar and buffer.readu8(Hay, Pos + Last) == LastChar then
			local K = 1
			while K < Last and buffer.readu8(Hay, Pos + K) == buffer.readu8(Ndl, K) do
				K += 1
			end
			if K >= Last then
				return Pos
			end
		end
		if Pos == Limit then
			return nil
		end
		Pos += buffer.readu32(Skip, bit32.lshift(buffer.readu8(Hay, Pos + NdlLen), 2))
	end

	return nil
end

local function FindSunday(Haystack: buffer | string, Needle: buffer | string, StartOffset: number?): number?
	local Start = if StartOffset ~= nil and StartOffset == StartOffset then math.max(0, math.floor(StartOffset)) else 0
	local Hay, HayLen = ToBuffer(Haystack, true)
	local Ndl, NdlLen = ToBuffer(Needle, false)
	return SundayCore(Hay, HayLen, Ndl, NdlLen, Start, GetSkipTable())
end

local function FindBMH(Haystack: buffer | string, Needle: buffer | string, StartOffset: number?): number?
	local Start = if StartOffset ~= nil and StartOffset == StartOffset then math.max(0, math.floor(StartOffset)) else 0
	local Hay, HayLen = ToBuffer(Haystack, true)
	local Ndl, NdlLen = ToBuffer(Needle, false)
	return BMHCore(Hay, HayLen, Ndl, NdlLen, Start, GetSkipTable())
end

local function FindKMP(Haystack: buffer | string, Needle: buffer | string, StartOffset: number?): number?
	local Start = if StartOffset ~= nil and StartOffset == StartOffset then math.max(0, math.floor(StartOffset)) else 0
	local Hay, HayLen = ToBuffer(Haystack, true)
	local Ndl, NdlLen = ToBuffer(Needle, false)
	if NdlLen == 0 then
		return if Start <= HayLen then Start else nil
	end
	return KMPCore(Hay, HayLen, Ndl, NdlLen, Start, GetLpsTable(NdlLen))
end

local function FindAll(Haystack: buffer | string, Needle: buffer | string): { number }
	local Hay, HayLen = ToBuffer(Haystack, true)
	local Ndl, NdlLen = ToBuffer(Needle, false)
	if NdlLen == 0 then
		return {}
	end
	return FindAllCore(Hay, HayLen, Ndl, NdlLen, GetLpsTable(NdlLen))
end

local function ClearCaches(): ()
	CachedSkip = nil
	CachedLps = nil
	CachedHay = nil
	CachedNdl = nil
end

Lazy.RegisterCacheCleaner(ClearCaches)

return table.freeze({
	FindSunday = FindSunday,
	FindBMH = FindBMH,
	FindKMP = FindKMP,
	FindAll = FindAll,
	ClearCaches = ClearCaches,
})
