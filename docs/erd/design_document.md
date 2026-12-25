# Overview

Vinbnb is a booking and property management system for small hotels and homestays. Hosts and administrators manage properties, rooms, nightly prices and closed dates. Guests search for a room, hold it for 15 minutes, pay (simulated), and review the stay afterwards.

One question shapes the whole database: **how can many guests compete for the last room without it being sold twice?** The answer is a table with one row per physical room per night. Booking a stay means locking and updating those rows inside one transaction.

This document covers the database design and the project plan. It matches the scripts in the `sql/` folder of the repository, which were run on MySQL 8.4 before this document was built.

| Item | Value |
|---|---|
| Database | MySQL 8.4, InnoDB, `utf8mb4` |
| Size of the design | 15 tables, 108 columns, 14 foreign keys, 17 CHECK constraints, 10 views |
| Repository | <https://github.com/tcbaothy07/VinUni-Database-Project-Vinbnb> |
| Schema script | `sql/01_schema.sql` (reproduced in Appendix B) |

# Requirements

## Actors

| Actor | Access channel | What they do |
|---|---|---|
| Guest | Web portal & API | Searches, books, pays (simulated), cancels, and reviews completed stays |
| Admin | Web portal & API | Manages properties, rooms, prices, amenities, users and roles; views the audit log and system-wide reports |
| Host | Database role & API | Owns properties in the schema (`HOST` role); ownership is enforced in every management procedure |
| Staff / Analyst | MySQL accounts only (no web portal) | Least-privilege database accounts: `vinbnb_staff` manages catalog via procedures; `vinbnb_analyst` reads reporting views only |

## Functional requirements

| ID | Area | What the system does | Main tables |
|---|---|---|---|
| FR1 | Authentication and roles | Register, log in, log out. Each user has one role: GUEST, HOST or ADMIN. Hosts manage only their own properties. | `users`, `properties` |
| FR2 | Catalog management | Create, read, update, delete, search, filter, sort and paginate properties, room types, rooms and amenities | `properties`, `room_types`, `rooms`, `amenities`, `property_amenities` |
| FR3 | Inventory and pricing | Generate 365 days of availability per room, set nightly prices, close dates for maintenance | `room_availability` |
| FR4 | Booking | Search by city, dates and guests; 15-minute hold; simulated payment; automatic expiry; a repeated click never books twice; no cancellation from the check-in day | `bookings`, `booking_nights`, `room_availability`, `payments` |
| FR5 | Reviews | A guest can review only their own completed stay, once | `reviews` |
| FR6 | Analytics | Daily, monthly and annual revenue, occupancy, average daily rate (ADR), cancellation rate, top properties | `daily_property_stats`, 7 reporting views |
| FR7 | Audit | Changes to bookings, payments, prices and user roles are logged with who, when, old and new values | `audit_logs` |
| FR8 | Event pipeline | Booking and payment events go to an outbox, are captured by Debezium, sent to Kafka, and take effect once | `outbox_events`, `consumer_inbox` |

## Non-functional requirements

| ID | Quality | How it is measured |
|---|---|---|
| NFR1 | Consistency | 50 parallel requests for the last room give exactly 1 success |
| NFR2 | Security | Allow/deny test matrix per MySQL account; SQL injection tests |
| NFR3 | Performance | `EXPLAIN ANALYZE` and timings before and after tuning on about 700,000 inventory rows |
| NFR4 | Integrity | A test for every constraint, foreign key and trigger |
| NFR5 | Reproducibility | Fresh clone, `docker compose up`, numbered SQL scripts |
| NFR6 | Usability | Guest and admin web flows work cleanly in a web browser (with host ownership enforced at the API/DB layer) |
| NFR7 | Event reliability | A rollback leaves no event; a replayed event is processed once |

::: land
# Entity-relationship model

## Conceptual ERD

{{figure:01-er-overview|Conceptual ERD: ten core entities and their twelve relationships.}}

:::

## Entities

| Entity | What one row means | Candidate keys |
|---|---|---|
| `users` | One account, with exactly one role | `id`; `email` |
| `properties` | One hotel or homestay owned by a host | `id` |
| `amenities` | One facility in the shared list, such as Wi-Fi | `id`; `code`; `name` |
| `property_amenities` | One property has one amenity | (`property_id`, `amenity_id`) |
| `room_types` | One category of room inside a property, with capacity and base price | `id`; (`property_id`, `name`) |
| `rooms` | One physical room with a door number | `id`; (`property_id`, `room_number`) |
| `room_availability` | One physical room on one night: its price and whether it can be sold | (`room_id`, `stay_date`) |
| `bookings` | One reservation by one guest for one room type and one date range | `id`; `booking_code`; (`user_id`, `idempotency_key`) when present |
| `booking_nights` | One night of a booking: which room, and the price agreed at that time | (`booking_id`, `stay_date`) |
| `payments` | One payment attempt, successful or not | `id`; `transaction_ref` when present |
| `reviews` | The review of one completed booking | `id`; `booking_id` |
| `daily_property_stats` | Totals of one property on one day, for dashboards | (`property_id`, `stat_date`) |
| `audit_logs` | One recorded change to one row | `id` (stored key adds `changed_at`) |
| `outbox_events` | One business event waiting to be published | `event_id`; (`aggregate_type`, `aggregate_id`, `aggregate_version`) |
| `consumer_inbox` | One event already handled by one consumer | (`consumer_name`, `event_id`) |

