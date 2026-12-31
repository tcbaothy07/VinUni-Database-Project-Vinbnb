# Vinbnb web application

Building pages? Start with [`docs/UI.md`](../docs/UI.md).

Node.js 22 and Express 5. `src/server.js` is the API, `src/worker.js` reads events from Kafka.
Start both with `docker compose up -d --build --wait` in the main folder.

## How it is organised

| Folder | Content |
|---|---|
| `src/modules` | Routes, one file per area. Each route checks its input, calls a procedure or reads a view, and answers. |
| `src/db` | `query()` for reading, `call()` for procedures; turns MySQL errors into HTTP answers |
| `src/infra` | Redis client, lock and cache |
| `src/middlewares` | Log-in, roles, input checks, rate limits, errors |
| `views`, `public` | Web UI: EJS pages, CSS and browser scripts. Files in `public` are served at `/`. |
| `tests` | API tests against the running system |

Business rules are in MySQL, not here. The app logs in as `vinbnb_app`, which can only call procedures and read some views.

## Conventions

- Success: `{ "data": ... }`, lists also have `meta` (`page`, `limit`, `total`, `pages`). Error: `{ "error": { "code", "message", "details" } }`.
- Dates are `YYYY-MM-DD`, times are Vietnam time, money is VND as a number.
- Log-in sets the cookie `vinbnb_token` (HttpOnly, SameSite=Strict), so `fetch("/api/me")` just works in the browser. Tools can send `Authorization: Bearer <token>` instead.
- Bodies are JSON. HTML forms without JavaScript are not supported.
- `401` not logged in, `403` wrong role or owner, `404` not found, `409` conflict with the current state, `422` invalid input, `429` too many requests, `503` database busy.

## Booking from the browser

Create the key when the booking form opens, not on every click. Then a double click or a repeated request returns the same booking.

```js
const key = crypto.randomUUID();           // once per booking attempt
button.onclick = () => fetch("/api/bookings", {
  method: "POST",
  headers: { "Content-Type": "application/json", "Idempotency-Key": key },
  body: JSON.stringify({ roomTypeId: 1, checkIn: "2027-01-10", checkOut: "2027-01-12", guestCount: 2 }),
});
```

`201` = created, `200` = this key was already used and here is that booking, `409 IDEMPOTENCY_KEY_REUSED` = same key with other details, `409 ROOM_UNAVAILABLE` = no room left.

## Endpoints

All paths start with `/api`.

| Method and path | Who | Input |
|---|---|---|
| POST `/auth/register` | everyone | `fullName`, `email`, `password` (8 characters or more) |
| POST `/auth/login`, POST `/auth/logout` | everyone | `email`, `password` |
| GET `/me`, PUT `/me/phone` | logged in | `phone` (or null) |
| GET `/properties` | everyone | `q`, `city`, `sort`, `page`, `limit` |
| GET `/properties/:id`, GET `/amenities` | everyone | |
| GET `/search` | everyone | `checkIn`, `checkOut`, `city`, `guests`, `minPrice`, `maxPrice`, `sort`, `page`, `limit` |
| POST `/bookings` | logged in | header `Idempotency-Key`; `roomTypeId`, `checkIn`, `checkOut`, `guestCount` |
| GET `/bookings`, GET `/bookings/:id` | own | `status`, `page`, `limit` |
| POST `/bookings/:id/payments` | own | `amount` = `total_amount`, `method` |
| POST `/bookings/:id/cancel` | own | `reason` |
| POST `/bookings/:id/review` | own, completed | `rating` 1 to 5, `comment` |
| GET `/host/properties` | HOST, ADMIN | `q`, `city`, `status`, `sort`, `page`, `limit` |
| POST `/host/properties` | HOST, ADMIN | `name`, `city`, `address`, `description`, `status` |
| GET `/host/properties/:id` | owner, ADMIN | returns room types, rooms and amenities too, also when INACTIVE |
| PATCH, DELETE `/host/properties/:id` | owner, ADMIN | any of the fields above |
| PUT, DELETE `/host/properties/:id/amenities/:amenityId` | owner, ADMIN | |
| POST `/host/properties/:id/room-types` | owner, ADMIN | `name`, `capacity`, `basePrice`, `description` |
| PATCH, DELETE `/host/room-types/:id` | owner, ADMIN | any of the fields above |
| PUT `/host/room-types/:id/prices` | owner, ADMIN | `startDate`, `endDate` (included), `price` |
| POST `/host/properties/:id/rooms` | owner, ADMIN | `roomTypeId`, `roomNumber` |
| PATCH, DELETE `/host/rooms/:id` | owner, ADMIN | `roomNumber` |
| PUT `/host/rooms/:id/closed` | owner, ADMIN | `startDate`, `endDate` (included), `closed` |
| GET `/host/properties/:id/calendar` | owner, ADMIN | `from`, `to` (63 days at most) |
| GET `/host/properties/:id/bookings` | owner, ADMIN | `page`, `limit` |
| GET `/admin/users` | ADMIN | `q` (name or e-mail), `role`, `status`, `sort`, `page`, `limit` |
| PATCH `/admin/users/:id` | ADMIN | `role`, `status` |
| POST `/admin/amenities`, PATCH, DELETE `/admin/amenities/:id` | ADMIN | `code`, `name`, `icon` |
| GET `/admin/audit` | ADMIN | `table`, `recordId`, `page`, `limit` |
| GET `/reports/:name` | ADMIN; HOST for own properties | `format` = `json` or `csv` |

Sort values: `price_asc`, `price_desc`, `rating_desc`, `name_asc`; for `/host/properties` `newest`, `name_asc`, `city_asc`, `price_asc`, `rating_desc`; for `/admin/users` `id`, `name_asc`, `newest`.
Reports for ADMIN only: `daily-revenue`, `monthly-revenue`, `annual-revenue`. For HOST too: `property-revenue`, `occupancy`, `cancellation`, `top-properties`.

## Tests

`npm test` needs the running system on `localhost:3000` and `localhost:3307`. The tests write to the development database: they cancel their bookings but leave some test accounts behind. `docker compose down -v` gives a clean start.

`npm run test:race` calls the booking procedures directly in MySQL: 50 parallel requests for the same stay (4 situations, 20 rounds each), the same request 10 times, and 40 payments at the moment the hold ends. It takes about two minutes and ends with `All concurrency tests passed.` Set `RACE_ROUNDS=5` for a quick run.

## Known limits

- Payment and e-mail are simulated.
- Logging out clears the cookie. A copied token stays valid until it expires (12 hours) or the account is blocked.
- The connection to MySQL is encrypted, but the server certificate is only checked when `DB_SSL_CA` is set.
- An e-mail service would have to use the event id to avoid a second e-mail, because a crash can happen after sending and before the inbox row is saved.
