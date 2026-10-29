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

const ConnectionClass = {}
ConnectionClass.__index = ConnectionClass

function ConnectionClass.Disconnect(self: any)
	if not self.Connected then
		return
	end

	self.Connected = false

	const handlers = self._signal._handlers
	const index = table.find(handlers, self)
	if index then
		table.remove(handlers, index)
	end
end

ConnectionClass.Destroy = ConnectionClass.Disconnect

const SignalClass = {}
SignalClass.__index = SignalClass

const function newSignal(): Signal<...any>
	return setmetatable({ _handlers = {} }, SignalClass) :: any
end

function SignalClass.Connect(self: any, handler: (...any) -> ()): Connection
	assert(type(handler) == "function", "[2X Signal] Connect expects a function")

	const connection = setmetatable({
		Connected = true,
		_signal = self,
		_handler = handler,
	}, ConnectionClass)

	table.insert(self._handlers, connection)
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
	const handlers = self._handlers
	if #handlers == 0 then
		return
	end

	for _, connection in table.clone(handlers) do
		if connection.Connected then
			task.spawn(connection._handler, ...)
		end
	end
end

function SignalClass.DisconnectAll(self: any)
	for _, connection in self._handlers do
		connection.Connected = false
	end
	table.clear(self._handlers)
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