## Relationships

`RESTRICT` protects history: the parent cannot be deleted while children exist. `CASCADE` is used only for rows that mean nothing without their parent. Every foreign key keeps the default `ON UPDATE NO ACTION`, because surrogate keys never change.

| # | Relationship | Cardinality | ON DELETE | Business reason |
|---|---|---|---|---|
| 1 | `users` hosts `properties` | 1 to 0..N | RESTRICT | A property has one responsible host. A host account with listings is blocked, not deleted. |
| 2 | `users` makes `bookings` | 1 to 0..N | RESTRICT | A booking belongs to one guest. Booking history must keep its owner. |
| 3 | `properties` has `amenities` | M to N | CASCADE from the property, RESTRICT from the amenity | A property has many amenities, and Wi-Fi exists in many properties. Removing a property removes its links. An amenity in use cannot be removed. |
| 4 | `properties` offers `room_types` | 1 to 0..N | CASCADE | "Deluxe" in one hotel is not "Deluxe" in another, so a type belongs to one property. |
| 5 | `room_types` groups `rooms` | 1 to 0..N | RESTRICT | Several physical rooms share one description and base price. |
| 6 | `room_types` is sold as `bookings` | 1 to 0..N | RESTRICT | The guest chooses a type; the system assigns the room. |
| 7 | `rooms` opens `room_availability` | 1 to 0..N | CASCADE | Inventory rows are generated from the room and have no meaning without it. |
| 8 | `bookings` holds `room_availability` | 0..1 to 0..N | RESTRICT | A room-night has no booking or one booking, never two. A cancelled booking holds none. |
| 9 | `bookings` is priced by `booking_nights` | 1 to 1..N | RESTRICT | A stay has at least one night. This is the financial record. |
| 10 | `rooms` is used in `booking_nights` | 1 to 0..N | RESTRICT | A room that was ever booked stays in the database. |
| 11 | `bookings` is paid by `payments` | 1 to 0..N | RESTRICT | A payment can fail and be tried again, so there can be many attempts. |
| 12 | `bookings` is reviewed in `reviews` | 1 to 0..1 | RESTRICT | One stay gives at most one review, enforced by `uq_reviews_booking`. |
| 13 | `properties` is summarised in `daily_property_stats` | 1 to 0..N | CASCADE | The statistics can be calculated again at any time. |

Deleting a property therefore cascades to its room types, but stops as soon as it meets a room or a booking. `sp_delete_property` handles both cases: a property with bookings becomes `INACTIVE`; one without bookings is deleted with its rooms.

The minimum of one night in relationship 9 cannot be expressed with a foreign key. `sp_create_booking` guarantees it by writing the booking and its nights in one transaction.

# Physical schema by domain

Figures 2 to 5 on the next pages show every column of every table. They are generated from the live database (`information_schema`), so they match the DDL in Appendix B.

## Catalog (Figure 2)

The foreign key from `rooms` to `room_types` uses two columns, (`room_type_id`, `property_id`). With a single-column key, a room in Hotel A could point to a room type of Hotel B. With the composite key, MySQL rejects that row.

## Accounts, bookings and payments (Figure 3)

- `email` uses the collation `utf8mb4_0900_ai_ci`, so `Lan@example.com` and `lan@example.com` count as the same account.
- `password_hash` holds a bcrypt hash. `phone_encrypted` holds a random 16-byte IV followed by AES-256-CBC ciphertext, which is why it is `VARBINARY`.
- `event_version` increases on every status change and becomes the version of the event in the outbox.

## Room-night inventory (Figure 4)

The two tables look similar but answer different questions:

| | `room_availability` | `booking_nights` |
|---|---|---|
| Question | Can this room be sold on this night, and for how much? | What did this guest agree to pay for this night? |
| Changes | Yes: price, status, booking | Never after the booking is created |
| After a cancellation | The row returns to `OPEN` | The row stays as history |
| Same room and night twice? | Impossible (primary key) | Possible, after a cancellation and a new booking |

