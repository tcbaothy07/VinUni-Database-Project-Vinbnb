// The tests talk to the running system: docker compose up -d --build --wait
const jwt = require("jsonwebtoken");
const { env } = require("../src/config/env");

const BASE = process.env.API_URL || "http://localhost:3000/api";

// Ids come from sql/02_seed.sql
const ADMIN = 1, HOST = 2, OTHER_HOST = 4, GUEST = 5, OTHER_GUEST = 6, BLOCKED = 12;
const LAST_ROOM_TYPE = 7; // one single room, owned by OTHER_HOST

const tokenFor = (id) => jwt.sign({}, env.jwtSecret, { subject: String(id), expiresIn: "1h" });

async function api(method, path, { as, body, headers } = {}) {
  const response = await fetch(BASE + path, {
    method,
    headers: {
      ...(body && { "content-type": "application/json" }),
      ...(as && { authorization: `Bearer ${tokenFor(as)}` }),
      ...headers,
    },
    body: body && JSON.stringify(body),
  });
  const text = await response.text();
  const isJson = response.headers.get("content-type")?.includes("json");
  return { status: response.status, headers: response.headers, body: isJson ? JSON.parse(text) : text };
}

// "YYYY-MM-DD" in Vietnam, `days` from today
const day = (days) => new Date(Date.now() + 7 * 3_600_000 + days * 86_400_000).toISOString().slice(0, 10);

module.exports = { api, day, tokenFor, ADMIN, HOST, OTHER_HOST, GUEST, OTHER_GUEST, BLOCKED, LAST_ROOM_TYPE };
