--!strict
const Players = game:GetService("Players")
const RunService = game:GetService("RunService")
const UserInputService = game:GetService("UserInputService")

const Logger = require(script.Parent.Logger)
const Loader = require(script.Parent.Loader)
const Network = require(script.Parent.Network)

export type Options = {
	enabled: boolean?,
	toggleKey: Enum.KeyCode?,
	allow: ((player: Player) -> boolean)?,
}

type Rate = { name: string, sent: number, sentBytes: number, received: number, receivedBytes: number }

const REFRESH_INTERVAL = 0.5
const TOP_REMOTES = 8
const RECENT_LOGS = 5
const SLOWEST_MODULES = 5

const logger = Logger.new("2X Debug")

const settings = {
	enabled = RunService:IsStudio(),
	toggleKey = Enum.KeyCode.F7,
	allow = nil :: ((player: Player) -> boolean)?,
}

const reports: { Loader.Report } = {}

const Debug = {}

function Debug.Configure(options: Options)
	if options.enabled ~= nil then
		settings.enabled = options.enabled
	end
	if options.toggleKey then
		settings.toggleKey = options.toggleKey
	end
	if options.allow then
		settings.allow = options.allow
	end
end

function Debug.RecordBoot(report: Loader.Report)
	table.insert(reports, report)

	local failures = 0
	for _, record in report.records do
		if record.status ~= "Started" then
			failures += 1
		end
	end

	if failures > 0 then
		logger:Warn("%s booted %d modules in %.3fs with %d failures", report.label, #report.records, report.totalTime, failures)
	else
		logger:Debug("%s booted %d modules in %.3fs", report.label, #report.records, report.totalTime)
	end
end

function Debug.Reports(): { Loader.Report }
	return table.clone(reports)
end

const function slowestModules(limit: number): { Loader.Record }
	const all: { Loader.Record } = {}
	for _, report in reports do
		for _, record in report.records do
			table.insert(all, record)
		end
	end
	table.sort(all, function(a, b)
		return a.initTime > b.initTime
	end)

	const result = {}
	for index = 1, math.min(limit, #all) do
		result[index] = all[index]
	end
	return result
end

const function snapshotStats(): { [string]: Network.Stat }
	const copy = {}
	for name, stat in Network.GetStats() do
		copy[name] = table.clone(stat)
	end
	return copy
end

const function ratesBetween(previous: { [string]: Network.Stat }, current: { [string]: Network.Stat }, elapsed: number): { Rate }
	const rates: { Rate } = {}
	for name, stat in current do
		const before = previous[name] or { sent = 0, sentBytes = 0, received = 0, receivedBytes = 0, dropped = 0 }
		table.insert(rates, {
			name = name,
			sent = (stat.sent - before.sent) / elapsed,
			sentBytes = (stat.sentBytes - before.sentBytes) / elapsed,
			received = (stat.received - before.received) / elapsed,
			receivedBytes = (stat.receivedBytes - before.receivedBytes) / elapsed,
		})
	end
	table.sort(rates, function(a, b)
		return a.sentBytes + a.receivedBytes > b.sentBytes + b.receivedBytes
	end)
	return rates
end

function Debug.Report()
	const lines = { "2X debug report" }

	for _, report in reports do
		table.insert(lines, string.format("  %s: %d modules in %.3fs", report.label, #report.records, report.totalTime))
	end

	for _, record in slowestModules(SLOWEST_MODULES) do
		table.insert(lines, string.format("  %-24s %.4fs %s", record.name, record.initTime, record.status))
	end

	for name, stat in Network.GetStats() do
		table.insert(lines, string.format(
			"  %-24s out %d (%dB) in %d (%dB) dropped %d",
			name,
			stat.sent,
			stat.sentBytes,
			stat.received,
			stat.receivedBytes,
			stat.dropped
		))
	end

	table.insert(lines, string.format("  violations: %d", Network.GetViolationCount()))
	logger:Info(table.concat(lines, "\n"))
end

const function formatBytes(bytesPerSecond: number): string
	if bytesPerSecond >= 1024 then
		return string.format("%.1fKB", bytesPerSecond / 1024)
	end
	return string.format("%dB", math.round(bytesPerSecond))
end

const function buildOverlay(player: Player): (ScreenGui, TextLabel)
	const gui = Instance.new("ScreenGui")
	gui.Name = "2XDebug"
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 10000
	gui.IgnoreGuiInset = true
	gui.Enabled = false

	const label = Instance.new("TextLabel")
	label.Name = "Stats"
	label.AutomaticSize = Enum.AutomaticSize.XY
	label.Position = UDim2.fromOffset(8, 8)
	label.BackgroundColor3 = Color3.new(0, 0, 0)
	label.BackgroundTransparency = 0.35
	label.BorderSizePixel = 0
	label.Font = Enum.Font.Code
	label.TextSize = 13
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.Text = ""
	label.Parent = gui

	const padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 6)
	padding.PaddingBottom = UDim.new(0, 6)
	padding.PaddingLeft = UDim.new(0, 8)
	padding.PaddingRight = UDim.new(0, 8)
	padding.Parent = label

	gui.Parent = player:WaitForChild("PlayerGui")
	return gui, label
end

const function overlayText(fps: number, rates: { Rate }): string
	const player = Players.LocalPlayer
	const lines = {
		string.format("2X | %d fps | ping %dms | violations %d", math.round(fps), math.round(player:GetNetworkPing() * 1000), Network.GetViolationCount()),
	}

	for _, report in reports do
		table.insert(lines, string.format("boot %s: %d modules %.3fs", report.label, #report.records, report.totalTime))
	end

	table.insert(lines, string.format("%-22s %14s %14s", "remote /s", "out", "in"))
	for index = 1, math.min(TOP_REMOTES, #rates) do
		const rate = rates[index]
		table.insert(lines, string.format(
			"%-22s %5.1f %8s %5.1f %8s",
			string.sub(rate.name, 1, 22),
			rate.sent,
			formatBytes(rate.sentBytes),
			rate.received,
			formatBytes(rate.receivedBytes)
		))
	end

	const history = Logger.History()
	for index = math.max(1, #history - RECENT_LOGS + 1), #history do
		const entry = history[index]
		table.insert(lines, string.format("[%s] %s: %s", entry.level, entry.scope, string.sub(entry.message, 1, 80)))
	end

	return table.concat(lines, "\n")
end

const function startOverlay()
	const player = Players.LocalPlayer
	const allow = settings.allow
	if not settings.enabled and not (allow and allow(player)) then
		return
	end

	const gui, label = buildOverlay(player)
	const sampling = { frames = 0, elapsed = 0, previous = snapshotStats() }

	UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed or input.KeyCode ~= settings.toggleKey then
			return
		end
		gui.Enabled = not gui.Enabled
	end)

	RunService.RenderStepped:Connect(function(deltaTime: number)
		sampling.frames += 1
		sampling.elapsed += deltaTime
		if sampling.elapsed < REFRESH_INTERVAL then
			return
		end

		const current = snapshotStats()
		if gui.Enabled then
			label.Text = overlayText(sampling.frames / sampling.elapsed, ratesBetween(sampling.previous, current, sampling.elapsed))
		end

		sampling.previous = current
		sampling.frames = 0
		sampling.elapsed = 0
	end)
end

function Debug.Start()
	if RunService:IsClient() then
		task.spawn(startOverlay)
	end
end

return table.freeze(Debug)