## Events, audit and reporting (Figure 5)

`audit_logs`, `outbox_events` and `consumer_inbox` have no foreign keys. They describe rows of many tables, and they must survive when those rows change. `consumer_inbox.event_id` has no foreign key to `outbox_events`, because old outbox rows may be deleted while the inbox must still remember that the event was processed.

::: land
{{figure:02-schema-catalog|Catalog: properties, amenities, room types and rooms.}}

:::

::: land
{{figure:03-schema-booking|Accounts, bookings, payments and reviews.}}

:::

::: land
{{figure:04-schema-inventory|Inventory: the current state and the price history of each room-night.}}

:::

::: land
{{figure:05-schema-events|Supporting tables: outbox, inbox, audit log and daily statistics.}}

:::

# Business rules

{{figure:06-booking-state|Booking status and its effect on the room-nights.}}

Rules are enforced at the lowest level that can express them. A CHECK or a key cannot be bypassed by any program; a procedure can only protect the callers that use it.

| Rule | Enforced by | Level |
|---|---|---|
| A room-night is sold to at most one booking | `room_availability` primary key with a single `booking_id`, plus row locks in `sp_create_booking` | Key and transaction |
| A held or booked night always has a booking; an open or closed night never has one | `chk_room_avail_booking_status` | CHECK |
| A booking uses one room per night | `booking_nights` primary key (`booking_id`, `stay_date`) | Key |
| Check-out is after check-in | `chk_bookings_dates` | CHECK |
| A pending booking always has an expiry time, so no room is held forever | `chk_bookings_pending_hold` | CHECK |
| A booking is paid at most once, but may fail many times | `uq_payments_one_settled` | Unique index |
| One request creates at most one booking, even when it is sent twice | `uq_bookings_user_idempotency`, and a lock on the guest's `users` row in `sp_create_booking` | Unique index and transaction |
| A settled payment has a payment time | `chk_payments_paid_at` | CHECK |
| A room cannot use another property's room type | Composite foreign key | Foreign key |
| A stay has at most one review, rated 1 to 5 | `uq_reviews_booking`, `chk_reviews_rating` | Key and CHECK |
| Only a completed stay can be reviewed | `trg_reviews_before_insert` | Trigger |
| Only the transitions in the status figure are allowed | `trg_bookings_before_update` | Trigger |
| No cancellation of a confirmed booking from the check-in day | The same trigger, and `sp_cancel_booking` | Trigger |
| Guests fit the room, the payment equals the total, a host edits only their own property | Stored procedures | Procedure |
| The nights of a booking use rooms of the booked type | `sp_create_booking` | Procedure |

## How double booking is prevented

Example: a guest wants December 20 to 22, which is two nights.

| Room | Dec 20 | Dec 21 | Bookable? |
|---|---|---|---|
| Room A | OPEN | HELD | No, one night is missing |
| Room B | OPEN | OPEN | Yes, the same room is open on every night |

1. `sp_create_booking` first locks the row of the requested room type, so competing bookings for that type run one after the other. It releases overdue holds for these dates, then goes through the rooms in `id` order and locks the needed nights with `SELECT ... FOR UPDATE`. This fixed order avoids deadlocks between competing bookings.
2. It picks the first room that is `OPEN` on every night, inserts the booking, and updates the rows to `HELD` with the condition `status = 'OPEN'`.
3. If the number of changed rows differs from the number of nights, everything is rolled back.
4. A second guest waits for the lock, then finds no open room and receives `ROOM_UNAVAILABLE`.

We tested this design with 50 guests booking the last room at the same time through the web API: 1 succeeded and 49 received `ROOM_UNAVAILABLE`. The result is the same with and without Redis.

## How a repeated request is handled

A guest may click "Book" twice, or the browser may repeat a request after a network error. The web application sends an `idempotency_key`, a random text created once for each booking attempt.

1. `sp_create_booking` first locks the guest's row in `users`, so two requests of the same guest run one after the other.
2. If a booking with this key exists and has the same room type, dates and number of guests, the procedure returns that booking and creates nothing.
3. If the details are different, it answers `IDEMPOTENCY_KEY_REUSED`.

The unique index alone is not enough. For the last room, the second request would find no open room and answer `ROOM_UNAVAILABLE`, although the first request had succeeded. The lock and the check before the room search prevent this. The key belongs to one guest, so two guests can use the same text. It is NULL for bookings created by SQL scripts.

# Normalization to Third Normal Form

## Definitions used

- **1NF**: every value is atomic, there are no repeating groups, and each row has a key.
- **2NF**: 1NF, and no non-key attribute depends on only part of a candidate key.
- **3NF**: 2NF, and for every dependency X → A, either X is a superkey or A belongs to a candidate key.

