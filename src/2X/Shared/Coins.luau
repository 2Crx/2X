--!strict
const ReplicatedStorage = game:GetService("ReplicatedStorage")

const X = require(ReplicatedStorage:WaitForChild("2X"))

const Coins = {
	Dependencies = { "Format" },
	MaxPerClaim = 10,
	StateName = "Wallet",

	-- other modules require this file directly, so the handle keeps its type
	ClaimCoins = X.Network.Define("ClaimCoins", { amount = "u8" }, { rate = 5 }) :: X.Remote<{ amount: number }>,
}

function Coins.Display(amount: number): string
	return X.Util.Format.Commas(amount) .. " coins"
end

return Coins
