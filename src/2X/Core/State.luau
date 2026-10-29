--!strict
const Players = game:GetService("Players")
const RunService = game:GetService("RunService")

const Signal = require(script.Parent.Signal)
const Network = require(script.Parent.Network)

export type Path = { string | number }
export type PathInput = Path | string | number | nil

export type ServerState = {
	Name: string,
	Key: string,
	Owner: Player?,
	Public: boolean,
	Changed: Signal.Signal<Path, any, any>,
	Get: (self: ServerState, path: PathInput?) -> any,
	Set: (self: ServerState, path: PathInput, value: any) -> (),
	Update: (self: ServerState, path: PathInput, transform: (any) -> any) -> (),
	Increment: (self: ServerState, path: PathInput, delta: number?) -> number,
	Replace: (self: ServerState, value: { [any]: any }) -> (),
	Destroy: (self: ServerState) -> (),
}

export type Replica = {
	Key: string,
	Loaded: boolean,
	Changed: Signal.Signal<Path, any>,
	Get: (self: Replica, path: PathInput?) -> any,
	Observe: (self: Replica, observer: (value: any) -> ()) -> Signal.Connection,
	ObservePath: (self: Replica, path: PathInput, observer: (value: any) -> ()) -> Signal.Connection,
	Wait: (self: Replica) -> any,
}

export type PlayerOptions = {
	public: boolean?,
	data: { [any]: any }?,
}

export type GlobalOptions = {
	data: { [any]: any }?,
}

const STATE_EVENT = "__2X_State"
const OP_INIT = 1
const OP_PATCH = 2
const OP_DROP = 3

-- data goes through as a reference: changes made after a send are always followed by a patch
Network.Define(STATE_EVENT, { op = "u8", key = "string", data = "any" }, { rate = 0 })

const isServer = RunService:IsServer()

const function normalizePath(input: PathInput?): Path
	if input == nil then
		return {}
	end

	const kind = type(input)
	if kind == "string" or kind == "number" then
		return { input :: any }
	end

	assert(kind == "table", "[2X State] Paths are a key or an array of keys")
	return input :: Path
end

const function getAt(root: any, path: Path): any
	local node = root
	for _, key in path do
		if type(node) ~= "table" then
			return nil
		end
		node = node[key]
	end
	return node
end

const function deepClone(value: any): any
	if type(value) ~= "table" then
		return value
	end

	const copy = {}
	for key, item in value do
		copy[key] = deepClone(item)
	end
	return copy
end

const function reconcile(target: { [any]: any }, defaults: { [any]: any })
	for key, value in defaults do
		if target[key] == nil then
			target[key] = deepClone(value)
		elseif type(target[key]) == "table" and type(value) == "table" then
			reconcile(target[key], value)
		end
	end
end

const function parentOf(root: { [any]: any }, path: Path, create: boolean): { [any]: any }?
	local node = root
	for index = 1, #path - 1 do
		const key = path[index]
		local child = node[key]
		if type(child) ~= "table" then
			if not create then
				return nil
			end
			child = {}
			node[key] = child
		end
		node = child
	end
	return node
end

const function keyFor(name: string, owner: Player?): string
	if owner then
		return tostring(owner.UserId) .. ":" .. name
	end
	return name
end

-- true when a is b or an ancestor of b
const function isPrefix(a: Path, b: Path): boolean
	if #a > #b then
		return false
	end
	for index = 1, #a do
		if a[index] ~= b[index] then
			return false
		end
	end
	return true
end

const State = {}

