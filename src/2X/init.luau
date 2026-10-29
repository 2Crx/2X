--!strict
const Players = game:GetService("Players")
const RunService = game:GetService("RunService")

const Core = script.Core
const Services = require(Core.Services)
const Signal = require(Core.Signal)
const Trove = require(Core.Trove)
const Promise = require(Core.Promise)
const Logger = require(Core.Logger)
const Loader = require(Core.Loader)
const Network = require(Core.Network)
const State = require(Core.State)
const Debug = require(Core.Debug)

export type Remote<T> = Network.Remote<T>
export type ServerState = State.ServerState
export type Replica = State.Replica
export type Signal<T...> = Signal.Signal<T...>
export type Connection = Signal.Connection

const SIDE_ROOT_NAME = "2X"
const CLIENT_ROOT_TIMEOUT = 10

const isClient = RunService:IsClient()
const logger = Logger.new("2X")
const loadedSignal = Signal.new()

const X = {
	Version = "2.0.0",
	Loaded = false,
	IsClient = isClient,
	IsServer = not isClient,
	IsStudio = RunService:IsStudio(),
	LocalPlayer = Players.LocalPlayer,

	Services = Services,
	Signal = Signal,
	Trove = Trove,
	Promise = Promise,
	Logger = Logger,
	Loader = Loader,
	Network = Network,
	State = State,
	Debug = Debug,

	Util = {} :: { [string]: any },
	Shared = {} :: { [string]: any },
	Client = {} :: { [string]: any },
	Server = {} :: { [string]: any },

	OnLoaded = loadedSignal,
}

function X.Load()
	if X.Loaded then
		return
	end
	loadedSignal:Wait()
end

function X.Heartbeat(frames: number?): number
	local elapsed = 0
	for _ = 1, frames or 1 do
		elapsed += RunService.Heartbeat:Wait()
	end
	return elapsed
end

function X.Stepped(frames: number?): number
	local elapsed = 0
	for _ = 1, frames or 1 do
		elapsed += RunService.PreSimulation:Wait()
	end
	return elapsed
end

function X.RenderStepped(frames: number?): number
	assert(isClient, "[2X] RenderStepped is only available on the client")
	local elapsed = 0
	for _ = 1, frames or 1 do
		elapsed += RunService.RenderStepped:Wait()
	end
	return elapsed
end

function X.Get(name: string): any
	return Loader.Get(name)
end

function X.Await(name: string, timeout: number?): any
	return Promise.new(function(resolve, _reject, onCancel)
		if Loader.IsBooted(name) then
			resolve(Loader.Get(name))
			return
		end

		const connection = Loader.Booted:Connect(function(bootedId: string, module: any)
			if Loader.Matches(bootedId, name) then
				resolve(module)
			end
		end)
		onCancel(function()
			connection:Disconnect()
		end)
	end):timeout(timeout or 10, string.format("[2X] Await(%q) timed out", name))
end

const function sideRoot(): Instance?
	if isClient then
		const playerScripts = Players.LocalPlayer:WaitForChild("PlayerScripts", CLIENT_ROOT_TIMEOUT)
		return if playerScripts then playerScripts:WaitForChild(SIDE_ROOT_NAME, CLIENT_ROOT_TIMEOUT) else nil
	end
	return game:GetService("ServerScriptService"):FindFirstChild(SIDE_ROOT_NAME)
end

const function boot()
	const entries: { Loader.Entry } = {}
	Loader.Collect(script.Util, X.Util, entries, "Util")
	Loader.Collect(script.Shared, X.Shared, entries, "Shared")

	const root = sideRoot()
	if root then
		Loader.Collect(root, if isClient then X.Client else X.Server, entries, if isClient then "Client" else "Server")
	else
		logger:Warn("%s.%s was not found; only shared modules were loaded", if isClient then "PlayerScripts" else "ServerScriptService", SIDE_ROOT_NAME)
	end

	Debug.RecordBoot(Loader.Boot(entries, if isClient then "Client" else "Server"))

	X.Loaded = true
	loadedSignal:Fire()

	if isClient then
		Network.MarkReady()
	else
		Network.Open()
	end

	Debug.Start()
end

setmetatable(X, {
	__index = function(_, key: string): any
		return Services[key]
	end,
})

task.defer(boot)

return X
