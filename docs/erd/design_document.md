# Overview

Vinbnb is a hotel booking and property management database system built for small hotels and homestays. Hosts and administrators manage properties, room types, physical rooms, nightly prices, and closed dates. Guests search available stays by city, dates, and guest count, hold a room for 15 minutes while completing a simulated payment, cancel bookings before the check-in day, and review completed stays.

The central design requirement is preventing double booking when many guests compete for the last available room at the same instant. Vinbnb solves this in the database by storing one row per physical room per calendar night in `room_availability`, so reserving a stay locks and updates those rows inside a single InnoDB transaction. The target platform is MySQL 8.4 LTS (InnoDB, `utf8mb4`) with a Node.js web application, Redis cache, and a Debezium/Kafka event pipeline. The complete design covers 15 tables, 108 columns, 14 foreign keys, 17 CHECK constraints, 21 secondary indexes, 26 stored procedures, 15 triggers, 10 views, 2 functions, and 4 scheduled events. All scripts and tests are maintained at <https://github.com/tcbaothy07/VinUni-Database-Project-Vinbnb>.

# Requirements Analysis

## Actors and functional requirements

The system distinguishes three application roles (Guest, Admin, Host) and two database-only roles (Staff, Analyst):

- **Guest** (web portal and API): registers, logs in, searches available rooms, creates 15-minute holds, submits simulated payments, cancels bookings before check-in, and reviews completed stays.
- **Admin** (web portal and API): manages properties, rooms, nightly prices, shared amenities, user roles, and account statuses; views audit logs and system-wide analytical reports.
- **Host** (database role and API): owns properties in the schema (`role = 'HOST'`). Every property and inventory procedure checks host ownership, even though a dedicated host web portal is outside the current UI scope.
- **Staff and Analyst** (MySQL accounts only): least-privilege database accounts without web logins. `vinbnb_staff` updates catalog and pricing through procedures; `vinbnb_analyst` reads reporting views only.

{{table:Functional requirements.}}
| ID | Area | Requirements | Main tables |
|---|---|---|---|
| FR1 | Accounts and roles | Register (`GUEST` by default), log in, and manage roles (`GUEST`, `HOST`, `ADMIN`) and statuses (`ACTIVE`, `BLOCKED`, `DELETED`). Hosts can edit only their own properties. | `users`, `properties` |
| FR2 | Catalog | Create, update, deactivate/delete, search, filter, sort, and paginate properties, room types, physical rooms, and amenities. | `properties`, `room_types`, `rooms`, `amenities`, `property_amenities` |
| FR3 | Inventory and pricing | Pre-generate 365 days of nightly availability per room, adjust nightly prices, and mark dates `CLOSED` for maintenance. | `room_availability` |
| FR4 | Booking and payment | Search by city, dates, and guest count; hold a room for 15 minutes; confirm via simulated payment; expire unpaid holds automatically; prevent duplicate bookings on retried requests; forbid cancellation on or after check-in day. | `bookings`, `booking_nights`, `room_availability`, `payments` |
| FR5 | Reviews | Allow a guest to submit at most one 1--5 star review for their own `COMPLETED` stay. | `reviews` |
| FR6 | Reporting | Daily, monthly, and annual revenue, occupancy rate, average daily rate (ADR), cancellation rate, and top-performing properties. | `daily_property_stats`, 7 reporting views |
| FR7 | Audit trail | Log inserts, updates, and deletes on bookings and payments, and updates and deletes on room types and user accounts, with actor, timestamp, and before/after JSON snapshots. | `audit_logs` |
| FR8 | Event pipeline | Record booking and payment events in a transactional outbox, stream via Debezium to Kafka, and deduplicate on the consumer side. | `outbox_events`, `consumer_inbox` |

## Non-functional requirements

- **Consistency (NFR1).** Under 50 concurrent requests for the last room on overlapping dates, exactly one succeeds and 49 fail cleanly with `ROOM_UNAVAILABLE`, with zero deadlocks.
- **Security (NFR2).** Separate least-privilege MySQL accounts enforce table and column restrictions; passwords use bcrypt, phone numbers use AES-256-CBC with a random IV, and all queries are parameterized (Section 6).
- **Performance (NFR3).** Key search, booking, and reporting queries are evaluated with `EXPLAIN ANALYZE` on a ~700,000-row inventory dataset before and after index and view tuning.
- **Integrity (NFR4).** Every CHECK constraint, the business unique keys, and representative foreign keys are verified by automated negative tests that expect rejection; the booking-status and review triggers are tested in `06_tests_part2.sql`.
- **Reproducibility (NFR5).** A fresh clone boots cleanly with Docker Compose and numbered SQL scripts (`01_schema.sql` through `04_security.sql`).
- **Usability (NFR6).** Guest booking and Admin management flows operate end to end in a web browser, with host ownership enforced at the API and database layers.
- **Event reliability (NFR7).** Rolled-back transactions emit no events, and replayed Kafka messages are skipped via `consumer_inbox`.

## Business rules and operating assumptions

Beyond structural keys, Vinbnb enforces five core operational invariants: (1) a physical room-night can belong to at most one active booking; (2) a booking occupies exactly one room per night across consecutive dates `check_in <= stay_date < check_out`; (3) every `PENDING_PAYMENT` booking must have a 15-minute `hold_expires_at` deadline; (4) a booking can have many failed payment attempts but at most one settled (`SUCCEEDED` or `REFUNDED`) payment; and (5) a confirmed booking cannot be cancelled on or after its `check_in` date. Section 5.1 details how each rule is enforced.

The design also rests on the following operating assumptions and known limits:

- **Time zone and currency.** The MySQL server runs in one fixed time zone (`UTC+07:00`). All `DATETIME` values use server time, and all monetary amounts are stored in Vietnamese Dong (VND) without a currency column.
- **Single room per booking.** Each booking reserves one physical room of the requested `room_type_id`. Multi-room stays are created as separate bookings. The current procedure assigns the same room to every night, but the schema stores the room per night, so a later room change during a stay needs no schema change.
- **Simulated payments.** No external payment gateway is integrated; `sp_confirm_payment` validates that the paid amount equals `bookings.total_amount` and records a simulated transaction reference.
- **City search.** `sp_search_available_stays` matches city names with `LIKE '%...%'`, which cannot use the `city` suffix of `idx_properties_status_city`; Activity 4 measures this impact at scale.
- **CDC transport.** Four of the five MySQL accounts require TLS (`REQUIRE SSL`), while `vinbnb_cdc` omits it because the development Debezium connector does not configure `database.ssl.mode`.

