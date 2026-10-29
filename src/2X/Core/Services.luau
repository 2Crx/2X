--!strict
const aliases: { [string]: string } = {
	DebrisService = "Debris",
}

const Services = setmetatable({}, {
	__index = function(self: { [string]: Instance }, key: string): Instance?
		if type(key) ~= "string" then
			return nil
		end

		const ok, service = pcall(game.GetService, game, aliases[key] or key)
		if not ok or typeof(service) ~= "Instance" then
			return nil
		end

		rawset(self, key, service)
		return service
	end,
})

return Services :: { [string]: any }