## Worked example: from one booking sheet to 3NF

A hotel might keep bookings on one sheet. Braces mark repeating groups:

> BOOKING_SHEET (booking_code, guest_email, guest_name, property_id, property_name, city, {amenity}, room_type_id, type_name, capacity, check_in, check_out, status, {stay_date, room_id, room_number, price}, {payment_ref, amount, payment_status}, rating, comment)

**Step 1, 1NF.** We remove the repeating groups. Each night becomes one row. Payments and amenities are independent of the nights, so they get their own relations. Amenities are a fact about the property, so their key starts with property_id.

- BOOKING_FLAT (<u>booking_code, stay_date</u>, guest_email, guest_name, property_id, property_name, city, room_type_id, type_name, capacity, check_in, check_out, status, rating, comment, room_id, room_number, price)
- PAYMENT (<u>payment_ref</u>, booking_code, amount, payment_status)
- PROPERTY_AMENITY (<u>property_id, amenity_id</u>) and AMENITY (<u>amenity_id</u>, name)

**Step 2, 2NF.** In BOOKING_FLAT, most attributes depend on booking_code alone, which is only part of the key: booking_code → guest_email, guest_name, property_id, property_name, city, room_type_id, type_name, capacity, check_in, check_out, status, rating, comment. We split the relation:

- BOOKING (<u>booking_code</u>, guest_email, guest_name, property_id, property_name, city, room_type_id, type_name, capacity, check_in, check_out, status, rating, comment)
- BOOKING_NIGHT (<u>booking_code, stay_date</u>, room_id, room_number, price)

In BOOKING_NIGHT, price depends on the whole key, because each night has its own price. room_id also depends on the whole key, because the relation records the room used on that night. The current procedure assigns one room for the whole stay, but the design allows a guest to be moved to another room during the stay.

**Step 3, 3NF.** We remove dependencies that pass through a non-key attribute.

| Transitive dependency | Moved to |
|---|---|
| booking_code → guest_email → guest_name | `users` |
| booking_code → room_type_id → type_name, capacity, property_id | `room_types` |
| room_type_id → property_id → property_name, city | `properties` |
| (booking_code, stay_date) → room_id → room_number | `rooms` |

`rating` and `comment` depend on the booking directly. They move to `reviews` because most bookings have no review, which would leave the columns NULL. Adding surrogate keys (`id`) gives the final tables.

## Proof for every table

For each table we list the non-trivial functional dependencies. "Other columns" means every remaining column of the table.

| Table | Functional dependencies | Why it is in 3NF |
|---|---|---|
| `users` | id → other columns; email → other columns | Every determinant is a candidate key |
| `properties` | id → other columns | Only one determinant, the key |
| `amenities` | id, code and name each determine the other columns | Every determinant is a candidate key |
| `property_amenities` | None | All columns are the key |
| `room_types` | id → other columns; (property_id, name) → other columns | Every determinant is a candidate key |
| `rooms` | id → other columns; (property_id, room_number) → other columns; room_type_id → property_id | See the note below |
| `room_availability` | (room_id, stay_date) → price, status, booking_id, updated_at | Full dependency on the key; see the redundancy table for `status` |
| `bookings` | id → other columns; booking_code → other columns; (user_id, idempotency_key) → other columns when not NULL; (check_in, check_out) → night_count | 3NF for all stored facts; `night_count` is a generated column |
| `booking_nights` | (booking_id, stay_date) → room_id, price | Full dependency on the key |
| `payments` | id → other columns; transaction_ref → other columns when not NULL | Every determinant is a candidate key; see the redundancy table for `amount` |
| `reviews` | id → other columns; booking_id → other columns | Every determinant is a candidate key |
| `daily_property_stats` | (property_id, stat_date) → all measures | Full dependency on the key; the table itself is derived |
| `audit_logs` | id → other columns | The candidate key is `id`. `changed_at` is in the primary key only because MySQL requires the partition column there. |
| `outbox_events` | event_id → other columns; (aggregate_type, aggregate_id, aggregate_version) → other columns | Every determinant is a candidate key |
| `consumer_inbox` | (consumer_name, event_id) → processed_at | Full dependency on the key |

**Note on `rooms`.** The dependency room_type_id → property_id has a left side that is not a superkey. The table is still in 3NF, because `property_id` belongs to the candidate key (property_id, room_number). It is not in BCNF. We keep `property_id` on purpose: without it, MySQL could not enforce that a room number is unique within a property. The usual risk is that the two columns disagree, and the composite foreign key makes that impossible.

## Redundancy we keep on purpose

