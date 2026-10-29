--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")

const X = require(ReplicatedStorage:WaitForChild("2X"))
const Coins = require(ReplicatedStorage:WaitForChild("2X"):WaitForChild("Shared"):WaitForChild("Coins"))

const logger = X.Logger.new("CoinController")

const CoinController = {
	Dependencies = { "Coins" },
	Balance = 0,
}

function CoinController.Claim(amount: number)
	Coins.ClaimCoins:FireServer({ amount = amount })
end

function CoinController.Init()
	X.State.Player(Coins.StateName):ObservePath("Coins", function(coins: number?)
		CoinController.Balance = coins or 0
		X.Signal.Fire("CoinsChanged", CoinController.Balance)
		logger:Debug("Balance is now %s", Coins.Display(CoinController.Balance))
	end)
end

return CoinController
