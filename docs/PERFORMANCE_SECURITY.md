# Performance and security

Final results of the performance tuning and the security configuration. Author: Tran Cao Bao Thy.

---

## Part 1. Performance

Measured on MySQL 8.4.2 (2 CPU cores, default buffer pool of 128 MB) with 1,527 rooms, 694,785 inventory rows, 36,362 bookings and 20,000 audit entries. Time is the median of 7 runs. Speed-ups are calculated from the unrounded times.

| Query | Change | Rows read | Time (ms) | Speed-up |
|---|---|---|---|---|
| Find free rooms, 3 nights | Covering index `idx_room_avail_date_status` | 699,046 → 14,910 | 189.9 → 7.6 | 25x |
| Complete search procedure | Same index | 726,015 → 36,632 | 197.6 → 21.9 | 9x |
| Bookings of one guest | Rewritten view `v_booking_detail` | 128,862 → 160 | 165.1 → 0.6 | 260x |
| Find expired holds | Index `idx_bookings_status_hold` | 36,365 → 1 | 6.5 → 0.05 | 140x |
| Audit log of one month | Date range, so 1 of 19 partitions is read | 20,039 → 1,281 | 3.3 → 0.5 | 6x |
| Daily revenue, 90 days | Summary table `daily_property_stats` | 271,170 → 32,349 | 89.1 → 42.9 | 2x |

**Costs**

- The covering index takes 37.5 MB; the table takes 72.6 MB.
- One booking with its cancellation takes 2.74 ms with the covering index and 2.57 ms without it.
- Reading all bookings at once through the new view is slower: 690 ms instead of 348 ms. The pages only ask for the bookings of one guest or one property.

**Not used**

- Partitions for `room_availability`: MySQL does not allow them on a table with foreign keys (error 1506).
- `idx_room_types_price_cap`: no query in the tests read it, so it can be removed.

### Measure again

This **replaces the database** with the large dataset. On Windows, use Git Bash.

```bash
docker compose up -d --wait mysql
docker compose stop web worker connect
cat sql/01_schema.sql sql/02_seed.sql sql/05_perf_seed.sql sql/03_objects.sql sql/04_security.sql \
  | docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!'
docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!' -t vinbnb < sql/05_perf.sql
```

`docker compose down -v` followed by `docker compose up -d --wait` brings the small dataset back.

---

## Part 2. Security

| Measure | Where |
|---|---|
| Five MySQL accounts with least privilege | `sql/04_security.sql` |
| The website changes business data only through procedures | Grants of `vinbnb_app` |
| No access to password hashes and phone numbers | Column-level `SELECT` on `users` |
| Role and owner checks in the web server and again in the procedures | `web/src/middlewares/auth.js`, `sp_*` |
| Passwords hashed with bcrypt | `web/src/modules/auth.js`, format checked in `sp_register_user` |
| Phone numbers encrypted with AES-256-CBC and a new IV for each value | `sp_set_user_phone` |
| Prepared statements only | `web/src/db/mysql.js`; comparison in `sql/07_demo_injection.sql` |
| Encrypted connections required, except for `vinbnb_cdc` | `REQUIRE SSL` in `sql/04_security.sql` |
| Passwords of the accounts used by people expire after 90 days; 5 failed logins lock them for a day | `sql/04_security.sql` |
| At most 10 login attempts per account in 15 minutes; HttpOnly and SameSite cookie | `web/src` |
| Changes logged by triggers | `audit_logs` |

### Privilege matrix

`bash sql/06_tests_security.sh` checks the accounts, roles, encryption and injection: **55 of 55 passed**.

| Account | Allowed, for example | Denied, for example |
|---|---|---|
| `vinbnb_app` | `SELECT` on `v_property_catalog`, `CALL sp_create_booking` | `UPDATE bookings`, `password_hash` or `phone_encrypted` from `users`, `DELETE FROM audit_logs` |
| `vinbnb_analyst` | `SELECT` on `v_report_monthly_revenue` | `SELECT` on `bookings` and `users`, `CALL sp_cancel_booking` |
| `vinbnb_staff` | `SELECT email FROM users`, catalog procedures | `password_hash`, `payments`, `CALL sp_confirm_payment` |
| `vinbnb_cdc` | `SELECT` on `outbox_events` | `users`, `INSERT` into `consumer_inbox` |
| `vinbnb_admin` | Everything in `vinbnb` | `CREATE USER`, `mysql.user` |

MySQL answers with error 1142 (table), 1143 (column), 1370 (procedure) or 1227 (server privilege).

### Known risks

- The procedures trust the user id they receive, so an attacker who controlled the whole web server could act as another user.
- All procedures belong to `root`. A locked account with rights on `vinbnb` only would be safer.
- The AES key is sent to MySQL with each call and would appear in the general query log, which is off by default.
- `vinbnb_cdc` can read the whole binary log and does not require an encrypted connection yet.
- All passwords and keys in this repository are for development only.