| Redundant data | Why we keep it | What keeps it correct |
|---|---|---|
| `bookings.night_count` | Used in procedures and lists | Generated by MySQL from the dates; it cannot be written |
| `bookings.total_amount` = sum of the night prices | It is the amount the guest agreed to; payment compares against it | Written once, in the same transaction as the nights |
| `booking_nights.price` = inventory price at booking time | It is a historical fact, and later price changes must not alter it | Never updated |
| `payments.amount` | It records what was charged in that attempt | `sp_confirm_payment` requires it to equal the booking total |
| `room_availability.status` for held or booked nights follows the booking status | The lock, the search and the index need the status in the same row | `chk_room_avail_booking_status`, and one transaction for both tables |
| `bookings.room_type_id` can be found through the assigned room | It records what the guest chose and paid for | `sp_create_booking` only assigns rooms of that type |
| `daily_property_stats` | Dashboards read a small table instead of grouping every booking | Recalculated every night by `ev_refresh_daily_stats` |

# Data types, indexes, views and partitions

## Data types

| Choice | Reason |
|---|---|
| `BIGINT UNSIGNED AUTO_INCREMENT` for keys | InnoDB stores rows in primary key order and copies the key into every index. A short, increasing key keeps inserts fast and indexes small. |
| `DECIMAL(15,2)` for money | Exact arithmetic. All amounts are in VND, so there is no currency column. |
| `DATE` for nights, `DATETIME` for moments | A night is a calendar date, not a point in time. |
| `ENUM` for status and role | Only listed values are accepted, and a value takes one byte. |
| `JSON` for `old_data`, `new_data`, `payload` | Their structure depends on the source table or event. They are never used in joins. |
| `CHAR(36)` for `event_id` | The UUID can be read directly by Debezium and in Kafka headers. |

## Indexes

Every primary key and unique key is also an index. The table lists the additional indexes and the query each one serves.

| Index | Columns | Query it serves |
|---|---|---|
| `idx_users_role_status` | role, status | Admin user list with filters |
| `idx_properties_status_city` | status, city | Catalog filtered by status and city |
| `idx_properties_host` | host_id | "My properties"; foreign key |
| `idx_property_amenities_amenity` | amenity_id | Properties with a given amenity; foreign key |
| `idx_room_types_price_cap` | base_price, capacity | Room types filtered by price and capacity. To be confirmed or dropped in Activity 4. |
| `idx_rooms_type_property` | room_type_id, property_id | Candidate rooms of a type; composite foreign key |
| `idx_room_avail_date_status` | stay_date, status, room_id, price, booking_id | Covering index for searching open or expired-hold rooms in a date range |
| `idx_room_avail_booking` | booking_id | Release or confirm the nights of a booking; foreign key |
| `idx_bookings_user_created` | user_id, created_at | "My bookings", newest first; foreign key |
| `idx_bookings_status_hold` | status, hold_expires_at | Find expired holds, every minute |
| `idx_bookings_room_type_dates` | room_type_id, check_in, check_out, status | Bookings of a room type in a period; foreign key |
| `idx_bookings_created_status` | created_at, status | Bookings by month and status |
| `idx_booking_nights_room_date` | room_id, stay_date | History of a room; foreign key |
| `idx_booking_nights_stay_date` | stay_date, room_id | Revenue in a date range |
| `idx_payments_booking_status` | booking_id, status | Payments of a booking; foreign key |
| `idx_payments_paid_at` | paid_at | Payments in a period |
| `idx_daily_stats_date` | stat_date | System-wide statistics by day |
| `idx_audit_table_record` | table_name, record_id, changed_at | History of one record |
| `idx_audit_changed_by` | changed_by, changed_at | Everything one user changed |
| `idx_outbox_created_at` | created_at | Inspect or delete old events |
| `idx_consumer_inbox_processed` | processed_at | Delete old inbox rows |

We checked the most important ones with `EXPLAIN` on the sample data:

| Query | Access | Index used | Rows read (estimate) |
|---|---|---|---|
| Lock three nights of one room | range | `PRIMARY` | 3 |
| Find expired holds | range | `idx_bookings_status_hold` | 1 |
| Newest bookings of one guest | ref, backward scan | `idx_bookings_user_created` | 33 |
| Release the nights of a booking | ref | `idx_room_avail_booking` | 3 |
| Revenue of the last week | range | `idx_booking_nights_stay_date` | 38 |
| History of one booking in the audit log | ref | `idx_audit_table_record` | 3 |

A known limit: `sp_search_available_stays` filters the city with `LIKE '%...%'`, which cannot use the `city` part of an index. Activity 4 will measure this on a large dataset.

## Partitioning

Only `audit_logs` is partitioned: one partition per month from January 2026 to June 2027, plus `p_future` for later rows.

