--!strict
type Bucket = { tokens: number, stamp: number }

export type RateLimiter = {
	Allow: (self: RateLimiter, owner: any, key: any, ratePerSecond: number) -> boolean,
	Remove: (self: RateLimiter, owner: any) -> (),
	Destroy: (self: RateLimiter) -> (),
}

const RateLimiterClass = {}
RateLimiterClass.__index = RateLimiterClass

function RateLimiterClass.new(): RateLimiter
	return setmetatable({ _buckets = {} :: { [any]: { [any]: Bucket } } }, RateLimiterClass) :: any
end

function RateLimiterClass.Allow(self: any, owner: any, key: any, ratePerSecond: number): boolean
	if ratePerSecond == math.huge then
		return true
	end

	local owned = self._buckets[owner]
	if not owned then
		owned = {}
		self._buckets[owner] = owned
	end

	const now = os.clock()
	local bucket = owned[key]
	if not bucket then
		bucket = { tokens = ratePerSecond, stamp = now }
		owned[key] = bucket
	end

	bucket.tokens = math.min(ratePerSecond, bucket.tokens + (now - bucket.stamp) * ratePerSecond)
	bucket.stamp = now

	if bucket.tokens < 1 then
		return false
	end

	bucket.tokens -= 1
	return true
end

function RateLimiterClass.Remove(self: any, owner: any)
	self._buckets[owner] = nil
end

function RateLimiterClass.Destroy(self: any)
	table.clear(self._buckets)
end

return {
	new = RateLimiterClass.new,
}
