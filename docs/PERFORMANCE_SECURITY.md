# Performance and security guide

For Bao Thy. Rubric: Performance Tuning 3 points, Security Configuration 3 points.
Both are graded on **evidence**: a plan or a number before, a change, and the same plan or number after.

The figures below are from one run on a laptop. They show where to look. Measure again yourself and use your own numbers in the report.

---

# Part 1. Performance

## Load the large dataset

`sql/05_perf_seed.sql` creates 694,785 inventory rows, 36,362 bookings and 20,000 audit rows in about 40 seconds. It **replaces the database**, so stop the app first.

```bash
docker compose up -d --wait mysql
docker compose stop web worker connect
cat sql/01_schema.sql sql/02_seed.sql sql/05_perf_seed.sql sql/03_objects.sql sql/04_security.sql \
  | docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!'
```

On Windows, use Git Bash. `docker compose down -v` followed by `docker compose up -d --wait` brings the small dataset back.

## Where to start

| # | Query | Finding | Suggested work |
|---|---|---|---|
| 1 | `v_booking_detail` (every booking page) | **240 to 290 ms** to read one booking or one guest's bookings. The view groups all of `booking_nights` and `payments` first and filters afterwards. | Rewrite the view, see below. Best before/after story. |
| 2 | Search: open rooms for given nights | 28 ms with `idx_room_avail_date_status`, 246 ms without it (reads all 694,785 rows) | Show both plans. Then try a covering index that also contains `price`. |
| 3 | Find expired holds, runs every minute | 0.01 ms with `idx_bookings_status_hold`, 10 ms without it (full scan) | Show both plans. |
| 4 | One month of `audit_logs` | Reads partition `p2026_12` only, 1 of 19 | Show `partitions` in `EXPLAIN`, compared with a query without a date. |
| 5 | `v_property_catalog` for one property | 23 ms, same cause as number 1 | Rewrite only if you have time; Redis caches this page for 5 minutes. |
| 6 | `v_report_daily_property_revenue` | 0.45 s for 32,256 rows | A date filter belongs in the dashboard query, not in the view. |

`LIKE '%...%'` on the city cannot use an index, but it is not a real problem here: the city filter took 0.6 ms of a 20 ms search. Say so in the report. Knowing what not to optimise is also analysis.

### Number 1: the tested fix

In `sql/03_objects.sql`, remove the two `LEFT JOIN (SELECT ... GROUP BY ...)` blocks `bn_agg` and `pay_agg` from `v_booking_detail` and use these columns instead:

```sql
COALESCE((SELECT GROUP_CONCAT(DISTINCT r.room_number ORDER BY r.room_number SEPARATOR ', ')
          FROM booking_nights bn JOIN rooms r ON r.id = bn.room_id
          WHERE bn.booking_id = b.id), '') AS room_numbers,
COALESCE((SELECT p1.status FROM payments p1
          WHERE p1.booking_id = b.id ORDER BY p1.id DESC LIMIT 1), 'UNPAID') AS payment_status,
COALESCE((SELECT SUM(p1.amount) FROM payments p1
          WHERE p1.booking_id = b.id AND p1.status = 'SUCCEEDED'), 0.00) AS total_paid,
```

A guest's booking list went from 294 ms to 1.3 ms, and these three columns were identical for all 36,362 bookings. Keep the other columns, their names and their order: the web app uses them. Then run `03_objects.sql` and `04_security.sql` again, and the tests.

Why it is faster: the subqueries run only for the bookings that are returned, through `PRIMARY` and `idx_payments_booking_status`.

## How to measure

```sql
EXPLAIN ANALYZE SELECT * FROM v_booking_detail WHERE guest_id = 1500 ORDER BY created_at DESC LIMIT 20;
```

- Run each query a few times and report the median. The first run also reads from disk.
- To show the effect of an index without deleting it, add `IGNORE INDEX (name)` after the table name.
- `EXPLAIN ANALYZE` on a single row by primary key only shows "Rows fetched before execution". Use a list query for plans.
- `EXPLAIN ANALYZE` cannot look inside `CALL`. Copy the `SELECT` out of the procedure.
- Before deleting an index, use the app for a while and then read `sys.schema_unused_indexes`. It counts from the last server start. The indexes on foreign keys must stay.
- `idx_room_types_price_cap` is marked "to be confirmed" in the design document. Check whether any query needs it, then keep it or drop it, and write down why.
- Load tests over HTTP meet the rate limits (300 searches a minute per address, 60 booking requests a minute per user) and Redis hides MySQL behind the cache. Measure SQL directly, or stop Redis with `docker compose stop redis`.

## What to add

- `sql/05_perf.sql`: every measured query, first without and then with the improvement, with a comment on the result.
- Table for the report: query, before, after, factor, why.
- Two or three plans as screenshots, with the important line marked.
- A sentence on cost: each index makes writes slower and uses space (`information_schema.tables.index_length`).