- **Why this table.** It only grows, it is read by time period, and old months can be removed quickly with `DROP PARTITION`.
- **Why not `bookings` or `room_availability`.** MySQL does not allow foreign keys on partitioned InnoDB tables. For these two tables, referential integrity matters more.
- **Why `RANGE COLUMNS (changed_at)`.** Our first version used the expression `YEAR(changed_at) * 100 + MONTH(changed_at)`. `EXPLAIN` showed that MySQL could not use it to skip partitions for a date range. Partitioning on the column itself fixes this:

| Partitioning | Partitions read for "December 2026" |
|---|---|
| `RANGE (YEAR(changed_at) * 100 + MONTH(changed_at))` | 19 of 19 |
| `RANGE COLUMNS (changed_at)` | 1 of 19 (`p2026_12`) |

## Views

The full definitions are in Appendix C.

| View | Purpose | Main technique |
|---|---|---|
| `v_property_catalog` | Public list of properties with rooms, price range, rating and amenities | Pre-aggregated joins |
| `v_booking_detail` | One line per booking for guest, host and admin pages | Joins, correlated indexed lookups per returned booking |
| `v_report_daily_revenue` | Daily revenue, running total, 7-day average | `SUM() OVER`, `AVG() OVER` |
| `v_report_daily_property_revenue` | The same per property | `PARTITION BY` |
| `v_report_monthly_revenue` | Monthly revenue and growth | `LAG()` |
| `v_report_annual_revenue` | Annual revenue and growth | `LAG()` |
| `v_report_occupancy_adr` | Occupancy, ADR and revenue per available room over 90 days | Conditional aggregation |
| `v_report_cancellation_rate` | Cancellation rate by property and month | `GROUP BY` |
| `v_report_top_properties` | Ranking by revenue | `RANK()`, `DENSE_RANK()` |
| `v_audit_summary` | Audit log with the name of the actor | Join |

The schema is supported by 21 booking, catalog and reporting procedures, 2 functions, 15 triggers and 4 scheduled events in `sql/03_objects.sql`, and by 5 account procedures in `sql/04_security.sql`.

# Design rationale

| Decision | Alternative we rejected | Why |
|---|---|---|
| One row per room per night | A date range in `bookings`, checked for overlaps | MySQL has no exclusion constraint, so an overlap check in code can be passed by two transactions at once. A primary key cannot. |
| Physical rooms, not a counter per type | "3 rooms left" per date | A counter can say one room is free each night while no single room is free for the whole stay. |
| Rows created 365 days ahead | Create rows when a booking arrives | Existing rows can be locked, and each night can have its own price. The cost is 365 rows per room per year, which we accept. |
| Row locks (`FOR UPDATE`) | `SERIALIZABLE` isolation | It locks one room type and the needed nights, not everything the transaction reads. Other room types can be booked at the same time. |
| 15-minute `HELD` state | Block the room only after payment | Two guests would otherwise pay for the same room. |
| Rules in keys and CHECKs first, then triggers and procedures | Rules only in the web application | The rules also hold for scripts and direct SQL. |
| `RESTRICT` on bookings, nights and payments | `CASCADE` everywhere | Financial history cannot disappear by accident. Accounts and properties have a status for "no longer active". |
| Idempotency key stored in `bookings` | A separate table of keys, or a key in Redis | The key and the booking commit together. A key in Redis could be lost, or remain after a rollback. |
| Redis only for speed (cache, queue, rate limit) | Redis lock as the protection against double booking | A Redis lock can expire or disappear. The rules in MySQL hold without it. |
| Transactional outbox | Save to MySQL, then send to Kafka | A crash between the two steps would lose the event or announce a booking that was rolled back. |
| Audit log written by triggers | Logging in the web application | Changes made outside the application are also recorded. |

## Outbox and Debezium

A trigger on `bookings` and `payments` inserts one row into `outbox_events` in the same transaction as the change. Debezium reads the binary log and publishes the row to Kafka. The columns map to the Debezium Outbox Event Router like this:

| Column | Router setting | Result in Kafka |
|---|---|---|
| `event_id` | `table.field.event.id` | Header `id`, used by `consumer_inbox` to skip duplicates |
| `aggregate_type` | `route.by.field` | Topic: `vinbnb.booking.events` or `vinbnb.payment.events` |
| `aggregate_id` | `table.field.event.key` | Message key, so events of one booking stay in order |
| `event_type`, `aggregate_version` | `table.fields.additional.placement` | Headers |
| `payload` | `table.field.event.payload` | Message body |
| `created_at` | Not mapped | `DATETIME` has no time zone, so Kafka uses the commit time from the binary log |

We checked the mapping with MySQL 8.4, Debezium 3.2 and Kafka 3.9, using the `vinbnb_cdc` account. One booking followed by one payment produced `BookingCreated` (version 1) and `BookingConfirmed` (version 2) in order on the booking topic, and `PaymentSucceeded` on the payment topic.

