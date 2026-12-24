const Redis = require("ioredis");
const { env } = require("../config/env");
const { logger } = require("../shared/logger");

// Redis is optional. When it is down every caller gets an error at once and
// continues without it: MySQL alone keeps the data correct.
const client = env.redisUrl
  ? new Redis(env.redisUrl, {
      enableOfflineQueue: false,
      maxRetriesPerRequest: 0,
      commandTimeout: 200,
      connectTimeout: 1000,
      retryStrategy: (attempt) => Math.min(attempt * 200, 2000),
    })
  : null;

let reported = false;
client?.on("error", () => {
  if (!reported) logger.warn("Redis is unavailable, continuing without it");
  reported = true;
});
client?.on("ready", () => {
  reported = false;
});

async function redis(operation) {
  if (client?.status !== "ready") throw new Error("REDIS_UNAVAILABLE");
  return operation(client);
}

module.exports = { redis, closeRedis: () => client?.disconnect() };
