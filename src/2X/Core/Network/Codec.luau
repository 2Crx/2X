--!strict
export type Writer = {
	buf: buffer,
	cursor: number,
	refs: { any },
	untyped: { any },
	count: number,
	-- byte offsets of every ref/untyped index, so Append can rebase them
	refSlots: { number },
	untypedSlots: { number },
}

export type Reader = {
	buf: buffer,
	cursor: number,
	refs: { any },
	untyped: { any },
}

export type Codec = {
	write: (writer: Writer, value: any) -> (),
	read: (reader: Reader) -> any,
	-- only used after a failed write, to name the field that failed
	explain: ((value: any) -> string?)?,
}

export type Schema = string | { [any]: any }

const INITIAL_SIZE = 256
const MAX_COUNT = 65535
const MAX_UNTYPED_ARGS = 64
const FLAG_UNTYPED = 0
const FLAG_TYPED = 1
const MARKER = "__2X"

const Codec = {}

function Codec.NewWriter(): Writer
	return { buf = buffer.create(INITIAL_SIZE), cursor = 0, refs = {}, untyped = {}, count = 0, refSlots = {}, untypedSlots = {} }
end

function Codec.Reset(writer: Writer)
	writer.cursor = 0
	writer.count = 0
	table.clear(writer.refs)
	table.clear(writer.untyped)
	table.clear(writer.refSlots)
	table.clear(writer.untypedSlots)
end

function Codec.Reserve(writer: Writer, bytes: number)
	const needed = writer.cursor + bytes
	const size = buffer.len(writer.buf)
	if needed <= size then
		return
	end

	const grown = buffer.create(math.max(size * 2, needed))
	buffer.copy(grown, 0, writer.buf, 0, writer.cursor)
	writer.buf = grown
end

function Codec.Finish(writer: Writer): (buffer, { any }?, { any }?)
	const out = buffer.create(writer.cursor)
	buffer.copy(out, 0, writer.buf, 0, writer.cursor)
	return out, if #writer.refs > 0 then writer.refs else nil, if #writer.untyped > 0 then writer.untyped else nil
end

function Codec.NewReader(buf: buffer, refs: { any }?, untyped: { any }?): Reader
	return { buf = buf, cursor = 0, refs = refs or {}, untyped = untyped or {} }
end

const function assertFinite(value: number)
	if value ~= value or value == math.huge or value == -math.huge then
		error("non-finite number", 0)
	end
end

const function assertNumber(value: any): number
	if type(value) ~= "number" then
		error(string.format("expected number, got %s", typeof(value)), 0)
	end
	assertFinite(value)
	return value
end

const function integer(size: number, minimum: number, maximum: number, writeFn: (buffer, number, number) -> (), readFn: (buffer, number) -> number): Codec
	return {
		write = function(writer: Writer, value: any)
			const number = assertNumber(value)
			if number % 1 ~= 0 or number < minimum or number > maximum then
				error(string.format("%s is outside the integer range %d..%d", tostring(number), minimum, maximum), 0)
			end
			Codec.Reserve(writer, size)
			writeFn(writer.buf, writer.cursor, number)
			writer.cursor += size
		end,
		read = function(reader: Reader): number
			const value = readFn(reader.buf, reader.cursor)
			reader.cursor += size
			return value
		end,
	}
end

const function float(size: number, writeFn: (buffer, number, number) -> (), readFn: (buffer, number) -> number): Codec
	return {
		write = function(writer: Writer, value: any)
			const number = assertNumber(value)
			Codec.Reserve(writer, size)
			writeFn(writer.buf, writer.cursor, number)
			writer.cursor += size
		end,
		read = function(reader: Reader): number
			const value = readFn(reader.buf, reader.cursor)
			reader.cursor += size
			assertFinite(value)
			return value
		end,
	}
end

const function writeF32(writer: Writer, value: number)
	assertFinite(value)
	buffer.writef32(writer.buf, writer.cursor, value)
	writer.cursor += 4
end

const function readF32(reader: Reader): number
	const value = buffer.readf32(reader.buf, reader.cursor)
	reader.cursor += 4
	assertFinite(value)
	return value
end

