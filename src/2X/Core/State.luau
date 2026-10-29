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
}

const STATE_EVENT = "__2X_State"
const OP_INIT = "init"
const OP_SET = "set"
const OP_DROP = "drop"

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

const function overlaps(a: Path, b: Path): boolean
	for index = 1, math.min(#a, #b) do
		if a[index] ~= b[index] then
			return false
		end
	end
	return true
end

const State = {}

const function createServer()
	const registry: { [string]: any } = {}

	const ServerStateClass = {}
	ServerStateClass.__index = ServerStateClass

	const function visibleTo(self: any, player: Player): boolean
		return self.Owner == nil or self.Public or self.Owner == player
	end

	const function send(self: any, ...: any)
		if self.Owner and not self.Public then
			if Network.IsReady(self.Owner) then
				Network.Fire(STATE_EVENT, self.Owner, ...)
			end
			return
		end
		Network.FireAllReady(STATE_EVENT, ...)
	end

	const function create(name: string, initial: { [any]: any }, owner: Player?, public: boolean): ServerState
		assert(type(name) == "string" and name ~= "", "[2X State] Names must be non-empty strings")
		assert(type(initial) == "table", "[2X State] Initial state must be a table")

		const key = keyFor(name, owner)
		assert(registry[key] == nil, string.format("[2X State] %q already exists", key))

		const self = setmetatable({
			Name = name,
			Key = key,
			Owner = owner,
			Public = public,
			Changed = Signal.new(),
			_value = deepClone(initial),
			_destroyed = false,
		}, ServerStateClass)

		registry[key] = self
		send(self, OP_INIT, key, self._value)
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

		send(self, OP_SET, self.Key, keys, stored)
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

		const previous = self._value
		self._value = deepClone(value)
		send(self, OP_INIT, self.Key, self._value)
		self.Changed:Fire({}, self._value, previous)
	end

	function ServerStateClass.Destroy(self: any)
		if self._destroyed then
			return
		end

		self._destroyed = true
		registry[self.Key] = nil
		send(self, OP_DROP, self.Key)
		self.Changed:Destroy()
	end

	Network.PlayerReady:Connect(function(player: Player)
		for _, state in registry do
			if visibleTo(state, player) then
				Network.Fire(STATE_EVENT, player, OP_INIT, state.Key, state._value)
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

	function State.Global(name: string, initial: { [any]: any }): ServerState
		return create(name, initial, nil, true)
	end

	function State.Player(player: Player, name: string, initial: { [any]: any }, options: PlayerOptions?): ServerState
		assert(typeof(player) == "Instance" and player:IsA("Player"), "[2X State] State.Player expects a Player first on the server")
		return create(name, initial, player, options ~= nil and options.public == true)
	end

	function State.Find(name: string, owner: Player?): ServerState?
		return registry[keyFor(name, owner)]
	end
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
		return self.Changed:Connect(function(changed: Path)
			if overlaps(changed, keys) then
				observer(self:Get(keys))
			end
		end)
	end

	function ReplicaClass.Wait(self: any): any
		if not self.Loaded then
			self._loadedSignal:Wait()
		end
		return self._value
	end

	const function applyInit(key: string, value: any)
		const replica = replicaFor(key) :: any
		const firstLoad = not replica.Loaded
		replica._value = value
		replica.Loaded = true
		replica.Changed:Fire({}, value)
		if firstLoad then
			replica._loadedSignal:Fire()
		end
	end

	const function applySet(key: string, path: any, value: any)
		const replica = replicas[key]
		if not replica or not replica.Loaded or type(path) ~= "table" or #path == 0 then
			return
		end

		const parent = parentOf(replica._value, path, true) :: { [any]: any }
		parent[path[#path]] = value
		replica.Changed:Fire(path, value)
	end

	const function applyDrop(key: string)
		const replica = replicas[key]
		if not replica then
			return
		end
		replica.Loaded = false
		replica._value = nil
		replica.Changed:Fire({}, nil)
	end

	Network.Fired(STATE_EVENT):Connect(function(operation: any, key: any, a: any, b: any)
		if type(key) ~= "string" then
			return
		end

		if operation == OP_INIT then
			applyInit(key, a)
		elseif operation == OP_SET then
			applySet(key, a, b)
		elseif operation == OP_DROP then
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
