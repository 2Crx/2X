--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")

const X = require(ReplicatedStorage:WaitForChild("2X"))

const Coins = {
	Dependencies = { "Format" },
	MaxPerClaim = 10,
	StateName = "Wallet",
}

X.Network.Define("ClaimCoins", { amount = "u8" }, { rate = 5 })

function Coins.Display(amount: number): string
	return X.Util.Format.Commas(amount) .. " coins"
end

return Coins