const function writeRef(writer: Writer, value: any)
	Codec.Reserve(writer, 2)
	if value == nil then
		buffer.writeu16(writer.buf, writer.cursor, 0)
	else
		table.insert(writer.refs, value)
		assert(#writer.refs <= MAX_COUNT, "too many references in one batch")
		table.insert(writer.refSlots, writer.cursor)
		buffer.writeu16(writer.buf, writer.cursor, #writer.refs)
	end
	writer.cursor += 2
end

const function readRef(reader: Reader): any
	const index = buffer.readu16(reader.buf, reader.cursor)
	reader.cursor += 2
	if index == 0 then
		return nil
	end
	return reader.refs[index]
end

const function expectType(value: any, expected: string)
	if typeof(value) ~= expected then
		error(string.format("expected %s, got %s", expected, typeof(value)), 0)
	end
end

const primitives: { [string]: Codec } = {
	u8 = integer(1, 0, 255, buffer.writeu8, buffer.readu8),
	u16 = integer(2, 0, 65535, buffer.writeu16, buffer.readu16),
	u32 = integer(4, 0, 4294967295, buffer.writeu32, buffer.readu32),
	i8 = integer(1, -128, 127, buffer.writei8, buffer.readi8),
	i16 = integer(2, -32768, 32767, buffer.writei16, buffer.readi16),
	i32 = integer(4, -2147483648, 2147483647, buffer.writei32, buffer.readi32),
	f32 = float(4, buffer.writef32, buffer.readf32),
	f64 = float(8, buffer.writef64, buffer.readf64),

	bool = {
		write = function(writer: Writer, value: any)
			expectType(value, "boolean")
			Codec.Reserve(writer, 1)
			buffer.writeu8(writer.buf, writer.cursor, if value then 1 else 0)
			writer.cursor += 1
		end,
		read = function(reader: Reader): boolean
			const value = buffer.readu8(reader.buf, reader.cursor)
			reader.cursor += 1
			return value ~= 0
		end,
	},

	string = {
		write = function(writer: Writer, value: any)
			expectType(value, "string")
			const length = #value
			if length > MAX_COUNT then
				error("string is longer than 65535 bytes", 0)
			end
			Codec.Reserve(writer, 2 + length)
			buffer.writeu16(writer.buf, writer.cursor, length)
			buffer.writestring(writer.buf, writer.cursor + 2, value)
			writer.cursor += 2 + length
		end,
		read = function(reader: Reader): string
			const length = buffer.readu16(reader.buf, reader.cursor)
			const value = buffer.readstring(reader.buf, reader.cursor + 2, length)
			reader.cursor += 2 + length
			return value
		end,
	},

	vector2 = {
		write = function(writer: Writer, value: any)
			expectType(value, "Vector2")
			Codec.Reserve(writer, 8)
			writeF32(writer, value.X)
			writeF32(writer, value.Y)
		end,
		read = function(reader: Reader): Vector2
			return Vector2.new(readF32(reader), readF32(reader))
		end,
	},

	vector3 = {
		write = function(writer: Writer, value: any)
			expectType(value, "Vector3")
			Codec.Reserve(writer, 12)
			writeF32(writer, value.X)
			writeF32(writer, value.Y)
			writeF32(writer, value.Z)
		end,
		read = function(reader: Reader): Vector3
			return Vector3.new(readF32(reader), readF32(reader), readF32(reader))
		end,
	},

	cframe = {
		write = function(writer: Writer, value: any)
			expectType(value, "CFrame")
			const rx, ry, rz = value:ToEulerAnglesXYZ()
			Codec.Reserve(writer, 24)
			writeF32(writer, value.X)
			writeF32(writer, value.Y)
			writeF32(writer, value.Z)
			writeF32(writer, rx)
			writeF32(writer, ry)
			writeF32(writer, rz)
		end,
		read = function(reader: Reader): CFrame
			const position = Vector3.new(readF32(reader), readF32(reader), readF32(reader))
			return CFrame.new(position) * CFrame.fromEulerAnglesXYZ(readF32(reader), readF32(reader), readF32(reader))
		end,
	},

	color3 = {
		write = function(writer: Writer, value: any)
			expectType(value, "Color3")
			Codec.Reserve(writer, 3)
			buffer.writeu8(writer.buf, writer.cursor, math.clamp(math.round(value.R * 255), 0, 255))
			buffer.writeu8(writer.buf, writer.cursor + 1, math.clamp(math.round(value.G * 255), 0, 255))
			buffer.writeu8(writer.buf, writer.cursor + 2, math.clamp(math.round(value.B * 255), 0, 255))
			writer.cursor += 3
		end,
		read = function(reader: Reader): Color3
			const r = buffer.readu8(reader.buf, reader.cursor)
			const g = buffer.readu8(reader.buf, reader.cursor + 1)
			const b = buffer.readu8(reader.buf, reader.cursor + 2)
			reader.cursor += 3
			return Color3.fromRGB(r, g, b)
		end,
	},

	instance = {
		write = function(writer: Writer, value: any)
			if value ~= nil then
				expectType(value, "Instance")
			end
			writeRef(writer, value)
		end,
		read = function(reader: Reader): Instance?
			const value = readRef(reader)
			if value ~= nil and typeof(value) ~= "Instance" then
				error("expected Instance reference", 0)
			end
			return value
		end,
	},

	any = {
		write = writeRef,
		read = readRef,
	},
}

const function optional(inner: Codec): Codec
	return {
		write = function(writer: Writer, value: any)
			Codec.Reserve(writer, 1)
			buffer.writeu8(writer.buf, writer.cursor, if value == nil then 0 else 1)
			writer.cursor += 1
			if value ~= nil then
				inner.write(writer, value)
			end
		end,
		read = function(reader: Reader): any
			const present = buffer.readu8(reader.buf, reader.cursor)
			reader.cursor += 1
			if present == 0 then
				return nil
			end
			return inner.read(reader)
		end,
		explain = inner.explain,
	}
end

const function writeCount(writer: Writer, count: number)
	if count > MAX_COUNT then
		error("collections are limited to 65535 entries", 0)
	end
	Codec.Reserve(writer, 2)
	buffer.writeu16(writer.buf, writer.cursor, count)
	writer.cursor += 2
end

const function readCount(reader: Reader): number
	const count = buffer.readu16(reader.buf, reader.cursor)
	reader.cursor += 2
	return count
end

const function array(inner: Codec): Codec
	return {
		write = function(writer: Writer, value: any)
			expectType(value, "table")
			writeCount(writer, #value)
			for _, item in ipairs(value) do
				inner.write(writer, item)
			end
		end,
		read = function(reader: Reader): { any }
			const count = readCount(reader)
			const result = table.create(count)
			for index = 1, count do
				result[index] = inner.read(reader)
			end
			return result
		end,
		explain = function(value: any): string?
			if type(value) ~= "table" then
				return nil
			end

			const probe = Codec.NewWriter()
			for index, item in ipairs(value) do
				const ok, err = pcall(inner.write, probe, item)
				if not ok then
					const nested = if inner.explain then inner.explain(item) else nil
					return string.format("index %d: %s", index, nested or tostring(err))
				end
			end
			return nil
		end,
	}
end

const function map(keyCodec: Codec, valueCodec: Codec): Codec
	return {
		write = function(writer: Writer, value: any)
			expectType(value, "table")
			local count = 0
			for _ in value do
				count += 1
			end
			writeCount(writer, count)
			for key, item in value do
				keyCodec.write(writer, key)
				valueCodec.write(writer, item)
			end
		end,
		read = function(reader: Reader): { [any]: any }
			const count = readCount(reader)
			const result = {}
			for _ = 1, count do
				const key = keyCodec.read(reader)
				if key == nil then
					error("map key cannot be nil", 0)
				end
				result[key] = valueCodec.read(reader)
			end
			return result
		end,
	}
end

function Codec.Compile(schema: Schema): Codec
	if type(schema) == "string" then
		if string.sub(schema, -1) == "?" then
			return optional(Codec.Compile(string.sub(schema, 1, -2)))
		end

		const primitive = primitives[schema]
		if not primitive then
			error(string.format("[2X Network] Unknown schema type %q", schema), 2)
		end
		return primitive
	end

	assert(type(schema) == "table", "[2X Network] A schema must be a type name or a table")

	const kind = rawget(schema, MARKER)
	if kind == "optional" then
		return optional(Codec.Compile(schema.inner))
	elseif kind == "map" then
		return map(Codec.Compile(schema.key), Codec.Compile(schema.value))
	end

	if schema[1] ~= nil then
		assert(#schema == 1 and next(schema, 1) == nil, "[2X Network] Array schemas hold exactly one element type, e.g. { \"u8\" }")
		return array(Codec.Compile(schema[1]))
	end

	return Codec.CompileStruct(schema)
end

function Codec.CompileStruct(schema: { [any]: any }): Codec
	const keys: { string } = {}
	for key in schema do
		assert(type(key) == "string", "[2X Network] Struct schema keys must be strings")
		table.insert(keys, key)
	end
	table.sort(keys)

	const fields: { Codec } = {}
	for index, key in keys do
		fields[index] = Codec.Compile(schema[key])
	end

	return {
		write = function(writer: Writer, value: any)
			expectType(value, "table")
			for index, key in keys do
				fields[index].write(writer, value[key])
			end
		end,
		explain = function(value: any): string?
			if type(value) ~= "table" then
				return nil
			end

			const probe = Codec.NewWriter()
			for index, key in keys do
				const field = fields[index]
				const ok, err = pcall(field.write, probe, value[key])
				if not ok then
					const inner = if field.explain then field.explain(value[key]) else nil
					return string.format("field %q: %s", key, inner or tostring(err))
				end
			end
			return nil
		end,
		read = function(reader: Reader): { [string]: any }
			const result = {}
			for index, key in keys do
				result[key] = fields[index].read(reader)
			end
			return result
		end,
	}
end

function Codec.Optional(inner: Schema): Schema
	return { [MARKER] = "optional", inner = inner }
end

function Codec.Map(key: Schema, value: Schema): Schema
	return { [MARKER] = "map", key = key, value = value }
end

const function deepClone(value: any): any
	if type(value) ~= "table" then
		return value
	end

	const copy = {}
	for key, item in value do
		copy[deepClone(key)] = deepClone(item)
	end
	return copy
end

function Codec.PackArgs(...: any): any
	const count = select("#", ...)
	const args = table.pack(...)

	for index = 1, count do
		args[index] = deepClone(args[index])
	end

	for index = 1, count do
		if args[index] == nil then
			const keyed: { [string]: any } = { n = count }
			for position = 1, count do
				keyed[tostring(position)] = args[position]
			end
			return keyed
		end
	end

	args.n = nil
	return args
end

function Codec.UnpackArgs(packed: any): ...any
	if type(packed) ~= "table" then
		error("malformed arguments", 0)
	end

	const count = packed.n
	if count == nil then
		if #packed > MAX_UNTYPED_ARGS then
			error("too many arguments", 0)
		end
		return table.unpack(packed)
	end

	if type(count) ~= "number" or count < 0 or count > MAX_UNTYPED_ARGS or count % 1 ~= 0 then
		error("malformed argument count", 0)
	end

	const args = table.create(count)
	for index = 1, count do
		args[index] = packed[tostring(index)]
	end
	return table.unpack(args, 1, count)
end

function Codec.WriteMessage(writer: Writer, id: number, codec: Codec?, ...: any)
	const startCursor = writer.cursor
	const startRefs = #writer.refs
	const startRefSlots = #writer.refSlots

	Codec.Reserve(writer, 3)
	buffer.writeu16(writer.buf, writer.cursor, id)

	if not codec then
		buffer.writeu8(writer.buf, writer.cursor + 2, FLAG_UNTYPED)
		writer.cursor += 3
		table.insert(writer.untyped, Codec.PackArgs(...))
		table.insert(writer.untypedSlots, writer.cursor)
		writeCount(writer, #writer.untyped)
		writer.count += 1
		return
	end

	buffer.writeu8(writer.buf, writer.cursor + 2, FLAG_TYPED)
	writer.cursor += 3

	const value = (...)
	const ok, err = pcall(codec.write, writer, value)
	if not ok then
		writer.cursor = startCursor
		for index = #writer.refs, startRefs + 1, -1 do
			writer.refs[index] = nil
		end
		for index = #writer.refSlots, startRefSlots + 1, -1 do
			writer.refSlots[index] = nil
		end
		const explained = if codec.explain then codec.explain(value) else nil
		error(explained or err, 0)
	end

	writer.count += 1
end

-- Copies every message in source onto the end of target, rebasing ref and untyped indices.
function Codec.Append(target: Writer, source: Writer)
	const base = target.cursor
	const refBase = #target.refs
	const untypedBase = #target.untyped
	if refBase + #source.refs > MAX_COUNT or untypedBase + #source.untyped > MAX_COUNT then
		error("too many references in one batch", 0)
	end

	Codec.Reserve(target, source.cursor)
	buffer.copy(target.buf, base, source.buf, 0, source.cursor)
	target.cursor += source.cursor
	target.count += source.count

	const buf = target.buf
	if refBase > 0 then
		for _, offset in source.refSlots do
			buffer.writeu16(buf, base + offset, buffer.readu16(buf, base + offset) + refBase)
		end
	end
	if untypedBase > 0 then
		for _, offset in source.untypedSlots do
			buffer.writeu16(buf, base + offset, buffer.readu16(buf, base + offset) + untypedBase)
		end
	end

	for _, offset in source.refSlots do
		table.insert(target.refSlots, base + offset)
	end
	for _, offset in source.untypedSlots do
		table.insert(target.untypedSlots, base + offset)
	end
	table.move(source.refs, 1, #source.refs, refBase + 1, target.refs)
	table.move(source.untyped, 1, #source.untyped, untypedBase + 1, target.untyped)
end

function Codec.ReadHeader(reader: Reader): (number, number)
	const id = buffer.readu16(reader.buf, reader.cursor)
	const flag = buffer.readu8(reader.buf, reader.cursor + 2)
	reader.cursor += 3
	return id, flag
end

function Codec.ReadBody(reader: Reader, codec: Codec?, flag: number): (any, any)
	if flag == FLAG_TYPED then
		if not codec then
			error("received a typed payload for an untyped message", 0)
		end
		return codec.read(reader), nil
	elseif flag == FLAG_UNTYPED then
		if codec then
			error("received an untyped payload for a typed message", 0)
		end
		const index = readCount(reader)
		const packed = reader.untyped[index]
		if packed == nil then
			error("missing untyped payload", 0)
		end
		return nil, packed
	end

	error("unknown payload flag " .. tostring(flag), 0)
end

return table.freeze(Codec)