---

# Part 2. Security

## What already exists

| Measure | Where | Evidence for the report |
|---|---|---|
| Five accounts with least privilege | `sql/04_security.sql` | `SHOW GRANTS` and the matrix below |
| App changes data only through procedures | Grants of `vinbnb_app` | `UPDATE bookings` is denied |
| Column privileges: no password, no phone | `GRANT SELECT (id, ...)` on `users` | `SELECT password_hash` is denied |
| Phone encrypted by MySQL, AES-256-CBC, new IV per value | `sp_set_user_phone`, `02_seed.sql` | `HEX(phone_encrypted)`: two users, same number, different bytes |
| Password as bcrypt hash | `web/src/modules/auth.js`, format checked in `sp_register_user` | First characters `$2b$10$` |
| Prepared statements only | `web/src/db/mysql.js` | Injection tests in `web/tests/api.test.js` |
| Role and owner checks, also inside procedures | `web/src/middlewares/auth.js`, `sp_*` | Role tests in `web/tests/api.test.js` |
| Log-in limit, HttpOnly and SameSite cookie, security headers | `web/src` | Test "eleven wrong passwords", browser developer tools |
| Change log written by triggers | `audit_logs` | `/api/admin/audit` |
| Encrypted connection from the app to MySQL | `web/src/config/env.js` | `SHOW STATUS LIKE 'Ssl_cipher'` in an app connection |

## Privilege matrix

Tested by hand on December 24; every row behaved as expected.

| Account | Allowed | Denied |
|---|---|---|
| `vinbnb_app` | `SELECT` on `v_property_catalog`, `CALL sp_create_booking` | `UPDATE bookings`, `UPDATE room_availability`, `SELECT *`, `password_hash` or `phone_encrypted` from `users`, `DELETE FROM audit_logs`, `DROP TABLE`, `CALL sp_refresh_daily_stats` |
| `vinbnb_analyst` | `SELECT` on `v_report_monthly_revenue` | `SELECT` on `bookings` and `users`, `CALL sp_cancel_booking` |
| `vinbnb_staff` | `SELECT email FROM users` | `password_hash`, `payments`, `CALL sp_confirm_payment` |
| `vinbnb_cdc` | `SELECT` on `outbox_events` | `users`, `INSERT` into `consumer_inbox` |
| `vinbnb_admin` | Everything in `vinbnb` | `CREATE USER`, `mysql.user` |

Expected errors: 1142 (table), 1143 (column), 1370 (procedure), 1227 (server privilege).

```bash
docker compose exec -T mysql mysql -h127.0.0.1 -uvinbnb_app -p'Dev_App_2026!' vinbnb \
  -e "UPDATE bookings SET status = 'CONFIRMED' WHERE id = 20"
# ERROR 1142 (42000): UPDATE command denied to user 'vinbnb_app'
```

## What to add, most useful first

1. **Automatic grant tests**, for example `sql/06_tests_security.sh`: run each line of the matrix with its account and print PASS when the expected error number appears. This is the missing evidence for NFR2.
2. **SQL injection, shown side by side.** In a separate demo script, not in the app: the text `' OR 1=1 -- ` in a query built with string concatenation returns all rows, and with a placeholder returns none.
3. **Encrypted connections as a rule.** Add `REQUIRE SSL` to the accounts in `04_security.sql`. The web app already connects with TLS. Debezium must be checked afterwards, because its connector file does not set `database.ssl.mode`.
4. **Definer of the procedures.** All procedures run as `root@localhost`, because root created them. A mistake in one procedure would therefore have root's power. A better definer is a locked account with rights on `vinbnb` only. Try it on a copy first: it touches every object in `03_objects.sql`. If there is no time, describe it as a known risk.
5. **Password lifetime** for the accounts used by people, for example `PASSWORD EXPIRE INTERVAL 90 DAY`.

After changing `04_security.sql`, start from an empty volume and run all tests again.

## Questions to expect

- **Why are passwords not hashed with a MySQL function?** MySQL offers SHA2, which is fast, so stolen hashes can be guessed quickly. bcrypt is slow on purpose and has a salt. MySQL encryption functions are used where they fit: `AES_ENCRYPT` and `RANDOM_BYTES` for phone numbers, which must be readable again.
- **Where is the AES key?** In an environment variable of the web app, never in a table. The value in the repository is for development only.
- **What if the web app is hacked?** The attacker has `vinbnb_app`. They can call the procedures with any user id, because the procedures trust the id they receive. They cannot read password hashes in bulk, change prices or bookings directly, or delete the audit log.
- **What can the CDC account see?** Its table privilege covers only the outbox, but replication privileges read the whole binary log. Its password is as sensitive as the admin one.
