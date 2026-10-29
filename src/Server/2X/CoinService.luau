--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")

const X = require(ReplicatedStorage:WaitForChild("2X"))
const Coins = require(ReplicatedStorage["2X"].Shared.Coins)

const CoinService = {
	Dependencies = { "Coins" },
}

const wallets: { [Player]: X.ServerState } = {}

const function createWallet(player: Player)
	if wallets[player] then
		return
	end
	wallets[player] = X.State.Player(player, Coins.StateName, { Coins = 0 }, { public = true })
end

function CoinService.Get(player: Player): number
	const wallet = wallets[player]
	return if wallet then wallet:Get("Coins") else 0
end

function CoinService.Add(player: Player, amount: number): number
	const wallet = wallets[player]
	if not wallet then
		return 0
	end
	return wallet:Increment("Coins", amount)
end

function CoinService.Init()
	const Players = X.Services.Players

	Players.PlayerAdded:Connect(createWallet)
	for _, player in Players:GetPlayers() do
		createWallet(player)
	end

	Players.PlayerRemoving:Connect(function(player: Player)
		wallets[player] = nil
	end)

	Coins.ClaimCoins:OnServer(function(player, request)
		const amount = math.clamp(request.amount, 1, Coins.MaxPerClaim)
		CoinService.Add(player, amount)
	end)
end

return CoinService
