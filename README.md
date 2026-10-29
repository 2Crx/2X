# 2X

A Roblox game framework. Drop ModuleScripts into a folder and 2X loads them in the right order and starts them. You also get networking, replicated state and a set of everyday tools in the same package:

- **Auto-loading modules** with `Init` → `Start` phases and dependency ordering
- **Networking** that is batched every frame, buffer-packed, and strict by default: clients can only fire events that have a schema or a guard
- **Replicated state** that syncs server data to clients as small changes
- **Tools:** Signal, Trove (cleanup), Promise, Logger, lazy services
- **Debug overlay** in Studio (F7) with boot times and per-remote traffic

```lua
local X = require(game:GetService("ReplicatedStorage"):WaitForChild("2X"))
```

> **Status:** early (v2.0.0). The core is unit tested, but 2X hasn't shipped in a live game yet. Please report bugs.

## Getting started

You need [Argon](https://argon.wiki) (Rojo-compatible project files work too).

```sh
git clone <this repo> MyGame
cd MyGame
argon serve
```

Connect from the Argon plugin in Studio and press Play. The included Coins example should run straight away. Delete it when you start your own game (see [Example](#example)).

## Project layout

```
src/
├── 2X/                    → ReplicatedStorage.2X
│   ├── Core/              framework internals; you never need to edit these
│   ├── Shared/            your modules for both sides
│   └── Util/              your helper modules for both sides
├── Server/                → ServerScriptService
│   ├── Boot.server.luau   starts 2X; leave it alone
│   └── 2X/                your server modules
└── Client/                → StarterPlayerScripts
    ├── Boot.client.luau   starts 2X; leave it alone
    └── 2X/                your client modules
```

- Put every module inside one of those folders. Don't put modules loose next to `Boot`.
- Sub-folders are fine. They become nested tables, for example `X.Server.Combat.DamageService`.
- Modules are identified by their path, such as `Server/Combat/DamageService` or `Shared/Coins`. A bare name like `"DamageService"` works while it is unique. If two modules share a name, a bare lookup raises an error listing both paths. Use any unique tail of the path instead, such as `"Combat/DamageService"`.

## Modules

```lua
--!strict
const X = require(game:GetService("ReplicatedStorage"):WaitForChild("2X"))

const RoundService = {
	Dependencies = { "MapService" },
}

function RoundService.Init()
	-- setup: connect events, create state. Runs in dependency order, so keep it fast.
end

function RoundService.Start()
	-- runs after every Init on this side has finished. Loops and waiting go here.
end

return RoundService
```

Reach other modules through `X.Server.Name`, `X.Client.Name`, `X.Shared.Name`, `X.Util.Name` or `X.Get("Name")`. `Dependencies`, `X.Get` and `X.Await` accept the same names and paths.

**Types:** `X.Server.Name`, `X.Get(...)` and the other lookups are typed `any`, so `--!strict` can't catch a typo or a wrong call through them. When you want type checking, `require` the module directly. The loader already required it, so you get the same table:

```lua
const Coins = require(ReplicatedStorage["2X"].Shared.Coins) -- fully typed
```

**Boot order**

1. Every module is required.
2. Modules are sorted by their `Dependencies`. Cycles and missing names are reported in the output.
3. Each `Init` runs, one after another. If one fails, every module that depends on it is skipped.
4. Each `Start` runs in its own thread.
5. `X.Loaded` becomes `true` and `X.OnLoaded` fires.

Require 2X at the top of any file, but only use other modules from inside `Init` or `Start`.

- `X.Load()` yields until boot is finished.
- `X.Await("Name", timeout?)` returns a Promise for a module.

## Networking

Define each event once in a Shared module and export the handle it returns. Code that requires that module gets a typed handle, so you never type the event name again:

```lua
-- Shared/Moves.luau
const Moves = {
	Jump = X.Network.Define("Jump", { power = "u8" }, { rate = 10 }) :: X.Remote<{ power: number }>,
	Toast = X.Network.Define("Toast", "string") :: X.Remote<string>,
}
return Moves

-- server: request.power is guaranteed to be an integer from 0 to 255
Moves.Jump:OnServer(function(player, request) end)
Moves.Toast:FireClient(player, "Saved!")
Moves.Toast:FireAllClients("Round over")

-- client
Moves.Jump:FireServer({ power = 75 })
Moves.Toast:OnClient(function(text) end)
```

| Server | Client |
|---|---|
| `FireClient(player, value)`, `FireAllClients(value)`, `FireOtherClients(player, value)`, `FireClients(players, value)` | `FireServer(value)` |
| `OnServer(function(player, value) end)` | `OnClient(function(value) end)` |

**What is and isn't checked.** The schema is checked at runtime: values that don't match it are rejected when they are sent and when they are received. Static types are opt-in: `Define` returns `Remote<any>`, and the `:: X.Remote<...>` annotation is all the type checker sees. A wrong annotation compiles fine, so keep it in sync with the schema. There is no codegen step. Schemas are compiled into closures once, when `Define` runs, which is fast, but a generated serializer such as Blink's will still be faster.

**Schema types:** `u8 u16 u32 i8 i16 i32 f32 f64 bool string vector2 vector3 cframe color3 instance any`

- `"string?"` or `X.Network.Optional(schema)` makes a value optional.
- `{ "u16" }` is an array of that type.
- `{ key = schema }` is a struct.
- `X.Network.Map(keySchema, valueSchema)` is a map.
- Floats reject NaN and infinity.
- `any` and `instance` go through Roblox's own remote serialization, not the buffer.

**Options:** `Define(name, schema?, { rate = perSecond, unreliable = true, guard = fn })` and `DefineFunction(name, { rate, guard })`.

**Untyped events and strict mode**

The name-based API (`X.Network.Fire(name, ...)`, `X.Network.Fired(name)`, and so on) still works, and it accepts any arguments. Server→client events have no restrictions. Client→server events are different: **strict mode is on by default**, and the server drops untyped events from clients unless the event has a guard:

```lua
X.Network.Guard("Emote", function(player, emoteName)
	return type(emoteName) == "string" and #emoteName < 32
end)
```

When the server boots it warns about every untyped event it listens to that has no guard. `X.Network.Configure({ strict = false })` turns strict mode off. If you do that, untyped client events reach your handler with whatever the client sent, so validate everything yourself.

**Functions** (client → server only):

```lua
-- server
X.Network.Invoked("GetShop").OnInvoke = function(player, category)
	return { "Sword", "Shield" }
end

-- client
const items = X.Network.Invoke("GetShop", "Weapons")
X.Network.InvokeAsync("GetShop", "Weapons"):andThen(print)
```

Function arguments have no schema, so check them in the handler or add a `Guard`. The server can't invoke clients, because a client can stall or lie in its reply. Fire an event to the client and have it fire one back.

**Other calls:** `PlayerReady`, `IsReady(player)` and the `Violation` signal `(player, reason, name?)` on the server.

**Built-in protection**

- Only the server can create events, and the `player` passed to server handlers is always the real sender.
- Client events need a schema or a guard (strict mode).
- Every event and function has a per-player rate limit.
- Batch size and message count are capped, and malformed data is rejected.
- Any of the above fires `X.Network.Violation`. You decide what to do, such as kicking the player.
- Messages to a player who is still loading are queued until they are ready.

Change the limits with `X.Network.Configure({ defaultRate = 60, maxInboundBytes = 32768 })`. Call it from a Shared module so both sides use the same values.

> Always validate on the server. Clamp numbers and check that the player is allowed to do what they asked.

## Replicated state

```lua
-- server
const stats = X.State.Player(player, "Stats", { Coins = 0, Level = 1 }, { public = true })
stats:Increment("Coins", 5)
stats:Set({ "Inventory", "Sword" }, true)

const round = X.State.Global("Round", { Phase = "Lobby", TimeLeft = 0 })
round:Set("Phase", "Playing")

-- client
X.State.Player("Stats"):ObservePath("Coins", function(coins) end)
X.State.Player("Stats", otherPlayer):Get("Level") -- needs public = true
X.State.Global("Round"):Observe(function(round) end)
```

When a player joins they get a full snapshot. After that, changes are batched: changes are held and sent as one message per state, so ten `Increment` calls cost one message. Held changes are always sent before the next reliable event, so if you `Increment` a wallet and then fire a toast, the client's replica already has the new value when its toast handler runs. Unreliable events have no ordering guarantee. A player's states are removed when they leave.

The server API is typed as `any` (for example `X.State.Player(...)`). Annotate the result for type checking: `const stats: X.ServerState = X.State.Player(...)`, or `X.Replica` on the client.

**Saving data**

2X doesn't save anything itself. Pass a table that your save library owns as `data`, and the state reads and writes that table in place: defaults are filled into missing keys, and every `Set` lands directly in your save data. With [ProfileStore](https://github.com/MadStudioRoblox/ProfileStore):

```lua
const PlayerStore = ProfileStore.New("PlayerData", { Coins = 0, Level = 1 })
const profiles: { [Player]: any } = {}

Players.PlayerAdded:Connect(function(player)
	const profile = PlayerStore:StartSessionAsync(tostring(player.UserId), {
		Cancel = function() return player.Parent ~= Players end,
	})
	if not profile then
		player:Kick("Couldn't load your data")
		return
	end

	profile:AddUserId(player.UserId)
	profile:Reconcile()
	profile.OnSessionEnd:Connect(function() player:Kick("Data session ended") end)
	if player.Parent ~= Players then
		profile:EndSession()
		return
	end

	profiles[player] = profile
	const stats = X.State.Player(player, "Stats", { Coins = 0, Level = 1 }, { data = profile.Data })
	stats:Increment("Coins", 5) -- replicated, and saved by ProfileStore
end)

Players.PlayerRemoving:Connect(function(player)
	const profile = profiles[player]
	profiles[player] = nil
	if profile then profile:EndSession() end
end)
```

Change the data only through the state (`Set`, `Increment`, `Replace`, ...). Edits made straight to `profile.Data` will be saved but won't be replicated.

| Server state | Client replica |
|---|---|
| `Get(path?)`, `Set(path, value)`, `Update(path, fn)`, `Increment(path, n)`, `Replace(table)`, `Destroy()`, `Changed` | `Get(path?)`, `Observe(fn)`, `ObservePath(path, fn)`, `Wait()`, `Changed`, `Loaded` |

A path is a key (`"Coins"`) or a list of keys (`{ "Inventory", "Sword" }`).

## Tools

```lua
-- signals
const died = X.Signal.new()
died:Connect(function(player) end)
died:Fire(player)

-- typed: export the signal from a module and require it
const RoundEnded: X.Signal<Player> = X.Signal.new()

-- named, same side only, untyped; easy for quick scripts but typos aren't caught
X.Signal.Fired("RoundEnded"):Connect(function(winner) end)
X.Signal.Fire("RoundEnded", winner)

-- cleanup
const trove = X.Trove.new()
trove:Connect(part.Touched, onTouched)
trove:Add(Instance.new("Part"))
trove:Destroy()

-- logging
const log = X.Logger.new("Shop")
log:Info("%s bought %s", player.Name, item)

-- services and frames
X.Players
X.TweenService
X.Heartbeat(5) -- wait 5 frames
```

- **Signal:** handlers run on a reused thread, so a fire is cheap. Handlers run in the order they were connected, and a handler connected during a fire waits for the next one.
- **Trove:** `Add`, `Connect`, `Clone`, `Construct`, `Extend`, `Remove`, `AttachToInstance`, `Clean`/`Destroy`.
- **Logger:** `Debug`, `Info`, `Warn`, `Error`, `Child`. Set the minimum level with `X.Logger.SetLevel("Warn")`.
- **Promise:** `X.Promise` is [evaera's Promise library](https://eryn.io/roblox-lua-promise/).
- **Format:** `X.Util.Format` has `Commas`, `Abbreviate`, `Time` and `Percent`.

## Debug overlay

In Studio, press **F7** to see FPS, ping, boot times, traffic per remote and recent logs.

```lua
X.Debug.Configure({
	toggleKey = Enum.KeyCode.F7,
	allow = function(player) return player.UserId == 123 end, -- open it in live games
})
X.Debug.Report() -- print boot times and total traffic
```

## Example

The repo includes a small coin system that shows a typed event and per-player state working together:

- `src/2X/Shared/Coins.luau` defines the typed `ClaimCoins` event handle.
- `src/Server/2X/CoinService.luau` creates each player's wallet and handles claims.
- `src/Client/2X/CoinController.luau` watches the wallet and has `Claim(amount)`.

Call `X.Client.CoinController.Claim(5)` from any client module to test it. Delete all three files when you start your own game.

## License

MIT, see [LICENSE](LICENSE). `src/2X/Core/Promise.luau` is evaera's roblox-lua-promise, also under MIT.
