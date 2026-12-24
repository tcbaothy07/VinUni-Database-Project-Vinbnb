const { randomUUID } = require("node:crypto");
const { setTimeout: sleep } = require("node:timers/promises");
const { redis } = require("./redis");

const TTL_MS = 10_000;
const WAIT_MS = 3_000;

// Delete the lock only if it is still ours: it may have expired and been taken.
const RELEASE = `if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1]) else return 0 end`;

// Runs `work` while holding a distributed lock.
//
// This lock only keeps crowds away from MySQL: guests who want the same room
// type queue here instead of each holding a database connection. It is NOT what
// prevents double booking. When Redis is down, the lock expires too early or the
// wait is too long, the request simply goes on to MySQL, where the row locks
// inside sp_create_booking still allow exactly one winner.
async function withLock(name, work) {
  const key = `vinbnb:lock:${name}`;
  const token = randomUUID();
  const deadline = Date.now() + WAIT_MS;
  let locked = false;

  try {
    while (!locked && Date.now() < deadline) {
      locked = Boolean(await redis((r) => r.set(key, token, "PX", TTL_MS, "NX")));
      if (!locked) await sleep(10 + Math.random() * 20);
    }
  } catch {
    // no Redis
  }
  if (!locked) return work();

  try {
    return await work();
  } finally {
    await redis((r) => r.eval(RELEASE, 1, key, token)).catch(() => {});
  }
}

module.exports = { withLock };
