--!strict
const RunService = game:GetService("RunService")

const Signal = require(script.Parent.Signal)
const Logger = require(script.Parent.Logger)
const Promise = require(script.Parent.Promise)
const Codec = require(script.Codec)
const Types = require(script.Types)

export type Schema = Codec.Schema
export type DefineOptions = Types.DefineOptions
export type FunctionOptions = Types.FunctionOptions
export type Stat = Types.Stat
export type Config = Types.Config
export type Remote<T> = Types.Remote<T>

const config: Types.Config = {
	defaultRate = 60,
	functionRate = 20,
	maxInboundBytes = 32768,
	maxInboundMessages = 512,
	maxQueuedBytes = 262144,
	unreliableLimit = 900,
	undeclaredWarning = 10,
	strict = true,
}

const context = {
	root = script,
	config = config,
	logger = Logger.new("2X Network"),
	Signal = Signal,
	definitions = {},
	functionOptions = {},
	events = {},
	invokers = {},
	stats = {},
	violations = 0,
	onDefinition = nil,
	flushHooks = {},
} :: Types.Context

const function assertName(name: any)
	assert(type(name) == "string" and name ~= "", "[2X Network] Names must be non-empty strings")
end

function context.definition(name: string): Types.Definition
	assertName(name)
	const existing = context.definitions[name]
	if existing then
		return existing
	end

	const created: Types.Definition = {
		name = name,
		id = nil,
		codec = nil,
		unreliable = false,
		rate = config.defaultRate,
		guard = nil,
		explicit = false,
	}
	context.definitions[name] = created

	const onDefinition = context.onDefinition
	if onDefinition then
		onDefinition(created)
	end
	return created
end

function context.event(name: string): Types.Event
	const existing = context.events[name]
	if existing then
		return existing
	end

	const created = Signal.new()
	context.events[name] = created
	return created
end

function context.invoker(name: string): Types.Invoker
	assertName(name)
	const existing = context.invokers[name]
	if existing then
		return existing
	end

	const created = Signal.newInvoker(name)
	context.invokers[name] = created
	return created
end

function context.stat(name: string): Types.Stat
	const existing = context.stats[name]
	if existing then
		return existing
	end

	const created = { sent = 0, sentBytes = 0, received = 0, receivedBytes = 0, dropped = 0 }
	context.stats[name] = created
	return created
end

const side: Types.SideApi = if RunService:IsServer() then require(script.Server)(context) else require(script.Client)(context)

const Network = {
	Optional = Codec.Optional,
	Map = Codec.Map,
	PlayerReady = side.PlayerReady,
	Violation = side.Violation,
	Fire = side.Fire,
	FireAll = side.FireAll,
	FireAllReady = side.FireAllReady,
	FireExcept = side.FireExcept,
	FireList = side.FireList,
	Fired = side.Fired,
	Invoke = side.Invoke,
	Invoked = side.Invoked,
	IsReady = side.IsReady,
	Open = side.Open,
	MarkReady = side.MarkReady,
}

const RemoteClass = {}
RemoteClass.__index = RemoteClass

function RemoteClass.FireServer(self: any, value: any)
	assert(not RunService:IsServer(), "[2X Network] FireServer is only available on the client")
	Network.Fire(self.Name, value)
end

const function assertServer(method: string)
	assert(RunService:IsServer(), string.format("[2X Network] %s is only available on the server", method))
end

function RemoteClass.FireClient(self: any, player: Player, value: any)
	assertServer("FireClient")
	Network.Fire(self.Name, player, value)
end

function RemoteClass.FireAllClients(self: any, value: any)
	Network.FireAll(self.Name, value)
end

function RemoteClass.FireOtherClients(self: any, excluded: Player, value: any)
	Network.FireExcept(self.Name, excluded, value)
end

function RemoteClass.FireClients(self: any, players: { Player }, value: any)
	Network.FireList(self.Name, players, value)
end

function RemoteClass.OnServer(self: any, handler: (Player, any) -> ()): any
	assertServer("OnServer")
	return Network.Fired(self.Name):Connect(handler)
end

function RemoteClass.OnClient(self: any, handler: (any) -> ()): any
	assert(not RunService:IsServer(), "[2X Network] OnClient is only available on the client")
	return Network.Fired(self.Name):Connect(handler)
end

function Network.Define(name: string, schema: Schema?, options: DefineOptions?): Remote<any>
	const definition = context.definition(name)
	if definition.explicit then
		context.logger:Warn("%q was defined twice; the second definition wins", name)
	end

	definition.explicit = true
	definition.codec = if schema ~= nil then Codec.Compile(schema) else nil
	definition.unreliable = options ~= nil and options.unreliable == true
	definition.rate = if options and options.rate then options.rate else config.defaultRate
	definition.guard = if options then options.guard else nil

	return table.freeze(setmetatable({ Name = name }, RemoteClass)) :: any
end

function Network.DefineFunction(name: string, options: FunctionOptions)
	assertName(name)
	context.functionOptions[name] = options
end

function Network.Guard(name: string, guard: Types.Guard)
	assert(type(guard) == "function", "[2X Network] Guard expects a function")

	const options = context.functionOptions[name] or {}
	options.guard = guard
	context.functionOptions[name] = options

	context.definition(name).guard = guard
end

function Network.InvokeAsync(name: string, ...: any): any
	const args = table.pack(...)
	return Promise.new(function(resolve)
		resolve(Network.Invoke(name, table.unpack(args, 1, args.n)))
	end)
end

function Network.Configure(overrides: { [string]: number | boolean })
	const settings = config :: any
	for key, value in overrides do
		assert(settings[key] ~= nil, "[2X Network] Unknown config key " .. tostring(key))
		assert(type(value) == type(settings[key]), string.format("[2X Network] %s expects a %s", tostring(key), type(settings[key])))
		settings[key] = value
	end
end

-- Server only. Runs synchronously before every reliable send and before each Heartbeat flush.
function Network.BeforeFlush(hook: () -> ())
	table.insert(context.flushHooks, hook)
end

function Network.GetStats(): { [string]: Types.Stat }
	return context.stats
end

function Network.GetViolationCount(): number
	return context.violations
end

return table.freeze(Network)
