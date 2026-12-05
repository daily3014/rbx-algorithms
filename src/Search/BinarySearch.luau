--!strict
--!optimize 2

--[=[
	BinarySearch: O(log n) search over ascending sorted arrays.

	Provides fast comparator-free paths for numbers/strings and optional
	three-way Comparator(Item, Target) -> number (<0, 0, >0) for records.

	Return type: { Find, LowerBound, UpperBound }
	Example usage:
		local Index = BinarySearch.Find(SortedNumbers, 42)
		local First = BinarySearch.LowerBound(SortedNumbers, 42)
--]=]

export type Comparator<T> = (Item: T, Target: T) -> number

@native
local function FindNumber(Sorted: { number }, Target: number): number?
	local Lo = 1
	local Hi = #Sorted
	while Lo <= Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		local Value = Sorted[Mid]
		if Value == Target then
			return Mid
		elseif Value < Target then
			Lo = Mid + 1
		else
			Hi = Mid - 1
		end
	end
	return nil
end

@native
local function FindDefault<T>(Sorted: { T }, Target: T): number?
	local Lo = 1
	local Hi = #Sorted
	while Lo <= Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		local Value: any = Sorted[Mid]
		if Value == Target then
			return Mid
		elseif Value < (Target :: any) then
			Lo = Mid + 1
		else
			Hi = Mid - 1
		end
	end
	return nil
end

local function Find<T>(Sorted: { T }, Target: T, Compare: Comparator<T>?): number?
	if Compare == nil then
		if type(Target) == "number" then
			return FindNumber(Sorted :: any, Target :: any)
		end
		return FindDefault(Sorted, Target)
	end
	local Lo = 1
	local Hi = #Sorted
	while Lo <= Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		local Diff = Compare(Sorted[Mid], Target)
		if Diff == 0 then
			return Mid
		elseif Diff < 0 then
			Lo = Mid + 1
		else
			Hi = Mid - 1
		end
	end
	return nil
end

@native
local function LowerBoundNumber(Sorted: { number }, Target: number): number
	local Lo = 1
	local Hi = #Sorted + 1
	while Lo < Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		if Sorted[Mid] < Target then
			Lo = Mid + 1
		else
			Hi = Mid
		end
	end
	return Lo
end

@native
local function LowerBoundDefault<T>(Sorted: { T }, Target: T): number
	local Lo = 1
	local Hi = #Sorted + 1
	while Lo < Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		if (Sorted[Mid] :: any) < (Target :: any) then
			Lo = Mid + 1
		else
			Hi = Mid
		end
	end
	return Lo
end

local function LowerBound<T>(Sorted: { T }, Target: T, Compare: Comparator<T>?): number
	if Compare == nil then
		if type(Target) == "number" then
			return LowerBoundNumber(Sorted :: any, Target :: any)
		end
		return LowerBoundDefault(Sorted, Target)
	end
	local Lo = 1
	local Hi = #Sorted + 1
	while Lo < Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		if Compare(Sorted[Mid], Target) < 0 then
			Lo = Mid + 1
		else
			Hi = Mid
		end
	end
	return Lo
end

@native
local function UpperBoundNumber(Sorted: { number }, Target: number): number
	local Lo = 1
	local Hi = #Sorted + 1
	while Lo < Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		if Sorted[Mid] <= Target then
			Lo = Mid + 1
		else
			Hi = Mid
		end
	end
	return Lo
end

@native
local function UpperBoundDefault<T>(Sorted: { T }, Target: T): number
	local Lo = 1
	local Hi = #Sorted + 1
	while Lo < Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		if (Sorted[Mid] :: any) <= (Target :: any) then
			Lo = Mid + 1
		else
			Hi = Mid
		end
	end
	return Lo
end

local function UpperBound<T>(Sorted: { T }, Target: T, Compare: Comparator<T>?): number
	if Compare == nil then
		if type(Target) == "number" then
			return UpperBoundNumber(Sorted :: any, Target :: any)
		end
		return UpperBoundDefault(Sorted, Target)
	end
	local Lo = 1
	local Hi = #Sorted + 1
	while Lo < Hi do
		local Mid = bit32.rshift(Lo + Hi, 1)
		if Compare(Sorted[Mid], Target) <= 0 then
			Lo = Mid + 1
		else
			Hi = Mid
		end
	end
	return Lo
end

return table.freeze({
	Find = Find,
	LowerBound = LowerBound,
	UpperBound = UpperBound,
})
