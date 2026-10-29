--!strict
const Players = game:GetService("Players")
const RunService = game:GetService("RunService")

const Codec = require(script.Parent.Codec)
const Types = require(script.Parent.Types)

type Context = Types.Context
type Definition = Types.Definition

const FLUSH_THRESHOLD = 0.75

return function(context: Context): Types.SideApi
	const Signal = context.Signal
	const config = context.config
	const logger = context.logger

	const transport = context.root:WaitForChild("Transport")
	const reliable = transport:WaitForChild("Reliable") :: RemoteEvent
	const unreliable = transport:WaitForChild("Unreliable") :: UnreliableRemoteEvent
	const request = transport:WaitForChild("Request") :: RemoteFunction
	const registry = transport:WaitForChild("Registry") :: Folder

	const byId: { [number]: Definition } = {}
	const pending: { [string]: { { n: number, [number]: any } } } = {}
	const writer = Codec.NewWriter()
	const scratch = Codec.NewWriter()

	const api = {
		PlayerReady = Signal.new(),
		Violation = Signal.new(),
	}

	const function flush()
		if writer.count == 0 then
			return
		end
		reliable:FireServer(Codec.Finish(writer))
		Codec.Reset(writer)
	end

	const function send(definition: Definition, ...: any)
		const stat = context.stat(definition.name)

		if definition.unreliable then
			Codec.Reset(scratch)
			Codec.WriteMessage(scratch, definition.id :: number, definition.codec, ...)
			stat.sent += 1
			stat.sentBytes += scratch.cursor
			unreliable:FireServer(Codec.Finish(scratch))
			return
		end

		const before = writer.cursor
		Codec.WriteMessage(writer, definition.id :: number, definition.codec, ...)
		stat.sent += 1
		stat.sentBytes += writer.cursor - before

		if writer.cursor >= config.maxInboundBytes * FLUSH_THRESHOLD or writer.count >= config.maxInboundMessages then
			flush()
		end
	end

	const function flushPending(definition: Definition)
		const queued = pending[definition.name]
		if not queued then
			return
		end

		pending[definition.name] = nil
		for _, args in queued do
			const ok, err = pcall(send, definition, table.unpack(args, 1, args.n))
			if not ok then
				logger:Error("Queued Fire(%q) failed: %s", definition.name, tostring(err))
			end
		end
	end

	const function register(child: Instance)
		if not child:IsA("IntValue") then
			return
		end

		const definition = context.definition(child.Name)
		definition.id = child.Value
		byId[child.Value] = definition
		flushPending(definition)
	end

	registry.ChildAdded:Connect(register)
	for _, child in registry:GetChildren() do
		register(child)
	end

	const function queueUntilDeclared(name: string, ...: any)
		local queued = pending[name]
		if not queued then
			queued = {}
			pending[name] = queued

			task.delay(config.undeclaredWarning, function()
				if pending[name] then
					logger:Warn("Fire(%q) is waiting for the server to declare it; call Network.Fired or Network.Define on the server", name)
				end
			end)
		end
		table.insert(queued, table.pack(...))
	end

	function api.Fire(name: string, ...: any)
		const definition = context.definition(name)
		if definition.id == nil then
			queueUntilDeclared(name, ...)
			return
		end
		send(definition, ...)
	end

	const function serverOnly(): never
		error("[2X Network] This call is only available on the server", 3)
	end

	api.FireAll = serverOnly :: any
	api.FireAllReady = serverOnly :: any
	api.FireExcept = serverOnly :: any
	api.FireList = serverOnly :: any
	api.Open = serverOnly :: any

	function api.Fired(name: string): Types.Event
		context.definition(name)
		return context.event(name)
	end

	function api.Invoked(name: string): Types.Invoker
		return context.invoker(name)
	end

	function api.Invoke(name: string, ...: any): ...any
		context.stat(name).sent += 1
		return request:InvokeServer(name, ...)
	end

	function api.IsReady(player: Player): boolean
		return player == Players.LocalPlayer
	end

	function api.MarkReady()
		task.spawn(function()
			flush()
			request:InvokeServer(Types.READY)
		end)
	end

	const function readOne(reader: Codec.Reader)
		const start = reader.cursor
		const id, flag = Codec.ReadHeader(reader)
		const definition = byId[id]
		if not definition then
			error("unknown message id " .. tostring(id), 0)
		end

		const value, packed = Codec.ReadBody(reader, definition.codec, flag)

		const stat = context.stat(definition.name)
		stat.received += 1
		stat.receivedBytes += reader.cursor - start

		const event = context.events[definition.name]
		if not event then
			return
		end

		if definition.codec then
			event:Fire(value)
		else
			event:Fire(Codec.UnpackArgs(packed))
		end
	end

	const function receive(buf: buffer, refs: { any }?, untyped: { any }?)
		const reader = Codec.NewReader(buf, refs, untyped)
		const length = buffer.len(buf)
		while reader.cursor < length do
			const ok, err = pcall(readOne, reader)
			if not ok then
				logger:Error("Dropped the rest of a batch from the server: %s", tostring(err))
				return
			end
		end
	end

	reliable.OnClientEvent:Connect(receive)
	unreliable.OnClientEvent:Connect(receive)

	request.OnClientInvoke = function(name: string, ...: any): ...any
		const invoker = context.invokers[name]
		if not invoker then
			return nil
		end
		return invoker:Invoke(...)
	end

	RunService.Heartbeat:Connect(flush)

	return api :: any
end
