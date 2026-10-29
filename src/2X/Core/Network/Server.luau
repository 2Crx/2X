--!strict
const Players = game:GetService("Players")
const RunService = game:GetService("RunService")

const Codec = require(script.Parent.Codec)
const RateLimiter = require(script.Parent.RateLimiter)
const Types = require(script.Parent.Types)

type Context = Types.Context
type Definition = Types.Definition

type PendingBatch = { player: Player, buf: any, refs: any, untyped: any }

const VIOLATION_LOG_COOLDOWN = 5
const PENDING_INBOUND_LIMIT = 512

return function(context: Context): Types.SideApi
	const Signal = context.Signal
	const config = context.config
	const logger = context.logger

	const transport = Instance.new("Folder")
	transport.Name = "Transport"

	const reliable = Instance.new("RemoteEvent")
	reliable.Name = "Reliable"
	reliable.Parent = transport

	const unreliable = Instance.new("UnreliableRemoteEvent")
	unreliable.Name = "Unreliable"
	unreliable.Parent = transport

	const request = Instance.new("RemoteFunction")
	request.Name = "Request"
	request.Parent = transport

	const registry = Instance.new("Folder")
	registry.Name = "Registry"
	registry.Parent = transport

	const byId: { [number]: Definition } = {}
	const ready: { [Player]: true } = {}
	const outbound: { [Player]: Codec.Writer } = {}
	const overflowWarned: { [Player]: true } = {}
	const lastViolationLog: { [Player]: number } = {}
	const pendingInbound: { PendingBatch } = {}
	const limiter = RateLimiter.new()
	const scratch = Codec.NewWriter()
	const openSignal = Signal.new()
	const state = { nextId = 0, open = false }

	const api = {
		PlayerReady = Signal.new(),
		Violation = Signal.new(),
	}

	const function declare(definition: Definition)
		if definition.id then
			return
		end

		state.nextId += 1
		assert(state.nextId <= 65535, "[2X Network] More than 65535 events were declared")

		definition.id = state.nextId
		byId[state.nextId] = definition

		const entry = Instance.new("IntValue")
		entry.Name = definition.name
		entry.Value = state.nextId
		entry.Parent = registry
	end

	context.onDefinition = declare
	for _, definition in context.definitions do
		declare(definition)
	end

	const function violation(player: Player, reason: string, name: string?)
		context.violations += 1
		if name then
			context.stat(name).dropped += 1
		end

		api.Violation:Fire(player, reason, name)

		const now = os.clock()
		const last = lastViolationLog[player]
		if last and now - last < VIOLATION_LOG_COOLDOWN then
			return
		end
		lastViolationLog[player] = now
		logger:Warn("Violation from %s: %s%s", player.Name, reason, if name then string.format(" (%s)", name) else "")
	end

	const function writerFor(player: Player): Codec.Writer
		const existing = outbound[player]
		if existing then
			return existing
		end

		const created = Codec.NewWriter()
		outbound[player] = created
		return created
	end

	const function sendUnreliable(definition: Definition, targets: { Player }, ...: any)
		Codec.Reset(scratch)
		Codec.WriteMessage(scratch, definition.id :: number, definition.codec, ...)
		const bytes = scratch.cursor
		if bytes > config.unreliableLimit then
			logger:Warn("%q is %d bytes, above the unreliable limit of %d; it may be dropped", definition.name, bytes, config.unreliableLimit)
		end

		const buf, refs, untyped = Codec.Finish(scratch)
		const stat = context.stat(definition.name)
		for _, player in targets do
			if ready[player] then
				unreliable:FireClient(player, buf, refs, untyped)
				stat.sent += 1
				stat.sentBytes += bytes
			end
		end
	end

	const function enqueue(definition: Definition, player: Player, ...: any)
		const writer = writerFor(player)
		if writer.cursor >= config.maxQueuedBytes then
			context.stat(definition.name).dropped += 1
			if not overflowWarned[player] then
				overflowWarned[player] = true
				logger:Warn("Outbound queue for %s is full; dropping messages until they are ready", player.Name)
			end
			return
		end

		const before = writer.cursor
		Codec.WriteMessage(writer, definition.id :: number, definition.codec, ...)

		const stat = context.stat(definition.name)
		stat.sent += 1
		stat.sentBytes += writer.cursor - before
	end

	const function assertPlayer(player: any)
		assert(typeof(player) == "Instance" and player:IsA("Player"), "[2X Network] Server calls expect a Player as the target")
	end

	const function fireTo(name: string, targets: { Player }, ...: any)
		const definition = context.definition(name)
		if definition.unreliable then
			sendUnreliable(definition, targets, ...)
			return
		end

		for _, player in targets do
			if player.Parent == Players then
				enqueue(definition, player, ...)
			end
		end
	end

	function api.Fire(name: string, player: Player, ...: any)
		assertPlayer(player)
		fireTo(name, { player }, ...)
	end

	function api.FireAll(name: string, ...: any)
		fireTo(name, Players:GetPlayers(), ...)
	end

	function api.FireAllReady(name: string, ...: any)
		const targets = {}
		for player in ready do
			table.insert(targets, player)
		end
		fireTo(name, targets, ...)
	end

	function api.FireExcept(name: string, excluded: Player, ...: any)
		const targets = {}
		for _, player in Players:GetPlayers() do
			if player ~= excluded then
				table.insert(targets, player)
			end
		end
		fireTo(name, targets, ...)
	end

	function api.FireList(name: string, players: { Player }, ...: any)
		for _, player in players do
			assertPlayer(player)
		end
		fireTo(name, players, ...)
	end

	function api.Fired(name: string): Types.Event
		context.definition(name)
		return context.event(name)
	end

	function api.Invoked(name: string): Types.Invoker
		return context.invoker(name)
	end

	function api.IsReady(player: Player): boolean
		return ready[player] == true
	end

	const function passesGuard(guard: ((...any) -> boolean)?, ...: any): boolean
		if not guard then
			return true
		end

		const ok, allowed = pcall(guard, ...)
		if not ok then
			logger:Error("Guard errored: %s", tostring(allowed))
			return false
		end
		return allowed == true
	end

	const function dispatchUntyped(player: Player, definition: Definition, ...: any)
		if not passesGuard(definition.guard, player, ...) then
			violation(player, "rejected by guard", definition.name)
			return
		end

		const event = context.events[definition.name]
		if event then
			event:Fire(player, ...)
		end
	end

	const function readOne(player: Player, reader: Codec.Reader)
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

		if not limiter:Allow(player, id, definition.rate) then
			violation(player, "rate limited", definition.name)
			return
		end

		if definition.codec then
			if not passesGuard(definition.guard, player, value) then
				violation(player, "rejected by guard", definition.name)
				return
			end

			const event = context.events[definition.name]
			if event then
				event:Fire(player, value)
			end
			return
		end

		dispatchUntyped(player, definition, Codec.UnpackArgs(packed))
	end

	const function receive(player: Player, buf: any, refs: any, untyped: any)
		if player.Parent ~= Players then
			return
		end

		if typeof(buf) ~= "buffer" then
			violation(player, "malformed batch")
			return
		end

		if (refs ~= nil and type(refs) ~= "table") or (untyped ~= nil and type(untyped) ~= "table") then
			violation(player, "malformed batch tables")
			return
		end

		const length = buffer.len(buf)
		if length > config.maxInboundBytes then
			violation(player, string.format("batch of %d bytes exceeds the limit", length))
			return
		end

		const reader = Codec.NewReader(buf, refs, untyped)
		local processed = 0
		while reader.cursor < length do
			processed += 1
			if processed > config.maxInboundMessages then
				violation(player, "too many messages in one batch")
				return
			end

			const ok, err = pcall(readOne, player, reader)
			if not ok then
				violation(player, "malformed message: " .. tostring(err))
				return
			end
		end
	end

	const function onInbound(player: Player, buf: any, refs: any, untyped: any)
		if state.open then
			receive(player, buf, refs, untyped)
			return
		end

		if #pendingInbound < PENDING_INBOUND_LIMIT then
			table.insert(pendingInbound, { player = player, buf = buf, refs = refs, untyped = untyped })
		end
	end

	reliable.OnServerEvent:Connect(onInbound)
	unreliable.OnServerEvent:Connect(onInbound)

	const function markReady(player: Player)
		if ready[player] or player.Parent ~= Players then
			return
		end

		ready[player] = true
		overflowWarned[player] = nil
		api.PlayerReady:Fire(player)
	end

	const function handleRequest(player: Player, name: any, ...: any): ...any
		if name == Types.READY then
			markReady(player)
			return true
		end

		if type(name) ~= "string" then
			violation(player, "malformed request")
			return nil
		end

		if not state.open then
			openSignal:Wait()
		end

		const invoker = context.invokers[name]
		if not invoker then
			violation(player, "unknown function", name)
			return nil
		end

		const options = context.functionOptions[name]
		const rate = if options and options.rate then options.rate else config.functionRate
		if not limiter:Allow(player, "fn:" .. name, rate) then
			violation(player, "rate limited", name)
			return nil
		end

		if options and not passesGuard(options.guard, player, ...) then
			violation(player, "rejected by guard", name)
			return nil
		end

		const stat = context.stat(name)
		stat.received += 1

		const results = table.pack(pcall(invoker.Invoke, invoker, player, ...))
		if not results[1] then
			logger:Error("Invoked(%q) handler failed: %s", name, tostring(results[2]))
			return nil
		end
		return table.unpack(results, 2, results.n)
	end

	request.OnServerInvoke = handleRequest

	function api.Invoke(name: string, player: Player, ...: any): ...any
		assertPlayer(player)
		if not ready[player] then
			return nil
		end

		const thread = coroutine.running()
		const call = { finished = false }

		task.spawn(function(...)
			const results = table.pack(pcall(request.InvokeClient, request, player, name, ...))
			if call.finished then
				return
			end
			call.finished = true
			task.spawn(thread, results)
		end, ...)

		task.delay(config.invokeTimeout, function()
			if call.finished then
				return
			end
			call.finished = true
			task.spawn(thread, nil)
		end)

		context.stat(name).sent += 1

		const results = coroutine.yield()
		if not results then
			logger:Warn("Invoke(%q) to %s timed out after %.1fs", name, player.Name, config.invokeTimeout)
			return nil
		end
		if not results[1] then
			logger:Warn("Invoke(%q) to %s failed: %s", name, player.Name, tostring(results[2]))
			return nil
		end
		return table.unpack(results, 2, results.n)
	end

	function api.Open()
		if state.open then
			return
		end

		state.open = true
		const queued = table.clone(pendingInbound)
		table.clear(pendingInbound)
		for _, batch in queued do
			receive(batch.player, batch.buf, batch.refs, batch.untyped)
		end
		openSignal:Fire()
	end

	function api.MarkReady() end

	RunService.Heartbeat:Connect(function()
		for player, writer in outbound do
			if writer.count > 0 and ready[player] then
				reliable:FireClient(player, Codec.Finish(writer))
				Codec.Reset(writer)
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		ready[player] = nil
		outbound[player] = nil
		overflowWarned[player] = nil
		lastViolationLog[player] = nil
		limiter:Remove(player)
	end)

	transport.Parent = context.root

	return api :: any
end