const function createServer()
	const registry: { [string]: any } = {}
	const dirtyStates: { [any]: true } = {}

	const ServerStateClass = {}
	ServerStateClass.__index = ServerStateClass

	const function visibleTo(self: any, player: Player): boolean
		return self.Owner == nil or self.Public or self.Owner == player
	end

	const function send(self: any, op: number, data: any)
		const message = { op = op, key = self.Key, data = data }
		if self.Owner and not self.Public then
			if Network.IsReady(self.Owner) then
				Network.Fire(STATE_EVENT, self.Owner, message)
			end
			return
		end
		Network.FireAllReady(STATE_EVENT, message)
	end

	-- Changes are coalesced per frame: a path is dropped when an ancestor is already dirty.
	const function markDirty(self: any, keys: Path)
		if self._needsInit then
			return
		end

		local dirty = self._dirty
		if not dirty then
			dirty = {}
			self._dirty = dirty
			dirtyStates[self] = true
		end

		for index = #dirty, 1, -1 do
			const existing = dirty[index]
			if isPrefix(existing, keys) then
				return
			end
			if isPrefix(keys, existing) then
				table.remove(dirty, index)
			end
		end
		table.insert(dirty, table.clone(keys))
	end

	const function markInit(self: any)
		self._needsInit = true
		self._dirty = nil
		dirtyStates[self] = true
	end

	Network.BeforeFlush(function()
		if next(dirtyStates) == nil then
			return
		end

		for state in dirtyStates do
			if state._needsInit then
				send(state, OP_INIT, state._value)
			else
				const changes = table.create(#state._dirty)
				for index, path in state._dirty do
					changes[index] = { path, getAt(state._value, path) }
				end
				send(state, OP_PATCH, changes)
			end
			state._needsInit = false
			state._dirty = nil
		end
		table.clear(dirtyStates)
	end)

	const function create(name: string, initial: { [any]: any }, owner: Player?, public: boolean, data: { [any]: any }?): ServerState
		assert(type(name) == "string" and name ~= "", "[2X State] Names must be non-empty strings")
		assert(type(initial) == "table", "[2X State] Initial state must be a table")

		const key = keyFor(name, owner)
		assert(registry[key] == nil, string.format("[2X State] %q already exists", key))
		assert(data == nil or type(data) == "table", "[2X State] options.data must be a table")

		if data then
			reconcile(data, initial)
		end

		const self = setmetatable({
			Name = name,
			Key = key,
			Owner = owner,
			Public = public,
			Changed = Signal.new(),
			_value = if data then data else deepClone(initial),
			_destroyed = false,
			_bound = data ~= nil,
			_needsInit = false,
			_dirty = nil,
		}, ServerStateClass)

		registry[key] = self
		markInit(self)
		return self :: any
	end

	function ServerStateClass.Get(self: any, path: PathInput?): any
		return getAt(self._value, normalizePath(path))
	end

	function ServerStateClass.Set(self: any, path: PathInput, value: any)
		assert(not self._destroyed, "[2X State] Cannot Set on a destroyed state")

		const keys = normalizePath(path)
		if #keys == 0 then
			self:Replace(value)
			return
		end

		const parent = parentOf(self._value, keys, true) :: { [any]: any }
		const leaf = keys[#keys]
		const previous = parent[leaf]
		if previous == value and type(value) ~= "table" then
			return
		end

		const stored = deepClone(value)
		parent[leaf] = stored

		markDirty(self, keys)
		self.Changed:Fire(table.clone(keys), stored, previous)
	end

	function ServerStateClass.Update(self: any, path: PathInput, transform: (any) -> any)
		self:Set(path, transform(deepClone(self:Get(path))))
	end

	function ServerStateClass.Increment(self: any, path: PathInput, delta: number?): number
		const current = self:Get(path)
		assert(current == nil or type(current) == "number", "[2X State] Increment expects a number at that path")
		const nextValue = (current or 0) + (delta or 1)
		self:Set(path, nextValue)
		return nextValue
	end

	function ServerStateClass.Replace(self: any, value: { [any]: any })
		assert(not self._destroyed, "[2X State] Cannot Replace on a destroyed state")
		assert(type(value) == "table", "[2X State] Replace expects a table")

		local previous = self._value
		if self._bound then
			-- in place, so a table passed as options.data stays the one being saved
			previous = if Signal.HasConnections(self.Changed) then deepClone(self._value) else nil
			const incoming = deepClone(value)
			table.clear(self._value)
			for key, item in incoming do
				self._value[key] = item
			end
		else
			self._value = deepClone(value)
		end

		markInit(self)
		self.Changed:Fire({}, self._value, previous)
	end

	function ServerStateClass.Destroy(self: any)
		if self._destroyed then
			return
		end

		self._destroyed = true
		registry[self.Key] = nil
		dirtyStates[self] = nil
		send(self, OP_DROP, nil)
		self.Changed:Destroy()
	end

	Network.PlayerReady:Connect(function(player: Player)
		for _, state in registry do
			if visibleTo(state, player) then
				Network.Fire(STATE_EVENT, player, { op = OP_INIT, key = state.Key, data = state._value })
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		const owned = {}
		for _, state in registry do
			if state.Owner == player then
				table.insert(owned, state)
			end
		end
		for _, state in owned do
			state:Destroy()
		end
	end)

	function State.Global(name: string, initial: { [any]: any }, options: GlobalOptions?): ServerState
		return create(name, initial, nil, true, if options then options.data else nil)
	end

	function State.Player(player: Player, name: string, initial: { [any]: any }, options: PlayerOptions?): ServerState
		assert(typeof(player) == "Instance" and player:IsA("Player"), "[2X State] State.Player expects a Player first on the server")
		return create(name, initial, player, options ~= nil and options.public == true, if options then options.data else nil)
	end

	function State.Find(name: string, owner: Player?): ServerState?
		return registry[keyFor(name, owner)]
	end
end

type ObserverNode = {
	signal: Signal.Signal<()>?,
	children: { [any]: ObserverNode },
	parent: ObserverNode?,
	key: any,
}

const function newNode(parent: ObserverNode?, key: any): ObserverNode
	return { signal = nil, children = {}, parent = parent, key = key }
end

-- Removes nodes that no longer have observers or children, walking up toward the root.
const function prune(node: ObserverNode)
	local current: ObserverNode? = node
	while current do
		const signal = current.signal
		if signal and Signal.HasConnections(signal :: any) then
			return
		end
		current.signal = nil

		const parent = current.parent
		if not parent or next(current.children) ~= nil or parent.children[current.key] ~= current then
			return
		end
		parent.children[current.key] = nil
		current = parent
	end
end

-- Collects the observers affected by a change at path: its ancestors, itself and its subtree.
const function collectAffected(root: ObserverNode, path: Path, into: { [any]: true })
	local node: ObserverNode? = root
	for _, key in path do
		const current = node :: ObserverNode
		if current.signal then
			into[current.signal] = true
		end
		node = current.children[key]
		if not node then
			return
		end
	end

	const function subtree(current: ObserverNode)
		if current.signal then
			into[current.signal] = true
		end
		for _, child in current.children do
			subtree(child)
		end
	end
	subtree(node :: ObserverNode)
end

const function createClient()
	const replicas: { [string]: any } = {}

	const ReplicaClass = {}
	ReplicaClass.__index = ReplicaClass

	const function replicaFor(key: string): Replica
		const existing = replicas[key]
		if existing then
			return existing
		end

		const created = setmetatable({
			Key = key,
			Loaded = false,
			Changed = Signal.new(),
			_loadedSignal = Signal.new(),
			_observers = newNode(nil, nil),
			_value = nil,
		}, ReplicaClass)
		replicas[key] = created
		return created :: any
	end

	function ReplicaClass.Get(self: any, path: PathInput?): any
		return getAt(self._value, normalizePath(path))
	end

	function ReplicaClass.Observe(self: any, observer: (any) -> ()): Signal.Connection
		if self.Loaded then
			task.spawn(observer, self._value)
		end
		return self.Changed:Connect(function()
			observer(self._value)
		end)
	end

	function ReplicaClass.ObservePath(self: any, path: PathInput, observer: (any) -> ()): Signal.Connection
		const keys = table.clone(normalizePath(path))
		if self.Loaded then
			task.spawn(observer, self:Get(keys))
		end

		local node: ObserverNode = self._observers
		for _, key in keys do
			local child = node.children[key]
			if not child then
				child = newNode(node, key)
				node.children[key] = child
			end
			node = child
		end

		local signal = node.signal
		if not signal then
			signal = Signal.new()
			node.signal = signal
		end
		const connection = (signal :: any):Connect(function()
			observer(self:Get(keys))
		end)

		const handle = { Connected = true }
		function handle.Disconnect()
			if not handle.Connected then
				return
			end
			handle.Connected = false
			connection:Disconnect()
			prune(node)
		end
		handle.Destroy = handle.Disconnect
		return handle :: any
	end

	function ReplicaClass.Wait(self: any): any
		if not self.Loaded then
			self._loadedSignal:Wait()
		end
		return self._value
	end

	const function notify(replica: any, paths: { Path })
		const affected: { [any]: true } = {}
		for _, path in paths do
			collectAffected(replica._observers, path, affected)
		end
		for signal in affected do
			signal:Fire()
		end
	end

	const ROOT: { Path } = { {} }

	const function applyInit(key: string, value: any)
		if type(value) ~= "table" then
			return
		end

		const replica = replicaFor(key) :: any
		const firstLoad = not replica.Loaded
		replica._value = value
		replica.Loaded = true
		replica.Changed:Fire({}, value)
		notify(replica, ROOT)
		if firstLoad then
			replica._loadedSignal:Fire()
		end
	end

	const function applyPatch(key: string, changes: any)
		const replica = replicas[key]
		if not replica or not replica.Loaded or type(changes) ~= "table" then
			return
		end

		const paths: { Path } = {}
		for _, change in changes do
			const path = if type(change) == "table" then change[1] else nil
			if type(path) == "table" and #path > 0 then
				const value = change[2]
				const parent = parentOf(replica._value, path, true) :: { [any]: any }
				parent[path[#path]] = value
				table.insert(paths, path)
				replica.Changed:Fire(path, value)
			end
		end
		notify(replica, paths)
	end

	const function applyDrop(key: string)
		const replica = replicas[key]
		if not replica then
			return
		end
		replica.Loaded = false
		replica._value = nil
		replica.Changed:Fire({}, nil)
		notify(replica, ROOT)
	end

	Network.Fired(STATE_EVENT):Connect(function(message: any)
		const key = message.key
		if message.op == OP_INIT then
			applyInit(key, message.data)
		elseif message.op == OP_PATCH then
			applyPatch(key, message.data)
		elseif message.op == OP_DROP then
			applyDrop(key)
		end
	end)

	function State.Global(name: string): Replica
		return replicaFor(keyFor(name, nil))
	end

	function State.Player(name: string, player: Player?): Replica
		return replicaFor(keyFor(name, player or Players.LocalPlayer))
	end

	function State.Find(name: string, owner: Player?): Replica?
		return replicas[keyFor(name, owner)]
	end
end

if isServer then
	createServer()
else
	createClient()
end

return State :: any