# Entity-Relationship Design

This section presents the conceptual model: entities, cardinalities, and key design choices. Section 4 derives the 3NF relational schema and Section 5 covers physical MySQL implementation. Vinbnb has 15 entity types arranged into four functional groups (Table 2), centered on `BOOKINGS` and `ROOM_AVAILABILITY` (Figure 1). Appendix A shows every attribute and all foreign keys in full detail.

{{tikz:er-overview|Entity-relationship overview of Vinbnb: all 15 entities and 14 foreign-key links in crow's foot notation. Shaded boxes mark the transactional booking and inventory core; supporting log and event tables at the bottom carry no foreign keys.}}

{{table:Entity types by group.}}
| Group | Entity types |
|---|---|
| Accounts and catalog | `users`, `properties`, `amenities`, `property_amenities`, `room_types`, `rooms` |
| Booking and settlement | `bookings`, `payments`, `reviews` |
| Room-night inventory | `room_availability`, `booking_nights` |
| Audit, reporting, and events | `daily_property_stats`, `audit_logs`, `outbox_events`, `consumer_inbox` |

## Principal relationships

All foreign keys keep InnoDB's default `ON UPDATE NO ACTION` because surrogate keys never change. `RESTRICT` protects financial and operational history; `CASCADE` is used only for dependent rows that have no independent meaning (Table 3).

{{table:Principal relationships and referential actions.}}
| # | Relationship | Cardinality | ON DELETE | Business reason |
|---|---|---|---|---|
| 1 | `users` hosts `properties` | 1 to 0..N | RESTRICT | A property has one host; accounts with listings are blocked, not deleted. |
| 2 | `users` makes `bookings` | 1 to 0..N | RESTRICT | Booking history must retain its guest account. |
| 3 | `properties` has `amenities` | M to N | CASCADE / RESTRICT | Resolved by `property_amenities`; deleting a property drops its links, but an in-use amenity cannot be removed. |
| 4 | `properties` offers `room_types` | 1 to 0..N | CASCADE | Room categories (e.g. "Deluxe") are local to one property. |
| 5 | `room_types` groups `rooms` | 1 to 0..N | RESTRICT | Physical rooms share a room type's capacity and base price. |
| 6 | `room_types` is sold as `bookings` | 1 to 0..N | RESTRICT | Guests book a room type; the database assigns an available physical room. |
| 7 | `rooms` opens `room_availability` | 1 to 0..N | CASCADE | Pre-generated inventory rows depend on their physical room. |
| 8 | `bookings` holds `room_availability` | 0..1 to 0..N | RESTRICT | A room-night belongs to zero or one active booking; cancelled bookings hold none. |
| 9 | `bookings` is priced by `booking_nights` | 1 to 1..N | RESTRICT | Every stay has at least one night; stores the immutable price snapshot. |
| 10 | `rooms` is used in `booking_nights` | 1 to 0..N | RESTRICT | A room that was ever booked remains in the database for history. |
| 11 | `bookings` is paid by `payments` | 1 to 0..N | RESTRICT | A booking can have multiple failed attempts before one settled payment. |
| 12 | `bookings` is reviewed in `reviews` | 1 to 0..1 | RESTRICT | At most one review per booking, enforced by `uq_reviews_booking`. |
| 13 | `properties` summarizes in `daily_property_stats` | 1 to 0..N | CASCADE | Derived daily aggregates can be recomputed at any time. |

Because `bookings` and `rooms` use `RESTRICT`, `sp_delete_property` handles both lifecycle cases cleanly: a property with existing bookings is marked `INACTIVE`, whereas a property with no bookings is deleted along with its rooms and room types. Crow's foot notation also cannot enforce the minimum of one night in relationship 9 or the composite room-type ownership rule; `sp_create_booking` writes the booking and its nights in one transaction, and `rooms` enforces same-property ownership via a composite foreign key.

## Design rationale

- **One row per physical room per night.** Instead of storing date ranges in `bookings` and checking overlaps in application code (which two concurrent transactions can both pass), `room_availability` uses primary key `(room_id, stay_date)` with a single `booking_id`. Unlike a per-type counter ("3 rooms left"), tracking physical rooms prevents a stay from appearing available when no single room is free across all consecutive nights. Rows are pre-generated 365 days ahead by `sp_add_room` and extended daily by `ev_extend_availability`, allowing per-night dynamic pricing and direct row locking.
- **Current inventory vs. financial history.** `room_availability` tracks live sellable state and returns to `OPEN` after a cancellation, whereas `booking_nights` is an immutable financial snapshot of the room and price agreed at booking time. After a cancellation, the same `(room_id, stay_date)` can be resold in `room_availability` and appear again under a new `booking_id` in `booking_nights`.
- **Composite foreign key on `rooms`.** `rooms` references `room_types(id, property_id)` rather than `room_types(id)` alone, preventing a room in Property A from pointing to a room type belonging to Property B.
- **15-minute `HELD` state and database-first rules.** Locking rooms in `HELD` before payment prevents two guests from paying for the same room. Rules are placed in keys and CHECK constraints first, then triggers and stored procedures, so they hold even for direct SQL access.
- **Standalone log and event tables.** `audit_logs`, `outbox_events`, and `consumer_inbox` deliberately have no foreign keys so audit entries and deduplication records survive parent changes or outbox purges.
- **Transactional outbox and Debezium.** Triggers on `bookings` and `payments` insert rows into `outbox_events` inside the same database transaction as the state change, so rolled-back bookings never emit events. Debezium reads the MySQL binary log with the `vinbnb_cdc` account and routes rows via its Outbox Event Router (`aggregate_type` selects topic `vinbnb.booking.events` or `vinbnb.payment.events`, `aggregate_id` sets the ordering key, and `event_id` is checked against `consumer_inbox` for idempotent consumption; malformed messages go to `vinbnb.events.dlq`).
- **Redis strictly as a speed layer.** Redis caches catalog pages (5 minutes) and search results (30 seconds), tracks login rate limits, and queues bursts per room type so traffic spikes do not exhaust MySQL connections. It never holds the source of truth: if Redis is offline, requests fall back directly to MySQL and the row locks preserve correctness.

# Relational Schema and Normalization

## Relations

The 15 entities map directly to the relations below. Primary keys are underlined, foreign keys are italicized, and generated columns are marked. Appendix B gives exact data types and constraints.

- **users** (<u>id</u>, full_name, email, password_hash, phone_encrypted, role, status, created_at, updated_at)
- **properties** (<u>id</u>, *host_id*, name, description, city, address, status, created_at, updated_at)
- **amenities** (<u>id</u>, code, name, icon)
- **property_amenities** (<u>*property_id*, *amenity_id*</u>)
- **room_types** (<u>id</u>, *property_id*, name, description, capacity, base_price, created_at, updated_at)
- **rooms** (<u>id</u>, *room_type_id*, *property_id*, room_number, created_at, updated_at)
- **bookings** (<u>id</u>, booking_code, idempotency_key, *user_id*, *room_type_id*, check_in, check_out, guest_count, night_count [generated], status, total_amount, hold_expires_at, confirmed_at, cancelled_at, cancellation_reason, event_version, created_at, updated_at)
- **room_availability** (<u>*room_id*, stay_date</u>, price, status, *booking_id*, updated_at)
- **booking_nights** (<u>*booking_id*, stay_date</u>, *room_id*, price)
- **payments** (<u>id</u>, *booking_id*, amount, status, payment_method, transaction_ref, paid_at, event_version, created_at, updated_at)
- **reviews** (<u>id</u>, *booking_id*, rating, comment, created_at, updated_at)
- **daily_property_stats** (<u>*property_id*, stat_date</u>, revenue, nights_sold, total_rooms, occupancy_rate, cancelled_bookings, updated_at)
- **audit_logs** (<u>id, changed_at</u>, table_name, record_id, action, old_data, new_data, changed_by)
- **outbox_events** (<u>event_id</u>, aggregate_type, aggregate_id, aggregate_version, event_type, payload, created_at)
- **consumer_inbox** (<u>consumer_name, event_id</u>, processed_at)

## Worked example: 1NF to 3NF

Following standard normal form definitions [1] (1NF: atomic values and no repeating groups; 2NF: 1NF with no partial dependency on a candidate key; 3NF: 2NF where every non-trivial dependency *X* → *A* has *X* as a superkey or *A* as a prime attribute), consider an unnormalized hotel booking sheet with repeating groups in braces:

> BOOKING_SHEET (booking_code, guest_email, guest_name, property_id, property_name, city, {amenity}, room_type_id, type_name, capacity, check_in, check_out, status, {stay_date, room_id, room_number, price}, {payment_ref, amount, payment_status}, rating, comment)

1. **First Normal Form (1NF).** Removing repeating groups yields one row per night in `BOOKING_FLAT` (<u>booking_code, stay_date</u>, guest_email, guest_name, property_id, property_name, city, room_type_id, type_name, capacity, check_in, check_out, status, rating, comment, room_id, room_number, price), plus separate relations `PAYMENT` (<u>payment_ref</u>, booking_code, amount, payment_status), `PROPERTY_AMENITY` (<u>property_id, amenity_id</u>), and `AMENITY` (<u>amenity_id</u>, name).
2. **Second Normal Form (2NF).** In `BOOKING_FLAT`, all booking-level attributes depend only on `booking_code`, not on `stay_date`. Splitting removes partial dependencies, leaving `BOOKING` (<u>booking_code</u>, guest_email, ..., rating, comment) and `BOOKING_NIGHT` (<u>booking_code, stay_date</u>, room_id, room_number, price), where both `room_id` and `price` depend on the full key `(booking_code, stay_date)`.
3. **Third Normal Form (3NF).** Extracting transitive dependencies produces the final core tables: `booking_code` → `guest_email` → `guest_name` moves to `users`; `booking_code` → `room_type_id` → `(type_name, capacity, property_id)` moves to `room_types`; `room_type_id` → `property_id` → `(property_name, city)` moves to `properties`; and `(booking_code, stay_date)` → `room_id` → `room_number` moves to `rooms`. Optional review fields (`rating`, `comment`) move to `reviews` to avoid sparse NULL columns, and surrogate keys (`id`) replace natural keys where joins are frequent.

## Normal form proof for all tables

Table 4 lists the non-trivial functional dependencies for all 15 relations ("other" refers to every remaining column of that table). Apart from the generated column `bookings.night_count`, all 14 base tables are in 3NF. The summary table `daily_property_stats` is not, because it stores a calculated rate on purpose.

{{table:Functional dependencies and normal form of all 15 tables.}}
| Table | Non-trivial functional dependencies | 3NF justification |
|---|---|---|
| `users` | `id` → other; `email` → other | Every determinant is a candidate key. |
| `properties` | `id` → other | Single determinant is the primary key. |
| `amenities` | `id`, `code`, `name` each → other | Every determinant is a candidate key. |
| `property_amenities` | None | All attributes form the key. |
| `room_types` | `id` → other; `(property_id, name)` → other | Every determinant is a candidate key. |
| `rooms` | `id` → other; `(property_id, room_number)` → other; `room_type_id` → `property_id` | In 3NF, not BCNF (see note below). |
| `room_availability` | `(room_id, stay_date)` → `price, status, booking_id, updated_at` | Full dependency on primary key; see Table 5 for `status`. |
| `bookings` | `id` → other; `booking_code` → other; `(user_id, idempotency_key)` → other (when non-NULL); `(check_in, check_out)` → `night_count` | 3NF for all stored facts; `night_count` is a generated column. |
| `booking_nights` | `(booking_id, stay_date)` → `room_id, price` | Full dependency on primary key (see note on `booking_nights` below). |
| `payments` | `id` → other; `transaction_ref` → other (when non-NULL) | Every determinant is a candidate key; see Table 5 for `amount`. |
| `reviews` | `id` → other; `booking_id` → other | Every determinant is a candidate key. |
| `daily_property_stats` | `(property_id, stat_date)` → all measures; `(nights_sold, total_rooms)` → `occupancy_rate` | In 2NF, not 3NF: a derived summary table, denormalized on purpose (Table 5). |
| `audit_logs` | `id` → other | Candidate key is `id`; `changed_at` is added to the PK only because MySQL requires the partition key there. |
| `outbox_events` | `event_id` → other; `(aggregate_type, aggregate_id, aggregate_version)` → other | Every determinant is a candidate key. |
| `consumer_inbox` | `(consumer_name, event_id)` → `processed_at` | Full dependency on primary key. |

**Note on `rooms` (3NF vs. BCNF).** In `rooms`, `room_type_id` → `property_id` has a non-superkey left-hand side, so the table is in 3NF (since `property_id` is part of the candidate key `(property_id, room_number)`) but not BCNF. We keep `property_id` intentionally so `uq_rooms_property_number` can enforce unique room numbers per property in MySQL, while the composite foreign key `(room_type_id, property_id)` → `room_types(id, property_id)` makes inconsistency between the two columns impossible.

**Note on `booking_nights` (2NF).** `booking_id` → `room_id` is not a dependency of the model: the schema allows a different room on each night of a booking. `sp_create_booking` currently assigns one room for the whole stay, but this is a choice of the procedure, not a rule of the data. `room_id` therefore depends on the full key `(booking_id, stay_date)`, and there is no partial dependency.

## Controlled redundancy

Seven columns or tables store derived or duplicated values for performance, historical immutability, or query simplicity. Each has a guard that keeps it consistent (Table 5).

{{table:Controlled redundancy kept on purpose.}}
| Redundant data | Reason kept | Consistency guard |
|---|---|---|
| `bookings.night_count` | Used in lists and procedures | MySQL `STORED GENERATED` column from `DATEDIFF(check_out, check_in)` |
| `bookings.total_amount` | Agreed booking total checked during payment | Computed once in the same transaction as `booking_nights` |
| `booking_nights.price` | Historical price must not change when future rates change | No procedure updates it, and `vinbnb_app` has no `UPDATE` privilege on the table |
| `payments.amount` | Records the exact amount charged in that payment attempt | `sp_confirm_payment` requires equality with `bookings.total_amount` |
| `room_availability.status` | Search, covering index, and row locking need status inline | `chk_room_avail_booking_status` and single-transaction updates |
| `bookings.room_type_id` | Records the category requested and paid for by the guest | `sp_create_booking` assigns only rooms matching that type |
| `daily_property_stats` | Dashboards read compact daily totals instead of full joins | Recomputed nightly by `ev_refresh_daily_stats`, so it can be up to one day behind |

# Physical Design, Concurrency, and Indexing

## Data types and integrity rules

Surrogate primary keys use `BIGINT UNSIGNED AUTO_INCREMENT` so InnoDB's clustered index appends sequentially and keeps secondary indexes compact. Monetary amounts use exact `DECIMAL(15,2)` in VND. Calendar stay nights use `DATE`, whereas timestamps use `DATETIME` (or `DATETIME(3)` on event tables for millisecond ordering). Fixed vocabularies (roles, statuses, actions) use 1-byte `ENUM` columns, `email` uses `utf8mb4_0900_ai_ci` for case-insensitive uniqueness, `phone_encrypted` uses `VARBINARY(255)` for 16-byte IV plus AES-256-CBC ciphertext, `event_id` uses `CHAR(36)` UUIDs readable by Debezium, and `old_data`, `new_data`, and `payload` use `JSON` because their structure varies by table and they are never joined.

Integrity rules are enforced as close to the storage engine as MySQL allows (Table 6). Figure 2 shows the booking state machine enforced by `trg_bookings_before_update` and its effect on `room_availability`, and Listing 1 shows the core DDL constraints on `bookings` and `room_availability`.

{{tikz:booking-state|Booking status lifecycle enforced by `trg_bookings_before_update` and its effect on linked `room_availability` rows.}}

{{table:Integrity rules and enforcement levels.}}
| Rule | Enforced by | Level |
|---|---|---|
| One room-night sold to at most one booking | `room_availability` PK + row locks in `sp_create_booking` | Key & transaction |
| `HELD`/`BOOKED` has `booking_id`; `OPEN`/`CLOSED` has NULL | `chk_room_avail_booking_status` | CHECK |
| One room per night per booking | `booking_nights` PK `(booking_id, stay_date)` | Key |
| `check_out > check_in`; valid timestamps per status | `chk_bookings_dates`, `chk_bookings_pending_hold`, `chk_bookings_confirmed_at`, `chk_bookings_cancelled_at` | CHECK |
| At most one settled payment per booking, with `paid_at` | Functional unique index `uq_payments_one_settled`, `chk_payments_paid_at` | Unique index & CHECK |
| Repeated booking request never creates a second booking | `uq_bookings_user_idempotency` + `users` row lock | Unique index & transaction |
| Room belongs to the same property as its room type | Composite FK `fk_rooms_room_type_property` | Foreign key |
| At most one review per stay, rated 1--5, only if `COMPLETED` | `uq_reviews_booking`, `chk_reviews_rating`, `trg_reviews_before_insert` | Key, CHECK & trigger |
| Valid status transitions; no cancellation on/after check-in | `trg_bookings_before_update`, `sp_cancel_booking` | Trigger & procedure |
| Guest count fits capacity; payment equals total; host ownership | Stored procedures (`sp_create_booking`, `sp_confirm_payment`, catalog SPs) | Procedure |

{{listing:Core booking and room-night tables (excerpt from `sql/01_schema.sql`).}}
```sql
CREATE TABLE bookings (
  id                  BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  booking_code        VARCHAR(32)     NOT NULL,
  idempotency_key     VARCHAR(64)     CHARACTER SET ascii COLLATE ascii_bin NULL,
  user_id             BIGINT UNSIGNED NOT NULL,
  room_type_id        BIGINT UNSIGNED NOT NULL,
  check_in            DATE            NOT NULL,
  check_out           DATE            NOT NULL,
  guest_count         INT UNSIGNED    NOT NULL DEFAULT 1,
  night_count         INT GENERATED ALWAYS AS (DATEDIFF(check_out, check_in)) STORED,
  status              ENUM('PENDING_PAYMENT','CONFIRMED','CANCELLED','EXPIRED','COMPLETED')
                        NOT NULL DEFAULT 'PENDING_PAYMENT',
  total_amount        DECIMAL(15, 2)  NOT NULL,
  hold_expires_at     DATETIME        NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_bookings_code (booking_code),
  UNIQUE KEY uq_bookings_user_idempotency (user_id, idempotency_key),
  CONSTRAINT chk_bookings_dates        CHECK (check_out > check_in),
  CONSTRAINT chk_bookings_pending_hold CHECK (status <> 'PENDING_PAYMENT' OR hold_expires_at IS NOT NULL)
) ENGINE=InnoDB;

CREATE TABLE room_availability (
  room_id    BIGINT UNSIGNED NOT NULL,
  stay_date  DATE            NOT NULL,
  price      DECIMAL(15, 2)  NOT NULL,
  status     ENUM('OPEN','HELD','BOOKED','CLOSED') NOT NULL DEFAULT 'OPEN',
  booking_id BIGINT UNSIGNED NULL,
  PRIMARY KEY (room_id, stay_date),
  KEY idx_room_avail_date_status (stay_date, status, room_id, price, booking_id),
  CONSTRAINT chk_room_avail_booking_status CHECK (
    (status IN ('OPEN','CLOSED') AND booking_id IS NULL) OR
    (status IN ('HELD','BOOKED') AND booking_id IS NOT NULL)
  )
) ENGINE=InnoDB;
```

## Concurrency control, idempotency, and stored procedures

All booking transactions run under InnoDB's default `REPEATABLE READ` isolation using explicit row locks (`SELECT ... FOR UPDATE`) [2, 3]. Rather than switching to `SERIALIZABLE`, `sp_create_booking` locks only the rows needed for one booking request, allowing bookings for different room types to execute concurrently.

**Preventing double booking and deadlocks.** When a guest requests a stay from `check_in` to `check_out`:

1. `sp_create_booking` first locks the guest's row in `users` (`FOR UPDATE`), serializing duplicate clicks from the same user and checking `idempotency_key` before touching inventory.
2. It then locks the requested row in `room_types` by primary key (`FOR UPDATE`), so competing bookings for the same room type execute one after another without gap-lock deadlocks, while other room types remain free.
3. Next, it reclaims any overdue `PENDING_PAYMENT` holds for that room type and date window (`FOR UPDATE SKIP LOCKED`), then scans candidate rooms in ascending `rooms.id` order and locks the required `room_availability` nights in `(room_id, stay_date)` primary-key order.
4. It selects the first room that is `OPEN` across all requested nights, inserts the `bookings` and `booking_nights` rows, and updates `room_availability` to `HELD` with `WHERE status = 'OPEN'`. If `ROW_COUNT()` differs from the number of nights, the transaction rolls back; otherwise it commits. A competing guest waits for the lock, finds no open room, and receives `ROOM_UNAVAILABLE`.

**Handling retried requests (idempotency).** The web client generates a random `idempotency_key` per booking attempt. Because step 1 locks `users(p_user_id)` before searching rooms, a retried request with the same key and matching `(room_type_id, check_in, check_out, guest_count)` returns the existing booking even if that booking took the last room. Reusing the same key with different stay parameters raises `IDEMPOTENCY_KEY_REUSED`.

All business mutations are encapsulated in 26 stored procedures (21 in `sql/03_objects.sql` and 5 account procedures in `sql/04_security.sql`), supported by 2 functions, 15 triggers, and 4 scheduled events (Table 7).

{{table:Stored procedures, functions, triggers, and scheduled events.}}
| Category | Count | Database objects |
|---|---|---|
| Booking & payment | 5 SPs | `sp_create_booking`, `sp_confirm_payment`, `sp_cancel_booking`, `sp_expire_holds`, `sp_complete_stays` |
| Search & reviews | 2 SPs | `sp_search_available_stays`, `sp_submit_review` |
| Inventory & stats | 5 SPs | `sp_add_room`, `sp_set_nightly_price`, `sp_set_room_closed`, `sp_extend_availability`, `sp_refresh_daily_stats` |
| Catalog management | 9 SPs | `sp_upsert_property`, `sp_delete_property`, `sp_upsert_room_type`, `sp_delete_room_type`, `sp_update_room`, `sp_delete_room`, `sp_upsert_amenity`, `sp_delete_amenity`, `sp_set_property_amenity` |
| Account & security | 5 SPs | `sp_register_user`, `sp_get_login_user`, `sp_set_user_phone`, `sp_get_user_phone`, `sp_admin_update_user` |
| Functions | 2 FNs | `fn_occupancy_rate`, `fn_is_stay_available` |
| Triggers | 15 TRGs | State-machine validation on `bookings`; review eligibility on `reviews`; audit-log triggers on `bookings`, `payments`, `room_types`, `users`; outbox triggers on `bookings` and `payments` |
| Scheduled events | 4 EVs | `ev_expire_holds` (1 min), `ev_extend_availability` (daily), `ev_complete_stays` (hourly), `ev_refresh_daily_stats` (daily) |

## Indexes, partitioning, and views

Beyond primary keys and single-column unique keys, 21 secondary and composite indexes serve the system's operational and reporting queries (Table 8). On `room_availability`, `idx_room_avail_date_status (stay_date, status, room_id, price, booking_id)` is a covering index so date-range availability searches read index entries without extra table lookups. `EXPLAIN` checks on the seed dataset confirm range/ref index access on core paths: locking 3 nights reads 3 rows via `PRIMARY`, finding expired holds reads 1 row via `idx_bookings_status_hold`, guest booking history performs a backward scan via `idx_bookings_user_created`, releasing a booking's nights uses `idx_room_avail_booking`, weekly revenue scans `idx_booking_nights_stay_date`, and audit lookup by record uses `idx_audit_table_record`.

{{table:Secondary indexes and supported queries.}}
| Table | Index | Columns | Query served |
|---|---|---|---|
| `users` | `idx_users_role_status` | `role, status` | Admin user list filters |
| `properties` | `idx_properties_status_city` | `status, city` | Active catalog by city |
| `properties` | `idx_properties_host` | `host_id` | Host's properties; FK |
| `property_amenities` | `idx_property_amenities_amenity` | `amenity_id` | Properties by amenity; FK |
| `room_types` | `idx_room_types_price_cap` | `base_price, capacity` | Price/capacity filter (to be evaluated in Activity 4) |
| `rooms` | `idx_rooms_type_property` | `room_type_id, property_id` | Candidate rooms of a type; composite FK |
| `room_availability` | `idx_room_avail_date_status` | `stay_date, status, room_id, price, booking_id` | Covering index for date-range search & overdue-hold reclaim |
| `room_availability` | `idx_room_avail_booking` | `booking_id` | Confirm or release a booking's nights; FK |
| `bookings` | `idx_bookings_user_created` | `user_id, created_at` | Guest booking history, newest first; FK |
| `bookings` | `idx_bookings_status_hold` | `status, hold_expires_at` | Minute-level expiry scan (`sp_expire_holds`) |
| `bookings` | `idx_bookings_room_type_dates` | `room_type_id, check_in, check_out, status` | Room-type bookings in a date window; FK |
| `bookings` | `idx_bookings_created_status` | `created_at, status` | Monthly booking counts by status |
| `booking_nights` | `idx_booking_nights_room_date` | `room_id, stay_date` | Per-room booking history; FK |
| `booking_nights` | `idx_booking_nights_stay_date` | `stay_date, room_id` | Date-range revenue aggregation |
| `payments` | `idx_payments_booking_status` | `booking_id, status` | Payments of a booking; FK |
| `payments` | `idx_payments_paid_at` | `paid_at` | Payments settled in a period |
| `daily_property_stats` | `idx_daily_stats_date` | `stat_date` | System-wide daily rollups |
| `audit_logs` | `idx_audit_table_record` | `table_name, record_id, changed_at` | Audit history of one entity record |
| `audit_logs` | `idx_audit_changed_by` | `changed_by, changed_at` | All actions performed by one user |
| `outbox_events` | `idx_outbox_created_at` | `created_at` | Inspect or purge old outbox rows |
| `consumer_inbox` | `idx_consumer_inbox_processed` | `processed_at` | Purge old processed-event IDs |

**Partitioning.** Only `audit_logs` is partitioned, using `RANGE COLUMNS (changed_at)` into 19 partitions: one per month from `p2026_01` through `p2027_06` plus `p_future` (`MAXVALUE`) [5]. Audit logs grow continuously, are queried by time window, and can be archived cheaply with `DROP PARTITION`. After June 2027 new rows go to `p_future`; an administrator adds further months with `REORGANIZE PARTITION`. Neither `bookings` nor `room_availability` is partitioned because InnoDB forbids foreign keys on partitioned tables. An earlier expression-based formula (`YEAR(changed_at) * 100 + MONTH(changed_at)`) scanned all 19 partitions for a one-month filter; switching to `RANGE COLUMNS (changed_at)` prunes the same query to 1 of 19 partitions (`p2026_12`).

**Views.** Ten views in `sql/03_objects.sql` support the web UI and analytics dashboards (Table 9; full SQL definitions in Appendix C). `v_booking_detail` was rewritten from pre-grouped full-table subqueries to correlated indexed lookups per returned booking so single-booking and per-guest queries avoid scanning all `booking_nights` and `payments`.

{{table:Database views in `sql/03_objects.sql`.}}
| View | Purpose | SQL technique |
|---|---|---|
| `v_property_catalog` | Public listing with room counts, min/max price, rating, amenities | Pre-aggregated derived joins |
| `v_booking_detail` | One row per booking with assigned room, latest payment, and review | Joins + correlated indexed lookups |
| `v_report_daily_revenue` | System daily revenue, weighted occupancy, running total, 7-day avg | `SUM() OVER`, `AVG() OVER` |
| `v_report_daily_property_revenue` | Daily revenue and moving averages per property | Window functions with `PARTITION BY` |
| `v_report_monthly_revenue` | Monthly revenue and month-over-month growth | `LAG()` |
| `v_report_annual_revenue` | Annual revenue and year-over-year growth | `LAG()` |
| `v_report_occupancy_adr` | 90-day occupancy, ADR, and RevPAR per property | Conditional aggregation |
| `v_report_cancellation_rate` | Monthly cancellation rate by property | `GROUP BY` |
| `v_report_top_properties` | Revenue ranking across properties | `RANK()`, `DENSE_RANK()` |
| `v_audit_summary` | Audit log joined with actor name and email | `LEFT JOIN users` |

# Security Design

Database access is controlled through five least-privilege MySQL accounts, `SQL SECURITY DEFINER` routines, column-level grants, encryption of sensitive fields, and trigger-based auditing (`sql/04_security.sql`).

## Accounts and least privilege

All procedures and views run under `SQL SECURITY DEFINER`, so `vinbnb_app` and `vinbnb_staff` mutate bookings, payments, and catalog rows only through validated procedures without holding direct `INSERT`, `UPDATE`, or `DELETE` grants on core tables (Table 10). Human accounts (`vinbnb_admin`, `vinbnb_analyst`, `vinbnb_staff`) enforce 90-day password expiration and lock for 1 day after 5 failed logins; `vinbnb_app` and `vinbnb_cdc` omit automatic lockout so a bad credential probe cannot take down the web service or event pipeline. All accounts except `vinbnb_cdc` require TLS (`REQUIRE SSL`).

{{table:MySQL accounts and privileges in `sql/04_security.sql`.}}
| Account | Allowed | Denied / restricted |
|---|---|---|
| `vinbnb_admin` | `ALL PRIVILEGES ON vinbnb.*` (TLS, 90-day expiry, 5-try lockout) | No privileges outside `vinbnb` |
| `vinbnb_app` | `EXECUTE` on 22 app procedures + `fn_is_stay_available`; `SELECT` on catalog/reporting views, catalog tables, safe columns of `users` and `room_availability`; `SELECT, INSERT` on `consumer_inbox` (TLS) | No direct `INSERT`/`UPDATE`/`DELETE` on `bookings`, `payments`, `room_availability`, `users`, or `audit_logs`; cannot read `users.password_hash` or `users.phone_encrypted` directly |
| `vinbnb_analyst` | `SELECT` on the 7 `v_report_*` analytical views only (TLS, expiry, lockout) | All base tables, PII, audit logs, and procedures |
| `vinbnb_staff` | `SELECT` on safe `users` columns, `v_property_catalog`, `room_types`, `rooms`, `amenities`; `EXECUTE` on 6 catalog/pricing procedures (TLS, expiry, lockout) | Bookings, payments, reviews, user role changes, raw table writes |
| `vinbnb_cdc` | `REPLICATION SLAVE, REPLICATION CLIENT, RELOAD, SHOW DATABASES` on `*.*`; `SELECT` on `outbox_events` | All writes and direct queries on other `vinbnb` tables |

## Data protection, audit trail, and injection defense

- **Passwords and phone numbers.** `sp_register_user` forces every self-registration to `role = 'GUEST'` and accepts only 60-character bcrypt hashes computed by Node.js. `sp_get_login_user` returns one active account by exact email so `vinbnb_app` cannot dump all hashes. Phone numbers are encrypted in `sp_set_user_phone` with AES-256-CBC [6] using a fresh 16-byte `RANDOM_BYTES(16)` IV stored ahead of the ciphertext (`VARBINARY(255)`), with the 32-byte key supplied from the application environment and never stored in MySQL. `sp_get_user_phone` decrypts a number only for the account owner or an active `ADMIN`.
- **Audit trail.** Procedures set the session variable `@current_user_id` before modifying protected rows. Triggers write `INSERT`, `UPDATE`, and `DELETE` events on `bookings` and `payments`, and `UPDATE` and `DELETE` events on `room_types` and `users`, with `old_data` and `new_data` JSON payloads to `audit_logs`; password hashes and encrypted phones are never written to `audit_logs`. `sp_admin_update_user` also prevents admins from demoting or blocking themselves.
- **SQL injection defense.** All backend queries and procedure calls use prepared statements with bound parameters rather than string concatenation; `sql/07_demo_injection.sql` demonstrates how crafted inputs fail harmlessly.

# Changes Since the Proposal and Sample Data

## Changes since the proposal

The 15-table architecture and physical room-night inventory model remain faithful to the initial proposal. Testing invalid inputs against the first schema draft exposed edge cases that were closed before freezing `sql/01_schema.sql`:

- Changed `booking_nights` primary key from `(booking_id, room_id, stay_date)` to `(booking_id, stay_date)` so one booking cannot occupy two rooms on the same night.
- Added the functional unique index `uq_payments_one_settled` on `CASE WHEN status IN ('SUCCEEDED', 'REFUNDED') THEN booking_id END` so a booking can have at most one settled payment while still allowing multiple failed retries.
- Added status-timestamp CHECK constraints (`chk_bookings_pending_hold`, `chk_bookings_confirmed_at`, `chk_bookings_cancelled_at`, `chk_payments_paid_at`) so pending holds always expire and settled states always carry timestamps.
- Switched `audit_logs` partitioning from an expression formula to `RANGE COLUMNS (changed_at)` so date filters prune to 1 of 19 partitions.
- Added `bookings.idempotency_key` with `uq_bookings_user_idempotency` to make web booking submissions idempotent on network retries.
- Removed `room_types.currency` (all amounts are VND, preventing mixed-currency sums), dropped two redundant indexes, and added operational columns required by procedures and events (`booking_code`, `guest_count`, `confirmed_at`, `cancelled_at`, `cancellation_reason`, `event_version`, `payment_method`, `transaction_ref`, `total_rooms`, `cancelled_bookings`, `amenities.code`, `amenities.icon`, `event_type`).

## Sample data loading

Two deterministic SQL seed scripts populate the database using parent-before-child insertion order (`users` → `properties` → `amenities` → `room_types` → `rooms` → `room_availability` → `bookings` → `booking_nights` → `payments` → `reviews`). Both scripts anchor all stay dates relative to `CURDATE()` so demos never expire, derive pseudo-random values from `CRC32` rather than `RAND()` so automated tests see identical IDs on every build, and generate nightly availability via a set-based recursive CTE before triggers are installed (`03_objects.sql`) so seeding does not flood `audit_logs` or `outbox_events`. All names, emails, and phones are synthetic, with bcrypt password hashes and AES-256-CBC encrypted phones.

- **Development and demo seed (`sql/02_seed.sql`).** Loads 12 users (1 admin, hosts, and guests), 6 properties, 11 room types, 27 physical rooms, 12,285 `room_availability` rows (90 past days and 365 future days per room), 256 bookings spanning all five statuses, 628 `booking_nights`, 240 payments, and 95 reviews.
- **Performance benchmark seed (`sql/05_perf_seed.sql`).** Scales the dataset to 250 properties, 1,500 rooms, ~695,000 inventory rows (455 nights per room), 36,362 bookings, and 20,000 audit rows for NFR3 testing (`sql/05_perf.sql`).

Scripts run on an empty MySQL 8.4 instance in exact order: `01_schema.sql`, `02_seed.sql`, `03_objects.sql`, `04_security.sql`, followed by the `06_tests_*.sql` and `06_tests_security.sh` suites.

# Task Division, Schedule, and Verification

## Task division

All four members contribute to the final report, presentation slides, and live demonstration, and defend their assigned components during Q&A (Table 11).

{{table:Task division across Group 12.}}
| Member | Student ID | Role and responsibilities | Deliverables |
|---|---|---|---|
| Vu Hoang Tue Anh | V202401619 | Requirements, ERD, normalization, schema verification; backend API core; Redis, Debezium, and Kafka pipeline | Design document, `06_tests_schema.sql`, Node.js API, event pipeline |
| Nguyen Tan Phuc | V202502033 | DDL, stored procedures, triggers, views, scheduled events, functions, reporting queries | `01_schema.sql`, `03_objects.sql`, `03_reporting_queries.sql`, `06_tests_part2.sql` |
| Tran Cao Bao Thy | V202502523 | Deterministic seed data, database security and privilege matrix, performance tuning and benchmarks | `02_seed.sql`, `04_security.sql`, `05_perf_seed.sql`, `05_perf.sql`, `06_tests_security.sh`, `07_demo_injection.sql` |
| Nguyen Thi Quynh Trang | V202502665 | Web frontend (Guest and Admin portals), analytics dashboard, end-to-end testing | Web application UI, E2E test report |

## Project schedule

Figure 3 shows the timeline and deliverables of Activities 1 through 5, and Table 12 tracks their status against the updated course deadlines: the Design Document is due at **23:59 on Monday, December 28, 2026**; Final Submission & Presentation Slides are due at **23:59 on Friday, January 1, 2027**; and Final Presentation & Q&A are scheduled across two sessions on **Monday, January 4 and Friday, January 8, 2027** (group presentation order to be announced).

{{tikz:gantt|Gantt chart of Activities 1 to 5 with deliverables, responsible members, and course deadlines.}}

{{table:Project schedule for Activities 1 to 5 (updated course deadlines).}}
| Activity | Target deadline | Status on Dec 28, 2026 | Remaining work |
|---|---|---|---|
| 1. Conceptual & logical design (ERD, DDL, task division) | Mon, Dec 28, 2026 (23:59) | Complete | Final review and Canvas submission of this document |
| 2. Physical implementation | Tue, Dec 29, 2026 | SQL schema, seed, objects, security, Node.js API, Redis, and Debezium/Kafka complete | Finalize remaining Admin and Guest frontend views |
| 3. Verification & validation | Wed, Dec 30, 2026 | Automated SQL, security, concurrency, and API test suites passing (Table 13) | Browser end-to-end testing across Guest and Admin flows |
| 4. Performance testing & tuning | Thu, Dec 31, 2026 | `05_perf_seed.sql` (~700k rows), `05_perf.sql`, covering index, and rewritten `v_booking_detail` ready | Capture final `EXPLAIN ANALYZE` before/after timings for final report |
| 5. Final submission & presentation | Fri, Jan 1, 2027 (23:59); Q&A Jan 4 & Jan 8, 2027 | Not started | Final report, slide deck, live demo rehearsal, and Q&A |

## Verification summary

All SQL scripts and automated suites were executed against a clean MySQL server prior to generating this document (Table 13).

{{table:Automated verification results prior to submission.}}
| Suite / check | Scope | Result |
|---|---|---|
| Schema & security bootstrap | `01_schema.sql` through `04_security.sql` on empty server | Passed (0 errors) |
| `06_tests_part2.sql` | Stored procedures, triggers, views, functions | 20 / 20 passed |
| `06_tests_schema.sql` | Negative tests on CHECKs, unique keys, and foreign keys | 46 / 46 passed |
| `06_tests_security.sh` | Least-privilege allow/deny matrix, TLS, SQL injection | 55 / 55 passed |
| `web/tests` | REST API, role checks, hostile input, reports (with & without Redis) | 43 / 43 passed |
| Concurrency stress test (NFR1) | 50 parallel bookings for last room incl. overdue-hold reclaim | 1 success, 49 rejected; 0 deadlocks across 80 rounds |
| Idempotency & CDC replay (NFR7) | 10 parallel retries with same key; 35 replayed Kafka events | 1 booking returned 10x; 35/35 duplicates skipped |
| Audit partition pruning | Single-month filter (`December 2026`) via `EXPLAIN` | 1 of 19 partitions scanned (`p2026_12`) |

# References {.unnumbered}

[1] A. Silberschatz, H. F. Korth, and S. Sudarshan. *Database System Concepts*, 7th ed. McGraw-Hill, 2019.
[2] Oracle. *MySQL 8.4 Reference Manual: Transaction Isolation Levels*. <https://dev.mysql.com/doc/refman/8.4/en/innodb-transaction-isolation-levels.html>
[3] Oracle. *MySQL 8.4 Reference Manual: Locking Reads*. <https://dev.mysql.com/doc/refman/8.4/en/innodb-locking-reads.html>
[4] Oracle. *MySQL 8.4 Reference Manual: CREATE TABLE and Generated Columns*. <https://dev.mysql.com/doc/refman/8.4/en/create-table-generated-columns.html>
[5] Oracle. *MySQL 8.4 Reference Manual: RANGE COLUMNS Partitioning*. <https://dev.mysql.com/doc/refman/8.4/en/partitioning-columns-range.html>
[6] M. Dworkin. *Recommendation for Block Cipher Modes of Operation: Methods and Techniques (CBC)*. NIST SP 800-38A, 2001.

# Appendix A. Detailed Entity-Relationship Diagrams {.appendix}

Figures 4 to 7 show every attribute and foreign key of all 15 tables, generated directly from the live database schema (`docs/erd/schema.json`). Dashed pills denote tables whose attributes appear in another figure. A question mark (`?`) marks a nullable column, and `ENUM` value lists are omitted for clarity (see Appendix B for exact definitions).

{{tikz:schema-catalog|Catalog domain: `properties`, `amenities`, `property_amenities`, `room_types`, and `rooms`. The composite foreign key `(room_type_id, property_id)` guarantees every room matches a type from its own property.}}

{{tikz:schema-booking|Accounts, bookings, payments, and reviews: `users`, `bookings`, `payments`, and `reviews`.}}

{{pagebreak}}

{{tikz:schema-inventory|Room-night inventory: live sellable state (`room_availability`) and immutable booked price history (`booking_nights`).}}

{{tikz:schema-events|Supporting tables: `daily_property_stats`, partitioned `audit_logs`, `outbox_events`, and `consumer_inbox`.}}

# Appendix B. Table Definitions {.appendix}

Complete `CREATE TABLE` statements from `sql/01_schema.sql` (comments stripped for brevity). Triggers, procedures, views, events, and privileges are in `sql/03_objects.sql` and `sql/04_security.sql`.

{{ddl}}

# Appendix C. View Definitions {.appendix}

Complete `CREATE OR REPLACE VIEW` statements from Section 5 of `sql/03_objects.sql` (comments stripped for brevity).

{{views}}
