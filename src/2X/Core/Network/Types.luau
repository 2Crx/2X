--!strict
const Signal = require(script.Parent.Parent.Signal)
const Logger = require(script.Parent.Parent.Logger)
const Codec = require(script.Parent.Codec)

export type Event = Signal.Signal<...any>
export type Invoker = Signal.Invoker

export type Guard = (...any) -> boolean

export type DefineOptions = {
	unreliable: boolean?,
	rate: number?,
	guard: Guard?,
}

export type FunctionOptions = {
	rate: number?,
	guard: Guard?,
}

export type Definition = {
	name: string,
	id: number?,
	codec: Codec.Codec?,
	unreliable: boolean,
	rate: number,
	guard: Guard?,
	explicit: boolean,
}

export type Stat = {
	sent: number,
	sentBytes: number,
	received: number,
	receivedBytes: number,
	dropped: number,
}

export type Config = {
	defaultRate: number,
	functionRate: number,
	maxInboundBytes: number,
	maxInboundMessages: number,
	maxQueuedBytes: number,
	unreliableLimit: number,
	undeclaredWarning: number,
	strict: boolean,
}

export type Context = {
	root: Instance,
	config: Config,
	logger: Logger.Logger,
	Signal: typeof(Signal),
	definitions: { [string]: Definition },
	functionOptions: { [string]: FunctionOptions },
	events: { [string]: Event },
	invokers: { [string]: Invoker },
	stats: { [string]: Stat },
	violations: number,
	onDefinition: ((definition: Definition) -> ())?,
	flushHooks: { () -> () },
	definition: (name: string) -> Definition,
	event: (name: string) -> Event,
	invoker: (name: string) -> Invoker,
	stat: (name: string) -> Stat,
}

export type SideApi = {
	PlayerReady: Signal.Signal<Player>,
	Violation: Signal.Signal<Player, string, string?>,
	Fire: (name: string, ...any) -> (),
	FireAll: (name: string, ...any) -> (),
	FireAllReady: (name: string, ...any) -> (),
	FireExcept: (name: string, excluded: Player, ...any) -> (),
	FireList: (name: string, players: { Player }, ...any) -> (),
	Fired: (name: string) -> Event,
	Invoke: (name: string, ...any) -> ...any,
	Invoked: (name: string) -> Invoker,
	IsReady: (player: Player) -> boolean,
	Open: () -> (),
	MarkReady: () -> (),
}

export type Remote<T> = {
	Name: string,
	FireServer: (self: Remote<T>, value: T) -> (),
	FireClient: (self: Remote<T>, player: Player, value: T) -> (),
	FireAllClients: (self: Remote<T>, value: T) -> (),
	FireOtherClients: (self: Remote<T>, excluded: Player, value: T) -> (),
	FireClients: (self: Remote<T>, players: { Player }, value: T) -> (),
	OnServer: (self: Remote<T>, handler: (player: Player, value: T) -> ()) -> Signal.Connection,
	OnClient: (self: Remote<T>, handler: (value: T) -> ()) -> Signal.Connection,
}

return {
	READY = "__2X_Ready",
}
