# 2X

A Roblox game framework. Drop ModuleScripts into a folder and 2X loads them in the right order and starts them. You also get networking, replicated state and a set of everyday tools in the same package:

- **Auto-loading modules** with `Init` → `Start` phases and dependency ordering
- **Networking** that is easy to call, safe by default, batched every frame, and optionally typed and buffer-packed
- **Replicated state** that syncs server data to clients as small changes
- **Tools:** Signal, Trove (cleanup), Promise, Logger, lazy services
- **Debug overlay** in Studio (F7) with boot times and per-remote traffic

```lua
local X = require(game:GetService("ReplicatedStorage"):WaitForChild("2X"))
```

> **Status:** early (v1.0.0). The core is unit tested, but 2X hasn't shipped in a live game yet. Please report bugs.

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
- Module names must be unique, because dependencies are looked up by name.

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

Reach other modules through `X.Server.Name`, `X.Client.Name`, `X.Shared.Name`, `X.Util.Name` or `X.Get("Name")`.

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

```lua
-- server
X.Network.Fired("Emote"):Connect(function(player, emoteName) end)
X.Network.Fire("Toast", player, "Saved!")
X.Network.FireAll("Toast", "Round over")

-- client
X.Network.Fire("Emote", "Wave")
X.Network.Fired("Toast"):Connect(function(text) end)
```

**Typed events** are smaller and safer. Define them in a Shared module so both sides know the schema:

```lua
X.Network.Define("Jump", { power = "u8" }, { rate = 10 })

-- server: request.power is guaranteed to be an integer from 0 to 255
X.Network.Fired("Jump"):Connect(function(player, request) end)

-- client
X.Network.Fire("Jump", { power = 75 })
```

**Functions:**

```lua
-- server
X.Network.Invoked("GetShop").OnInvoke = function(player, category)
	return { "Sword", "Shield" }
end

-- client
const items = X.Network.Invoke("GetShop", "Weapons")
X.Network.InvokeAsync("GetShop", "Weapons"):andThen(print)
```

| Server | Client |
|---|---|
| `Fire(name, player, ...)` | `Fire(name, ...)` |
| `FireAll(name, ...)`, `FireAllReady`, `FireExcept(name, player, ...)`, `FireList(name, players, ...)` | |
| `Fired(name)` → signal `(player, ...)` | `Fired(name)` → signal `(...)` |
| `Invoked(name).OnInvoke = function(player, ...) end` | `Invoked(name).OnInvoke = function(...) end` |
| `Invoke(name, player, ...)` (times out and returns nil) | `Invoke(name, ...)`, `InvokeAsync(name, ...)` → Promise |
| `Guard(name, function(player, ...) return ok end)` | |
| `PlayerReady`, `IsReady(player)`, `Violation` signal `(player, reason, name?)` | |

**Schema types:** `u8 u16 u32 i8 i16 i32 f32 f64 bool string vector2 vector3 cframe color3 instance any`

- `"string?"` or `X.Network.Optional(schema)` makes a value optional.
- `{ "u16" }` is an array of that type.
- `{ key = schema }` is a struct.
- `X.Network.Map(keySchema, valueSchema)` is a map.
- Floats reject NaN and infinity.

**Options:** `Define(name, schema?, { rate = perSecond, unreliable = true, guard = fn })` and `DefineFunction(name, { rate, guard })`.

**Built-in protection**

- Only the server can create events, and the `player` passed to server handlers is always the real sender.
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

When a player joins they get a full snapshot. After that, only the changed paths are sent. A player's states are removed when they leave.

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

X.Signal.Fired("RoundEnded"):Connect(function(winner) end) -- named, same side only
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

- `src/2X/Shared/Coins.luau` defines the `ClaimCoins` event.
- `src/Server/2X/CoinService.luau` creates each player's wallet and handles claims.
- `src/Client/2X/CoinController.luau` watches the wallet and has `Claim(amount)`.

Call `X.Client.CoinController.Claim(5)` from any client module to test it. Delete all three files when you start your own game.

## License

MIT, see [LICENSE](LICENSE). `src/2X/Core/Promise.luau` is evaera's roblox-lua-promise, also under MIT.
