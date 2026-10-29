--!strict
const SUFFIXES = { "", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc" }

const Format = {}

function Format.Commas(value: number): string
	const whole = tostring(math.floor(math.abs(value)))
	const grouped = string.reverse((string.gsub(string.reverse(whole), "(%d%d%d)", "%1,")))
	const trimmed = if string.sub(grouped, 1, 1) == "," then string.sub(grouped, 2) else grouped
	return if value < 0 then "-" .. trimmed else trimmed
end

function Format.Abbreviate(value: number, decimals: number?): string
	const magnitude = math.abs(value)
	if magnitude < 1000 then
		return tostring(math.floor(value))
	end

	const tier = math.min(math.floor(math.log10(magnitude) / 3), #SUFFIXES - 1)
	const scaled = value / 10 ^ (tier * 3)
	const formatted = string.format("%." .. tostring(decimals or 1) .. "f", scaled)
	const text = if string.find(formatted, ".", 1, true) then (string.gsub((string.gsub(formatted, "0+$", "")), "%.$", "")) else formatted
	return text .. SUFFIXES[tier + 1]
end

function Format.Time(seconds: number): string
	const total = math.max(0, math.floor(seconds))
	const hours = total // 3600
	const minutes = (total % 3600) // 60
	const remaining = total % 60

	if hours > 0 then
		return string.format("%d:%02d:%02d", hours, minutes, remaining)
	end
	return string.format("%d:%02d", minutes, remaining)
end

function Format.Percent(ratio: number, decimals: number?): string
	return string.format("%." .. tostring(decimals or 0) .. "f%%", ratio * 100)
end

return table.freeze(Format)
