const { createHash } = require("node:crypto");
const { redis } = require("./redis");

// Each group has a version number that is part of every key. Raising it makes
// all old entries of the group unreachable; they disappear when their TTL ends.
// A slow reader that loaded old data can only write it under the old version.
const versionKey = (group) => `vinbnb:cache:${group}:version`;
const running = new Map();

async function remember(group, params, ttlSeconds, load) {
  const hash = createHash("sha256").update(JSON.stringify(params)).digest("hex");
  let key;
  try {
    const version = (await redis((r) => r.get(versionKey(group)))) || "0";
    key = `vinbnb:cache:${group}:v${version}:${hash}`;
    const saved = await redis((r) => r.get(key));
    if (saved) return { value: JSON.parse(saved), hit: true };
  } catch {
    key = undefined; // no Redis: read MySQL
  }

  // Requests for the same missing entry share one database query
  const flight = key || `${group}:${hash}`;
  if (!running.has(flight)) {
    const task = (async () => {
      const value = await load();
      if (key) await redis((r) => r.set(key, JSON.stringify(value), "EX", ttlSeconds)).catch(() => {});
      return value;
    })().finally(() => running.delete(flight));
    running.set(flight, task);
  }
  return { value: await running.get(flight), hit: false };
}

// Throws when Redis is down, so the event worker can retry.
async function invalidate(...groups) {
  for (const group of groups) await redis((r) => r.incr(versionKey(group)));
}

module.exports = { remember, invalidate };
