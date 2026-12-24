const { createHash } = require("node:crypto");
const { readFileSync } = require("node:fs");

const DEV_JWT_SECRET = "dev-only-secret-change-me-please-32chars";
const e = process.env;

const env = {
  port: Number(e.PORT || 3000),
  db: {
    host: e.DB_HOST || "127.0.0.1",
    port: Number(e.DB_PORT || 3307),
    user: e.DB_USER || "vinbnb_app",
    password: e.DB_PASSWORD || "Dev_App_2026!",
    database: e.DB_NAME || "vinbnb",
    // The connection is always encrypted. MySQL creates its own certificate, so
    // the server's identity is only checked when DB_SSL_CA points to its ca.pem.
    ssl: e.DB_SSL_CA ? { ca: readFileSync(e.DB_SSL_CA) } : { rejectUnauthorized: false },
  },
  redisUrl: e.REDIS_URL || "",
  kafkaBrokers: (e.KAFKA_BROKERS || "localhost:9092").split(","),
  jwtSecret: e.JWT_SECRET || DEV_JWT_SECRET,
  jwtHours: 12,
  cookieSecure: e.COOKIE_SECURE === "true",
  // 32 bytes. The default is the key that sql/02_seed.sql used.
  phoneKey: e.PHONE_ENCRYPTION_KEY
    ? Buffer.from(e.PHONE_ENCRYPTION_KEY, "hex")
    : createHash("sha256").update("vinbnb-dev-only-key").digest(),
};

if (env.jwtSecret.length < 32) throw new Error("JWT_SECRET must have at least 32 characters");
if (env.phoneKey.length !== 32) throw new Error("PHONE_ENCRYPTION_KEY must be 64 hex characters");
env.usesDevSecrets = env.jwtSecret === DEV_JWT_SECRET || !e.PHONE_ENCRYPTION_KEY;

module.exports = { env };
