--!strict
export type Connection = {
	Connected: boolean,
	Disconnect: (self: Connection) -> (),
	Destroy: (self: Connection) -> (),
}

export type Signal<T...> = {
	Connect: (self: Signal<T...>, handler: (T...) -> ()) -> Connection,
	Once: (self: Signal<T...>, handler: (T...) -> ()) -> Connection,
	Wait: (self: Signal<T...>) -> T...,
	Fire: (self: Signal<T...>, T...) -> (),
	DisconnectAll: (self: Signal<T...>) -> (),
	Destroy: (self: Signal<T...>) -> (),
}

export type Invoker = {
	OnInvoke: ((...any) -> ...any)?,
	Invoke: (self: Invoker, ...any) -> ...any,
	Destroy: (self: Invoker) -> (),
}

const INVOKE_WAIT_WARNING = 5

-- Handlers run on a reused thread; a new one is only made while the previous handler is still yielding.
local freeRunner: thread? = nil

const function runHandler(handler: (...any) -> (), ...: any)
	const runner = freeRunner
	freeRunner = nil
	handler(...)
	freeRunner = runner
end

const function runnerLoop(...: any)
	runHandler(...)
	while true do
		runHandler(coroutine.yield())
	end
end

-- Connections are numbered in connect order, so a Fire can skip ones connected while it runs.
local nextConnectionId = 0

const ConnectionClass = {}
ConnectionClass.__index = ConnectionClass

function ConnectionClass.Disconnect(self: any)
	if not self.Connected then
		return
	end

	self.Connected = false

	-- unlinked nodes keep _next so a Fire that is walking past them can continue
	const signal = self._signal
	if signal._head == self then
		signal._head = self._next
		if signal._tail == self then
			signal._tail = nil
		end
		return
	end

	local previous = signal._head
	while previous and previous._next ~= self do
		previous = previous._next
	end
	if previous then
		previous._next = self._next
		if signal._tail == self then
			signal._tail = previous
		end
	end
end

ConnectionClass.Destroy = ConnectionClass.Disconnect

const SignalClass = {}
SignalClass.__index = SignalClass

const function newSignal(): Signal<...any>
	return setmetatable({ _head = nil, _tail = nil }, SignalClass) :: any
end

function SignalClass.Connect(self: any, handler: (...any) -> ()): Connection
	assert(type(handler) == "function", "[2X Signal] Connect expects a function")

	nextConnectionId += 1
	const connection = setmetatable({
		Connected = true,
		_signal = self,
		_handler = handler,
		_id = nextConnectionId,
		_next = nil,
	}, ConnectionClass)

	const tail = self._tail
	if tail then
		tail._next = connection
	else
		self._head = connection
	end
	self._tail = connection
	return connection :: any
end

function SignalClass.Once(self: any, handler: (...any) -> ()): Connection
	local connection: Connection
	connection = self:Connect(function(...)
		connection:Disconnect()
		handler(...)
	end)
	return connection
end

function SignalClass.Wait(self: any): ...any
	const thread = coroutine.running()
	self:Once(function(...)
		task.spawn(thread, ...)
	end)
	return coroutine.yield()
end

function SignalClass.Fire(self: any, ...: any)
	const limit = nextConnectionId
	local connection = self._head
	while connection and connection._id <= limit do
		if connection.Connected then
			if not freeRunner then
				freeRunner = coroutine.create(runnerLoop)
			end
			task.spawn(freeRunner :: thread, connection._handler, ...)
		end
		connection = connection._next
	end
end

function SignalClass.DisconnectAll(self: any)
	local connection = self._head
	while connection do
		connection.Connected = false
		connection = connection._next
	end
	self._head = nil
	self._tail = nil
end

SignalClass.Destroy = SignalClass.DisconnectAll

const InvokerClass = {}

function InvokerClass.Invoke(self: any, ...: any): ...any
	local callback = rawget(self, "_callback")

	if not callback then
		const thread = coroutine.running()
		table.insert(rawget(self, "_waiting"), thread)

		const warning = task.delay(INVOKE_WAIT_WARNING, function()
			warn(string.format("[2X Signal] Invoke on %q is still waiting for an OnInvoke handler", rawget(self, "_name")))
		end)

		coroutine.yield()
		task.cancel(warning)
		callback = rawget(self, "_callback")
	end

	return callback(...)
end

function InvokerClass.Destroy(self: any)
	rawset(self, "_callback", nil)
	table.clear(rawget(self, "_waiting"))
end

const invokerMetatable = {
	__index = function(self: any, key: string): any
		if key == "OnInvoke" then
			return rawget(self, "_callback")
		end
		return (InvokerClass :: any)[key]
	end,
	__newindex = function(self: any, key: string, value: any)
		assert(key == "OnInvoke", "[2X Signal] Only OnInvoke can be assigned on an Invoker")
		assert(value == nil or type(value) == "function", "[2X Signal] OnInvoke must be a function")

		rawset(self, "_callback", value)
		if value == nil then
			return
		end

		const waiting = rawget(self, "_waiting")
		const resumed = table.clone(waiting)
		table.clear(waiting)
		for _, thread in resumed do
			task.spawn(thread)
		end
	end,
}

const function newInvoker(name: string?): Invoker
	return setmetatable({ _callback = nil, _waiting = {}, _name = name or "anonymous" }, invokerMetatable) :: any
end

const events: { [string]: Signal<...any> } = {}
const invokers: { [string]: Invoker } = {}

const function assertName(name: any)
	assert(type(name) == "string" and name ~= "", "[2X Signal] Signal names must be non-empty strings")
end

const function getEvent(name: string): Signal<...any>
	assertName(name)
	const existing = events[name]
	if existing then
		return existing
	end

	const created = newSignal()
	events[name] = created
	return created
end

const function getInvoker(name: string): Invoker
	assertName(name)
	const existing = invokers[name]
	if existing then
		return existing
	end

	const created = newInvoker(name)
	invokers[name] = created
	return created
end

const Signal = {
	new = newSignal,
	newInvoker = newInvoker,
}

function Signal.HasConnections(signal: Signal<...any>): boolean
	return (signal :: any)._head ~= nil
end

function Signal.Fire(name: string, ...: any)
	getEvent(name):Fire(...)
end

function Signal.Fired(name: string): Signal<...any>
	return getEvent(name)
end

function Signal.Invoke(name: string, ...: any): ...any
	return getInvoker(name):Invoke(...)
end

function Signal.Invoked(name: string): Invoker
	return getInvoker(name)
end

Signal.Get = Signal.Fired

return table.freeze(Signal)