Two consumers read the topics. One clears the cached search results, the other stands in for an e-mail service. Each writes the event id to `consumer_inbox`, so a redelivered event is skipped. A message that cannot be read goes to the topic `vinbnb.events.dlq`.

## Role of Redis

Redis holds copies and counters, never the only copy of a fact.

| Use | When Redis is down |
|---|---|
| Cache of catalog pages (5 minutes) and search results (30 seconds) | Pages read MySQL directly |
| Queue in front of `sp_create_booking`, one per room type, so that a crowd does not occupy all database connections | Requests go straight to MySQL, where the row locks decide |
| Counters for rate limits, for example on log-in | Each web process counts by itself |

The queue does not make booking faster: in our test 50 simultaneous requests took 0.3 to 0.8 seconds with it and 0.1 to 0.3 seconds without it. Its purpose is to keep connections free for other pages.

# How the design evolved

## Changes since the proposal

The tables and the inventory model of the proposal are unchanged. While preparing this document we tried to insert invalid data into the first version of the schema, and fixed each case that MySQL accepted.

| Change | Problem in the previous version |
|---|---|
| `booking_nights` key is now (`booking_id`, `stay_date`); it was (`booking_id`, `room_id`, `stay_date`) | One booking could take two rooms on the same night |
| New unique index `uq_payments_one_settled` | One booking could have two successful payments |
| New checks on `bookings`: expiry, confirmation and cancellation times must match the status | A pending booking without an expiry time would hold its room forever |
| New check `chk_payments_paid_at` | A successful payment could have no payment time |
| `audit_logs` uses `RANGE COLUMNS` | Date filters read all 19 partitions |
| New column `bookings.idempotency_key` with the unique index `uq_bookings_user_idempotency` | A double click could create two bookings |
| Removed `room_types.currency` | Reports add amounts together, so a second currency would give wrong totals |
| Removed two redundant indexes, named one index that MySQL had created itself | Extra work on every write |
| Added columns: `booking_code`, `guest_count`, `confirmed_at`, `cancelled_at`, `cancellation_reason`, `event_version`, `payment_method`, `transaction_ref`, `total_rooms`, `cancelled_bookings`, `amenities.code`, `amenities.icon`, `event_type` | Needed by the procedures, reports and events, but not listed in the proposal |

## Reuse of an earlier project

The inventory and outbox ideas come from Anhbnb, an earlier PostgreSQL project by a team member. Its schema has 23 tables. Vinbnb keeps 12 of them in adapted form, drops 11 and adds 3.

| Tables | Decision | Reason |
|---|---|---|
| `users`, `properties`, `amenities`, `property_amenities`, `room_types`, `rooms`, `room_availability`, `bookings`, `booking_nights`, `payments`, `outbox_events`, `consumer_inbox` | Kept, adapted | Core of the booking process |
| `reviews`, `audit_logs`, `daily_property_stats` | Added | FR5, FR7 and FR6 |
| `carts`, `cart_items` | Dropped | A guest books one room type directly; the 15-minute hold does the job of a cart |
| `booking_rooms` | Dropped | The room is already stored for each night in `booking_nights` |
| `property_images` | Dropped | Not needed for the course requirements |
| `notification_jobs`, `consumer_failures` | Dropped | No e-mail delivery; failed events go to a Kafka topic |
| `catalog_versions`, `catalog_reference_versions`, `search_projection_state`, `search_projection_progress`, `search_rebuild_runs` | Dropped | They served an Elasticsearch index that Vinbnb does not use |

Vinbnb also adds `users.role` and `properties.host_id`, because Anhbnb had no hosts. A booking now covers one room, so `room_quantity` was removed.

## From PostgreSQL to MySQL

| PostgreSQL feature | MySQL 8.4 replacement |
|---|---|
| `uuid DEFAULT gen_random_uuid()` keys | `BIGINT UNSIGNED AUTO_INCREMENT`; `CHAR(36)` with `UUID()` only for events |
| `citext` e-mail | Case-insensitive collation `utf8mb4_0900_ai_ci` |
| `text` with `CHECK (status IN ...)` | `ENUM` |
| `timestamptz` | `DATETIME`, with one fixed server time zone |
| `jsonb` | `JSON` |
| `numeric(15,0)` | `DECIMAL(15,2)` |
| Partial unique index (`WHERE status = ...`) | Unique index on a `CASE` expression that is NULL for other rows |
| `INSERT ... RETURNING` | `LAST_INSERT_ID()` and `OUT` parameters |
| Exclusion constraint on date ranges | One row per room-night with a primary key |
| Logical replication (WAL) for Debezium | Row-based binary log |

