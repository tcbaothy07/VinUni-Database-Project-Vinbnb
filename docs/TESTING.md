# Testing guide

## Run all tests

From a clean database, in this order. Commands need Git Bash on Windows.

```bash
docker compose down -v && docker compose up -d --build --wait
for f in 06_tests_part2 06_tests_schema; do
  docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!' -t vinbnb < sql/$f.sql
done
bash sql/06_tests_security.sh
cd web && npm install && npm test
npm run test:race
```

Expected: 20, 46, 55 and 52 passed, then `All concurrency tests passed.`

## What is covered

| Requirement | Evidence | Status |
|---|---|---|
| FR1 accounts and roles | `web/tests/api.test.js` "accounts", "roles" | done |
| FR2, FR3 catalog, prices, closed dates | `api.test.js` "catalog and inventory"; T12 | done |
| FR4 booking, payment, expiry, cancellation | `web/tests/booking.test.js`; part 2 tests, for example T3 and T11 | done |
| FR5 reviews | T8 | done |
| FR6 reports and CSV | `api.test.js` "reports"; T14 | done |
| FR7 audit | T13; `api.test.js` role change | done |
| FR8, NFR7 events processed once | Checked by hand, see below | write down again with screenshots |
| NFR1 last room | `booking.test.js` "50 guests"; `web/tests/race.js` (80 rounds, repeated requests, late payments) | done |
| NFR2 grants, roles, encryption, injection | `sql/06_tests_security.sh` (55 passed) | done |
| NFR3 performance | `sql/05_perf_seed.sql` and `sql/05_perf.sql` are ready | run on 700k dataset and record timings |
| NFR4 constraints and foreign keys | `sql/06_tests_schema.sql` | done |
| NFR5 fresh clone starts | `docker compose up` from an empty volume | **repeat on another computer** (everyone) |
| NFR6 browser flows | | **missing** (Quynh Trang) |

## Failure tests to repeat for the report

| Action | Command | Expected |
|---|---|---|
| Redis stops | `docker compose stop redis`, then `npm test` | All tests still pass |
| Debezium stops | `docker compose stop connect`, make a booking, `docker compose start connect` | The event appears in `docker compose logs worker` later |
| Events arrive twice | Stop the worker, reset the group as below, start the worker | "Duplicate event skipped" for every old event |

```bash
docker compose stop worker
docker compose exec kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server kafka:9092 \
  --group vinbnb-notification --topic vinbnb.booking.events --reset-offsets --to-earliest --execute
docker compose start worker && docker compose logs -f worker
```

If the reset says that the group is still active, wait a minute and try again.

## Browser tests to write

1. Guest: search, book, pay, see `CONFIRMED`, cancel, see `CANCELLED`.
2. Guest: click "Book" twice quickly; "My bookings" shows one booking.
3. Two guests book the last room; one sees a clear message.
4. Guest: review a completed stay; a second review is refused.
5. Host: add property, room type and room; find it in the search; change a price; close a date; delete.
6. Host: open another host's property by its address; access is refused.
7. Admin: change a role; the audit log shows who did it.
8. Dashboard: a number on the page equals the same number in the CSV and in the view.

Playwright can automate these. A table with steps, expected result, actual result and a screenshot is also accepted evidence.

## Rules

- A test that fails is reported with its output, not deleted.
- After changing SQL, run everything again from an empty volume.
- Do not run `npm test` during a demo: it creates accounts and bookings.
- The final report should also say what changed because of the peer feedback (Activity 5).
