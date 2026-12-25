# Web UI guide

For Quynh Trang. Rubric: End-to-End Testing and Web Integration 4 points (functionality, usability, reliability, analytics, reporting).
The API is ready: [`web/README.md`](../web/README.md) lists every endpoint. The UI is EJS pages plus browser scripts that call it.

## Start

```bash
git fetch && git switch tueanh/erd-backend-core
docker compose up -d --build --wait      # everything, on http://localhost:3000
```

While you work on pages, run the web app outside Docker, so that changes appear after a refresh:

```bash
docker compose stop web
cd web && npm install && npm run dev     # same address, needs Node.js 22
```

This way the app runs without Redis, which is fine: only the cache is missing. Commands need Git Bash on Windows. Log in with `admin@example.com`, `host.hai@example.com` or `guest5@example.com`, password `Vinbnb@123`.

## Pages

The web UI focuses on **two main flows: Guest and Admin** (Staff and Analyst are MySQL-only accounts; no separate Host portal is required — Admin manages properties, rooms, prices and calendar through the `/api/host/*` endpoints, which also work if logged in as a `HOST`). Build them in this order; after step 2 there is already a complete demo.

| Step | Page | Calls (all under `/api`) |
|---|---|---|
| 1 | Log in, register, log out, menu by role | `/auth/*`, `/me` |
| 1 | Search with results | `/search`, `/properties`, `/amenities` |
| 1 | Property page with room types and reviews | `/properties/:id` |
| 1 | Book, then pay with a 15-minute countdown | POST `/bookings`, `/bookings/:id/payments` |
| 1 | My bookings: cancel, review | `/bookings`, `/bookings/:id/cancel`, `/bookings/:id/review` |
| 2 | Admin dashboard: charts, KPI, CSV | `/reports/*` |
| 2 | Admin catalog: list, add, edit and delete properties, room types, rooms | `/host/properties`, `/host/properties/:id`, `/host/room-types/:id`, `/host/rooms/:id` |
| 3 | Admin calendar: nightly prices and closed dates | `/host/properties/:id/calendar`, `/prices`, `/closed` |
| 3 | Admin system: users, audit log, amenities | `/admin/*` |
| 3 | Profile with phone number | `/me`, `/me/phone` |

Charts that match the reports: line for `daily-revenue` (revenue and 7-day average), bars for `monthly-revenue`, horizontal bars for `top-properties`, bars for `occupancy` and `cancellation`.

## Starter code

This pattern was run and works. Install Chart.js once with `npm install chart.js` in `web/`, then rebuild the image with `docker compose up -d --build`.

`web/src/modules/pages.js`, one line per page:

```js
const path = require("node:path");
const express = require("express");

const router = express.Router();
router.use("/vendor", express.static(path.join(__dirname, "../../node_modules/chart.js/dist")));
router.get("/dashboard", (_req, res) => res.render("dashboard", { title: "Dashboard" }));

module.exports = router;
```

In `web/src/app.js`, just before `app.use(notFound);` at the end of the file:

```js
app.use(require("./modules/pages"));
```

`web/views/partials/header.ejs` (and a `footer.ejs` that closes `body` and `html`):

```html
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title><%= title %> | Vinbnb</title>
  <link rel="stylesheet" href="/style.css">
</head>
<body>
```

`web/views/dashboard.ejs`:

```html
<%- include("partials/header") %>
<main>
  <h1>Monthly revenue</h1>
  <p id="message" role="status"></p>
  <canvas id="revenue"></canvas>
  <a href="/api/reports/monthly-revenue?format=csv">Download CSV</a>
</main>
<script src="/vendor/chart.umd.js"></script>
<script type="module" src="/dashboard.js"></script>
<%- include("partials/footer") %>
```

`web/public/api.js`, used by every page:

```js
export async function api(path, { method = "GET", body, headers } = {}) {
  const response = await fetch(`/api${path}`, {
    method,
    headers: { ...(body && { "Content-Type": "application/json" }), ...headers },
    body: body && JSON.stringify(body),
  });
  if (response.status === 401 && location.pathname !== "/login") location.href = "/login";
  if (response.status === 204) return null;
  const result = await response.json();
  if (!response.ok) throw Object.assign(new Error(result.error.message), result.error);
  return result; // { data, meta }
}
```

`web/public/dashboard.js`:

```js
import { api } from "/api.js";

const message = document.querySelector("#message");
try {
  message.textContent = "Loading...";
  const { data } = await api("/reports/monthly-revenue");
  message.textContent = data.length ? "" : "No revenue yet.";
  new Chart(document.querySelector("#revenue"), {
    type: "bar",
    data: {
      labels: data.map((row) => row.year_month_label),
      datasets: [{ label: "Revenue (VND)", data: data.map((row) => row.monthly_revenue) }],
    },
  });
} catch (error) {
  message.textContent = error.message;
}
```

The search and property pages are public. `api()` only redirects to `/login` when an endpoint needs a user.

## Rules that save time

- **No inline scripts and no CDN scripts.** The security headers block `<script>...</script>` with code inside, `onclick="..."` and scripts from other sites. Put scripts in `public/`. Images must also come from our site.
- **Show user text with `<%= %>` or `textContent`**, never with `<%- %>` or `innerHTML`. Otherwise a review can run a script in another user's browser.
- **Idempotency key:** create it when the booking form opens and keep it for every click. Create a new one only for a new booking. Example in `web/README.md`.
- **Decide on `error.code`, show `error.message`.** Useful codes: `ROOM_UNAVAILABLE` (search again), `HOLD_EXPIRED` (book again), `VALIDATION_ERROR` (`details` names the fields), `RATE_LIMITED` (wait).
- **Countdown:** `hold_expires_at` is Vietnam time without a zone. Use `new Date(value.replace(" ", "T") + "+07:00")`.
- **Status after the countdown:** MySQL checks for expired holds every minute, so a booking can still say `PENDING_PAYMENT` shortly after its time. Read it again.
- **Dates:** the check-out day is not a paid night. In `/prices` and `/closed`, both dates are included.
- **Search can be a little old** (up to 30 seconds, usually about one). "Not available any more" at booking time is normal, not a bug.
- **Deleting a property with bookings** makes it `INACTIVE`. Tell the user before they confirm.
- **Hiding a menu item is not security.** The API checks the role anyway.
- Money: `value.toLocaleString("vi-VN") + " ₫"`.

## Usability checklist

- Every page shows loading, empty, error and success states.
- A button is disabled while its request runs.
- Deleting and cancelling ask for confirmation.
- Lists have paging (`meta`), filters and sorting.
- Forms have labels and work with the keyboard; pages work on a phone.
- After an action, the user sees the result without a manual refresh.

## For the report and the demo

- Screenshots: search, booking with countdown, dashboard, host calendar, audit log.
- Demo that shows the core idea: two browsers, two guests, "Entire Pine House" (one room only), the same dates, book at the same time. One wins, the other sees "no room". Then show the event in `docker compose logs -f worker`.
- Second demo: change a price as host, then show who changed it in the audit log as admin.
