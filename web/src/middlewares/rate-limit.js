const { redis } = require("../infra/redis");
const { AppError } = require("../shared/app-error");

const HIT = `local n = redis.call('INCR', KEYS[1])
if n == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end
return {n, redis.call('TTL', KEYS[1])}`;

const local = new Map(); // used only while Redis is down

function hitLocal(key, seconds) {
  const now = Date.now();
  if (local.size > 10_000) local.clear();
  let entry = local.get(key);
  if (!entry || entry.until <= now) local.set(key, (entry = { count: 0, until: now + seconds * 1000 }));
  entry.count += 1;
  return [entry.count, Math.ceil((entry.until - now) / 1000)];
}

const keyOf = (name, subject) => `vinbnb:rate:${name}:${subject}`;

// At most `limit` requests per `seconds` for each subject (IP, user, e-mail).
function rateLimit(name, limit, seconds, subject = (req) => req.ip) {
  return async (req, res, next) => {
    const key = keyOf(name, subject(req));
    let count, wait;
    try {
      [count, wait] = await redis((r) => r.eval(HIT, 1, key, seconds));
    } catch {
      [count, wait] = hitLocal(key, seconds);
    }
    if (count <= limit) return next();
    res.set("Retry-After", String(wait));
    throw new AppError(429, "RATE_LIMITED", "Too many requests. Please wait and try again.");
  };
}

async function resetRateLimit(name, subject) {
  local.delete(keyOf(name, subject));
  await redis((r) => r.del(keyOf(name, subject))).catch(() => {});
}

module.exports = { rateLimit, resetRateLimit };
