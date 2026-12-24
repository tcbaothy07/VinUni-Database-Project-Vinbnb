const { app } = require("./app");
const { env } = require("./config/env");
const { pool } = require("./db/mysql");
const { closeRedis } = require("./infra/redis");
const { logger } = require("./shared/logger");

if (env.usesDevSecrets) logger.warn("Development secrets are in use. Set JWT_SECRET and PHONE_ENCRYPTION_KEY.");
const server = app.listen(env.port, (error) => {
  if (error) throw error;
  logger.info({ port: env.port }, "Vinbnb API is listening");
});

for (const signal of ["SIGTERM", "SIGINT"]) {
  process.once(signal, () => server.close(async () => {
    closeRedis();
    await pool.end();
  }));
}