# Sample data loading

`sql/02_seed.sql` creates a small dataset for development and the demo:

| Data | Rows |
|---|---|
| Users (one admin, hosts, guests) | 12 |
| Properties / room types / rooms | 6 / 11 / 27 |
| Inventory: 90 past days and 365 days from today, for 27 rooms | 12,285 |
| Bookings in every status | 256 |
| Booked nights / payments / reviews | 628 / 240 / 95 |

- **Order.** Parents before children: users, properties, amenities, room types, rooms, inventory, bookings, nights, payments, reviews.
- **Dates.** All dates are relative to `CURDATE()`, so the demo never becomes outdated.
- **Same result every run.** "Random" values come from `CRC32`, not `RAND()`. IDs and bookings are always the same, which the tests rely on.
- **Triggers.** The seed runs before `03_objects.sql`, so loading does not fill the audit log and the outbox.
- **Set-based.** Inventory is generated with a recursive CTE and one `INSERT ... SELECT`.
- **Privacy.** Names, e-mails and phone numbers are invented. Passwords are bcrypt hashes and phones are encrypted.
- **Large dataset.** For performance tests (NFR3), `sql/05_perf_seed.sql` uses the same deterministic method to add 250 properties, 1,500 rooms, about 700,000 inventory rows (455 nights per room), and 20,000 audit rows.

Scripts run in this order: `01_schema.sql`, `02_seed.sql`, `03_objects.sql`, `04_security.sql`, then the `06_tests_*.sql` files.

# Task division and project plan

| Member | Student ID | Responsibility | Deliverables |
|---|---|---|---|
| Vu Hoang Tue Anh | V202401619 | Requirements, ERD, normalization, data dictionary; backend core; Redis, Debezium and Kafka | This document, `06_tests_schema.sql`, backend API, event pipeline |
| Nguyen Tan Phuc | V202502033 | DDL, procedures, triggers, views, events, functions, reporting queries | `01_schema.sql`, `03_objects.sql`, `03_reporting_queries.sql`, `06_tests_part2.sql` |
| Tran Cao Bao Thy | V202502523 | Seed data, security, performance | `02_seed.sql`, `04_security.sql`, `05_perf.sql`, `06_tests_security.sh`, `07_demo_injection.sql` |
| Nguyen Thi Quynh Trang | V202502665 | Web interface, dashboard, end-to-end testing | Web application, test report |

Everyone contributes to the report, slides and demo, and presents their own part in the Q&A. Figure 7 shows the timeline.

| Activity | Status on December 25 | Next step |
|---|---|---|
| 1. Conceptual and logical design | Finished with this document | |
| 2. Physical implementation | Schema, seed, procedures, triggers, views, accounts, backend API, Redis and event pipeline are finished | Web interface |
| 3. Verification and validation | 20 object tests, 46 constraint tests, 55 security/grant tests and 43 API tests pass | End-to-end tests in the browser |
| 4. Performance testing | Covering index, rewritten `v_booking_detail`, `05_perf_seed.sql` (700k rows) and `05_perf.sql` benchmark script are ready | Record final before/after numbers and plans in the final report |
| 5. Final presentation | Not started | Report, slides and rehearsal |

::: land
{{figure:07-gantt|Project plan for Activities 1 to 5.}}

:::

# Verification of the design

All scripts were run from an empty MySQL 8.4 server.

| Check | Result |
|---|---|
| `01_schema.sql` to `04_security.sql` load without errors | Passed |
| `06_tests_part2.sql`: procedures, triggers, views | 20 of 20 passed |
| `06_tests_schema.sql`: breaks CHECKs, unique keys and foreign keys on purpose | 46 of 46 passed |
| `06_tests_security.sh`: allow/deny privilege matrix, SSL and injection checks | 55 of 55 passed |
| `web/tests`: API, roles, hostile input, reports | 43 of 43 passed, with Redis and without Redis |
| 50 parallel bookings for the last room (NFR1), including overdue-hold reclaim | 1 success, 49 rejected; 0 deadlocks across 80 stress rounds |
| 10 parallel requests with one idempotency key | 1 booking, returned 10 times |
| Partition pruning for one month of audit data | 1 of 19 partitions read |
| Booking made while Debezium was stopped | Events delivered after the restart |
| 35 events delivered a second time (NFR7) | 35 skipped, none processed twice |

# Appendix A. Data dictionary {.appendix}

Generated from the live schema. Key: PK primary key, FK foreign key, UQ unique.

{{dictionary}}

# Appendix B. DDL script {.appendix}

`sql/01_schema.sql`, complete.

{{ddl}}

# Appendix C. View definitions {.appendix}

From section 5 of `sql/03_objects.sql`.

{{views}}
