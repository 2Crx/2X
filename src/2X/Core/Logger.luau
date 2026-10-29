--!strict
const RunService = game:GetService("RunService")

const Signal = require(script.Parent.Signal)

export type Level = "Debug" | "Info" | "Warn" | "Error"

export type Entry = {
	time: number,
	level: Level,
	scope: string,
	message: string,
}

export type Logger = {
	Scope: string,
	Debug: (self: Logger, message: string, ...any) -> (),
	Info: (self: Logger, message: string, ...any) -> (),
	Warn: (self: Logger, message: string, ...any) -> (),
	Error: (self: Logger, message: string, ...any) -> (),
	Child: (self: Logger, scope: string) -> Logger,
}

const LEVEL_RANK: { [Level]: number } = {
	Debug = 1,
	Info = 2,
	Warn = 3,
	Error = 4,
}

const HISTORY_LIMIT = 200

const settings = {
	minimum = (if RunService:IsStudio() then "Debug" else "Info") :: Level,
}

const history: { Entry } = {}
const logged = Signal.new()

const function formatMessage(message: string, ...: any): string
	if select("#", ...) == 0 then
		return message
	end

	const ok, formatted = pcall(string.format, message, ...)
	if ok then
		return formatted
	end

	const parts = { message }
	for index = 1, select("#", ...) do
		table.insert(parts, tostring((select(index, ...))))
	end
	return table.concat(parts, " ")
end

const function remember(entry: Entry)
	table.insert(history, entry)
	if #history > HISTORY_LIMIT then
		table.remove(history, 1)
	end
	logged:Fire(entry)
end

const function emit(scope: string, level: Level, message: string, ...: any)
	if LEVEL_RANK[level] < LEVEL_RANK[settings.minimum] then
		return
	end

	const entry: Entry = {
		time = os.clock(),
		level = level,
		scope = scope,
		message = formatMessage(message, ...),
	}
	remember(entry)

	const line = string.format("[%s] %s", scope, entry.message)
	if level == "Error" then
		task.spawn(error, line, 0)
	elseif level == "Warn" then
		warn(line)
	else
		print(line)
	end
end

const LoggerClass = {}
LoggerClass.__index = LoggerClass

const function newLogger(scope: string): Logger
	assert(type(scope) == "string" and scope ~= "", "[2X Logger] Scope must be a non-empty string")
	return setmetatable({ Scope = scope }, LoggerClass) :: any
end

function LoggerClass.Debug(self: Logger, message: string, ...: any)
	emit(self.Scope, "Debug", message, ...)
end

function LoggerClass.Info(self: Logger, message: string, ...: any)
	emit(self.Scope, "Info", message, ...)
end

function LoggerClass.Warn(self: Logger, message: string, ...: any)
	emit(self.Scope, "Warn", message, ...)
end

function LoggerClass.Error(self: Logger, message: string, ...: any)
	emit(self.Scope, "Error", message, ...)
end

function LoggerClass.Child(self: Logger, scope: string): Logger
	return newLogger(self.Scope .. "/" .. scope)
end

const Logger = {
	new = newLogger,
	Logged = logged,
}

function Logger.SetLevel(level: Level)
	assert(LEVEL_RANK[level] ~= nil, "[2X Logger] Unknown level " .. tostring(level))
	settings.minimum = level
end

function Logger.GetLevel(): Level
	return settings.minimum
end

function Logger.History(): { Entry }
	return table.clone(history)
end

return table.freeze(Logger)
