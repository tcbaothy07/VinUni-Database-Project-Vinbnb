const path = require("node:path");
const cookieParser = require("cookie-parser");
const express = require("express");
const helmet = require("helmet");
const pinoHttp = require("pino-http");
const { env } = require("./config/env");
const { query } = require("./db/mysql");
const { redis } = require("./infra/redis");
const { errorHandler, notFound } = require("./middlewares/errors");
const { logger } = require("./shared/logger");

const app = express();
app.use(pinoHttp({ logger, autoLogging: { ignore: (req) => req.url === "/health" } }));
// Scripts and data only from this site: no inline scripts and no CDN.
// The two HTTPS-only rules are switched on together with the secure cookie.
app.use(helmet({
  strictTransportSecurity: env.cookieSecure,
  contentSecurityPolicy: { directives: { upgradeInsecureRequests: env.cookieSecure ? [] : null } },
}));
app.use(express.json({ limit: "50kb" }));
app.use(cookieParser());

// Healthy = MySQL answers. Redis is only reported, because the app works without it.
app.get("/health", async (_req, res) => {
  await query("SELECT 1");
  const cache = await redis((r) => r.ping()).then(() => "up", () => "down");
  res.json({ status: "ok", mysql: "up", redis: cache });
});

app.use("/api", (_req, res, next) => {
  res.set("Cache-Control", "no-store");
  next();
});
app.use("/api", require("./modules/auth"));
app.use("/api", require("./modules/catalog"));
app.use("/api", require("./modules/bookings"));
app.use("/api", require("./modules/host"));
app.use("/api", require("./modules/admin"));
app.use("/api", require("./modules/reports").router);
app.use("/api", notFound);

// Web UI: EJS pages go in views/, CSS and browser scripts in public/
app.set("view engine", "ejs");
app.set("views", path.join(__dirname, "../views"));
app.use(express.static(path.join(__dirname, "../public")));

app.use(require("./modules/pages"));
app.use(notFound);
app.use(errorHandler);

module.exports = { app };
