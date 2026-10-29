--!strict
const Signal = require(script.Parent.Signal)
const Logger = require(script.Parent.Logger)

export type Entry = {
	name: string,
	id: string,
	path: string,
	module: any,
}

export type Record = {
	name: string,
	path: string,
	initTime: number,
	status: "Started" | "Failed" | "Skipped",
	reason: string?,
}

export type Report = {
	label: string,
	totalTime: number,
	records: { Record },
}

type VisitState = { [string]: "Visiting" | "Done" }

const SLOW_INIT_WARNING = 1

const logger = Logger.new("2X Loader")
const booted: { [string]: any } = {}
const known: { Entry } = {}
-- Every lookup is cached, including misses and ambiguous names; cleared when modules are added.
const resolved: { [string]: { entry: Entry?, problem: string? } } = {}
const bootedSignal = Signal.new()

const Loader = {
	Booted = bootedSignal,
}

const function matches(entry: Entry, name: string): boolean
	if string.find(name, "/", 1, true) then
		return entry.id == name or string.sub(entry.id, -#name - 1) == "/" .. name
	end
	return entry.name == name
end

-- Resolves "Name", "Folder/Name" or "Server/Folder/Name" to exactly one entry.
function Loader.Resolve(name: string, pool: { Entry }?): (Entry?, string?)
	if not pool then
		const cached = resolved[name]
		if cached then
			return cached.entry, cached.problem
		end
	end

	local found: Entry? = nil
	local ids: { string } = {}
	for _, entry in pool or known do
		if matches(entry, name) then
			found = entry
			table.insert(ids, entry.id)
		end
	end

	local problem: string? = nil
	if #ids > 1 then
		table.sort(ids)
		found = nil
		problem = string.format("%q is ambiguous (%s); use a longer path such as %q", name, table.concat(ids, ", "), ids[1])
	end
	if not pool then
		resolved[name] = { entry = found, problem = problem }
	end
	return found, problem
end

const function dependenciesOf(entry: Entry): { string }
	const module = entry.module
	if type(module) ~= "table" then
		return {}
	end

	const dependencies = rawget(module, "Dependencies")
	if dependencies == nil then
		return {}
	end

	assert(type(dependencies) == "table", string.format("%s.Dependencies must be an array of module names", entry.name))
	return dependencies
end

const function lifecycleMethod(module: any, name: string): ((...any) -> ...any)?
	if type(module) ~= "table" then
		return nil
	end

	const method = rawget(module, name)
	if type(method) == "function" then
		return method
	end
	return nil
end

const function requireModule(child: ModuleScript, target: { [string]: any }, entries: { Entry }, prefix: string)
	const ok, result = pcall(require, child)
	if not ok then
		logger:Error("Failed to require %s: %s", child:GetFullName(), tostring(result))
		return
	end

	if target[child.Name] ~= nil then
		logger:Warn("%s replaces an existing entry named %q", child:GetFullName(), child.Name)
	end

	target[child.Name] = result
	table.insert(entries, { name = child.Name, id = prefix .. "/" .. child.Name, path = child:GetFullName(), module = result })
end

function Loader.Collect(container: Instance, target: { [string]: any }, entries: { Entry }, prefix: string)
	for _, child in container:GetChildren() do
		if child:IsA("ModuleScript") then
			requireModule(child, target, entries, prefix)
		elseif child:IsA("Folder") then
			const existing = target[child.Name]
			const nested = if type(existing) == "table" then existing else {}
			target[child.Name] = nested
			Loader.Collect(child, nested, entries, prefix .. "/" .. child.Name)
		end
	end
end

function Loader.Visit(entry: Entry, pool: { Entry }, state: VisitState, ordered: { Entry }, stack: { string })
	const mark = state[entry.id]
	if mark == "Done" then
		return
	end

	if mark == "Visiting" then
		logger:Error("Dependency cycle: %s -> %s (the last edge is ignored)", table.concat(stack, " -> "), entry.name)
		return
	end

	state[entry.id] = "Visiting"
	table.insert(stack, entry.name)

	for _, dependency in dependenciesOf(entry) do
		const target, problem = Loader.Resolve(dependency, pool)
		if problem then
			logger:Error("%s depends on %s", entry.id, problem)
		elseif target then
			Loader.Visit(target, pool, state, ordered, stack)
		else
			logger:Warn("%s depends on %q, which does not exist", entry.id, dependency)
		end
	end

	table.remove(stack)
	state[entry.id] = "Done"
	table.insert(ordered, entry)
end

function Loader.Order(entries: { Entry }): { Entry }
	const sorted = table.clone(entries)
	table.sort(sorted, function(a, b)
		return a.id < b.id
	end)

	const ordered: { Entry } = {}
	const state: VisitState = {}
	const stack: { string } = {}
	for _, entry in sorted do
		Loader.Visit(entry, entries, state, ordered, stack)
	end
	return ordered
end

const function blockedBy(entry: Entry, failed: { [string]: true }): string?
	for _, dependency in dependenciesOf(entry) do
		const target = Loader.Resolve(dependency)
		if target and failed[target.id] then
			return dependency
		end
	end
	return nil
end

const function initialize(entry: Entry, failed: { [string]: true }): Record
	const record: Record = { name = entry.name, path = entry.path, initTime = 0, status = "Started" }

	const blocker = blockedBy(entry, failed)
	if blocker then
		failed[entry.id] = true
		record.status = "Skipped"
		record.reason = string.format("dependency %q failed", blocker)
		logger:Warn("Skipped %s because %s", entry.name, record.reason)
		return record
	end

	const init = lifecycleMethod(entry.module, "Init")
	if not init then
		return record
	end

	const started = os.clock()
	const ok, err = xpcall(init, debug.traceback, entry.module)
	record.initTime = os.clock() - started

	if not ok then
		failed[entry.id] = true
		record.status = "Failed"
		record.reason = tostring(err)
		logger:Error("%s.Init failed: %s", entry.name, record.reason)
	elseif record.initTime > SLOW_INIT_WARNING then
		logger:Warn("%s.Init took %.2fs; move long-running work into Start", entry.name, record.initTime)
	end

	return record
end

const function start(entry: Entry)
	const startMethod = lifecycleMethod(entry.module, "Start")
	if not startMethod then
		return
	end

	task.spawn(function()
		const ok, err = xpcall(startMethod, debug.traceback, entry.module)
		if not ok then
			logger:Error("%s.Start failed: %s", entry.name, tostring(err))
		end
	end)
end

function Loader.Boot(entries: { Entry }, label: string): Report
	const bootStarted = os.clock()
	for _, entry in entries do
		table.insert(known, entry)
	end
	table.clear(resolved)
	const ordered = Loader.Order(entries)
	const failed: { [string]: true } = {}
	const records: { Record } = {}

	for _, entry in ordered do
		const record = initialize(entry, failed)
		table.insert(records, record)
		if record.status == "Started" then
			booted[entry.id] = entry.module
			bootedSignal:Fire(entry.id, entry.module)
		end
	end

	for _, entry in ordered do
		if not failed[entry.id] then
			start(entry)
		end
	end

	return {
		label = label,
		totalTime = os.clock() - bootStarted,
		records = records,
	}
end

function Loader.Get(name: string): any
	const entry, problem = Loader.Resolve(name)
	if problem then
		error("[2X] " .. problem, 2)
	end
	return if entry then booted[entry.id] else nil
end

function Loader.IsBooted(name: string): boolean
	const entry = Loader.Resolve(name)
	return entry ~= nil and booted[entry.id] ~= nil
end

function Loader.Matches(id: string, name: string): boolean
	const entry = Loader.Resolve(name)
	return entry ~= nil and entry.id == id
end

return table.freeze(Loader)
