--!strict
export type Trove = {
	Add: <T>(self: Trove, object: T, cleanupMethod: string?) -> T,
	Connect: (self: Trove, signal: any, handler: (...any) -> ()) -> any,
	Clone: <T>(self: Trove, template: T) -> T,
	Construct: <T>(self: Trove, class: { new: (...any) -> T }, ...any) -> T,
	Extend: (self: Trove) -> Trove,
	Remove: (self: Trove, object: any) -> boolean,
	AttachToInstance: (self: Trove, instance: Instance) -> RBXScriptConnection,
	Clean: (self: Trove) -> (),
	Destroy: (self: Trove) -> (),
}

type Entry = { object: any, method: string }

const CALL = "__call"
const CANCEL = "__cancel"

const TroveClass = {}
TroveClass.__index = TroveClass

const function resolveMethod(object: any, explicit: string?): string
	if explicit then
		return explicit
	end

	const kind = typeof(object)
	if kind == "function" then
		return CALL
	elseif kind == "thread" then
		return CANCEL
	elseif kind == "RBXScriptConnection" then
		return "Disconnect"
	elseif kind == "Instance" then
		return "Destroy"
	elseif kind == "table" then
		if type(object.Destroy) == "function" then
			return "Destroy"
		elseif type(object.Disconnect) == "function" then
			return "Disconnect"
		elseif type(object.cancel) == "function" then
			return "cancel"
		end
	end

	error(string.format("[2X Trove] Cannot track a %s without a cleanup method", kind), 3)
end

const function cleanupEntry(entry: Entry)
	const object = entry.object
	const method = entry.method

	if method == CALL then
		object()
	elseif method == CANCEL then
		pcall(task.cancel, object)
	else
		object[method](object)
	end
end

function TroveClass.new(): Trove
	return setmetatable({ _entries = {} :: { Entry }, _cleaning = false }, TroveClass) :: any
end

function TroveClass.Add(self: any, object: any, cleanupMethod: string?): any
	table.insert(self._entries, { object = object, method = resolveMethod(object, cleanupMethod) })
	return object
end

function TroveClass.Connect(self: any, signal: any, handler: (...any) -> ()): any
	return self:Add(signal:Connect(handler))
end

function TroveClass.Clone(self: any, template: any): any
	return self:Add(template:Clone())
end

function TroveClass.Construct(self: any, class: any, ...: any): any
	return self:Add(class.new(...))
end

function TroveClass.Extend(self: any): Trove
	return self:Add(TroveClass.new())
end

function TroveClass.Remove(self: any, object: any): boolean
	const entries = self._entries
	for index = #entries, 1, -1 do
		const entry = entries[index]
		if entry.object == object then
			table.remove(entries, index)
			cleanupEntry(entry)
			return true
		end
	end
	return false
end

function TroveClass.AttachToInstance(self: any, instance: Instance): RBXScriptConnection
	return self:Connect(instance.Destroying, function()
		self:Destroy()
	end)
end

function TroveClass.Clean(self: any)
	if self._cleaning then
		return
	end

	self._cleaning = true
	const entries = self._entries
	while #entries > 0 do
		const entry = table.remove(entries) :: Entry
		const ok, err = pcall(cleanupEntry, entry)
		if not ok then
			warn(string.format("[2X Trove] Cleanup failed: %s", tostring(err)))
		end
	end
	self._cleaning = false
end

TroveClass.Destroy = TroveClass.Clean

return {
	new = TroveClass.new,
}
