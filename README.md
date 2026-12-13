<div align="center">
 
# Vinbnb
 
**A database-first hotel booking and property management system.**
 
Transactional room inventory · In-database business rules · Change data capture
 
<p>
  <img src="https://img.shields.io/badge/MySQL-8.4-4479a1?logo=mysql&amp;logoColor=white" alt="MySQL 8.4">
  <img src="https://img.shields.io/badge/Node.js-22-339933?logo=nodedotjs&amp;logoColor=white" alt="Node.js 22">
  <img src="https://img.shields.io/badge/Express-111111?logo=express&amp;logoColor=white" alt="Express">
  <img src="https://img.shields.io/badge/Apache_Kafka-231f20?logo=apachekafka&amp;logoColor=white" alt="Apache Kafka">
  <img src="https://img.shields.io/badge/Debezium-CDC-6bb536" alt="Debezium CDC">
  <img src="https://img.shields.io/badge/Docker-Compose-2496ed?logo=docker&amp;logoColor=white" alt="Docker Compose">
</p>
 
COMP3030 Databases and Database Systems · Final Group Project · Fall 2026
 
[Overview](#project-overview) · [Requirements](#requirements) · [Architecture](#system-architecture) · [Database](#database-design) · [Tech stack](#tech-stack) · [Team](#team-members-and-roles) · [Timeline](#project-timeline)
 
</div>
 
---
 
## Project overview
 
Vinbnb helps small hotel and homestay operators manage properties, rooms, nightly prices and bookings, while guests search for rooms and reserve them online.
 
The core question: **how can many guests compete for the last room without it being sold twice?**
 
| Problem | Our approach |
|---|---|
| **Double booking** when guests book at the same moment | One row per room per night, locked with `SELECT ... FOR UPDATE` |
| **Lost price history** after a price change | Each booked night keeps its own price snapshot |
| **No business insight** | Reporting views for revenue, occupancy, ADR and cancellation rate |
| **Data and events out of step** | Transactional outbox, Debezium CDC and Kafka |
 
---
 
## Requirements
 
### Actors
 
| Actor | Description |
|---|---|
| Guest | Searches, books, pays (simulated), cancels and reviews completed stays |
| Host / Staff | Manages their own properties, rooms, prices and closed dates |
| Admin | Manages users and roles, views the audit log and system-wide reports |
| Analyst | Read-only access to reporting views |
 
### Functional requirements
 
| ID | Area | What the system does |
|---|---|---|
| FR1 | Authentication and roles | Register, log in, log out; each user has one role (GUEST, HOST, ADMIN); hosts manage only their own properties |
| FR2 | Catalog management | CRUD, search, filter, sort and pagination for properties, room types, rooms and amenities |
| FR3 | Inventory and pricing | Generate 365 days of availability per room; set nightly prices; close dates for maintenance |
| FR4 | Booking | Search by city, dates and guests; 15-minute hold; simulated payment; automatic hold expiry; no cancellation from the check-in day |
| FR5 | Reviews | A guest can review only after their own completed stay |
| FR6 | Analytics | Daily, monthly and annual revenue, occupancy, ADR, cancellation rate, top properties, dashboard and CSV export |
| FR7 | Audit | Changes to bookings, payments, prices and user roles are logged with who, when, old and new values |
| FR8 | Event pipeline | Booking and payment events go to an outbox, are captured by Debezium, published to Kafka and processed once in effect |
 
### Non-functional requirements
 
| ID | Quality | How we measure it |
|---|---|---|
| NFR1 | **Consistency** | 50 parallel requests for the last room give exactly 1 success |
| NFR2 | **Security** | Allow/deny test matrix per account; SQL injection tests |
| NFR3 | **Performance** | `EXPLAIN ANALYZE` and timings before/after tuning on about 700k inventory rows |
| NFR4 | **Integrity** | Test script for every constraint, foreign key and trigger |
| NFR5 | **Reproducibility** | Fresh clone, `docker compose up` and numbered SQL scripts |
| NFR6 | **Usability** | Guest, host and admin flows work in a web browser |
| NFR7 | **Event reliability** | Rollback leaves no event; replayed events are processed once |
 
---
 
## System architecture
 
![Vinbnb system architecture](docs/images/architecture.png)
 
### Event flow
 
| Step | Flow | Why it matters |
|---|---|---|
| 1 | Web app calls a stored procedure | Business rules stay inside the database |
| 2 | Trigger writes to `outbox_events` | The change and its event commit or roll back together |
| 3 | Debezium reads the binary log | Only committed changes are captured, without polling |
| 4 | Kafka delivers the event | Follow-up work runs separately from the booking |
| 5 | Consumer checks `consumer_inbox` | A redelivered event is not processed twice |
 
---
 
## Database design
 
### How the inventory model works
 
`room_availability` has the primary key **`(room_id, stay_date)`**: one row is one physical room on one night.
 
| Room | Stay date | Status | Booking |
|---|---|---|---|
| Room A | 2026-12-20 | OPEN | none |
| Room A | 2026-12-21 | HELD | booking 1 |
| Room B | 2026-12-20 | OPEN | none |
| Room B | 2026-12-21 | OPEN | none |
 
For a stay from December 20 to 22, only Room B qualifies, because the **same room** must be open on every night.
 
### Core entities
 
| # | Entity | Purpose | Key attributes |
|---|---|---|---|
| 1 | `users` | Accounts for all roles | id, full_name, email (unique), password_hash, phone_encrypted, role, status |
| 2 | `properties` | Hotel or homestay | id, host_id, name, city, address, status |
| 3 | `amenities` | Wi-Fi, pool, parking | id, name |
| 4 | `property_amenities` | Property and amenity (M:N) | property_id, amenity_id |
| 5 | `room_types` | Room category | id, property_id, name, capacity, base_price |
| 6 | `rooms` | Physical room | id, room_type_id, property_id, room_number |
| 7 | `room_availability` | One room on one night | room_id, stay_date, price, status, booking_id |
| 8 | `bookings` | Reservation | id, user_id, room_type_id, check_in, check_out, night_count, status, total_amount, hold_expires_at |
| 9 | `booking_nights` | Price snapshot per booked night | booking_id, room_id, stay_date, price |
| 10 | `payments` | Payment attempts | id, booking_id, amount, status, paid_at |
| 11 | `reviews` | Guest reviews | id, booking_id (unique), rating 1 to 5, comment |
| 12 | `audit_logs` | Change history | id, table_name, record_id, action, old_data, new_data, changed_by, changed_at |
| 13 | `daily_property_stats` | Reporting table | property_id, stat_date, revenue, nights_sold, occupancy_rate |
 
![Vinbnb core entities](docs/images/erd_conceptual.png)
 
### Event tables
 
| Table | Purpose | Key attributes |
|---|---|---|
| `outbox_events` | Events captured by Debezium | event_id, aggregate_type, aggregate_id, aggregate_version (unique together), payload, created_at |
| `consumer_inbox` | Deduplication | consumer_name, event_id (primary key), processed_at |
 
### Key design decisions
 
Each decision below answers a concrete problem. Where it matters, the last column explains why we did not take the simpler route.
 
#### 1. Inventory and booking
 
| Decision | Problem it solves | Why not the alternative |
|---|---|---|
| **One row per room per night** (`room_availability`, PK `(room_id, stay_date)`) with its own `price` and `status` | A stay is valid only if the *same* room is free on *every* night; each night can have its own price and can be closed for maintenance | Counting free rooms per date says "1 room free each night" even when it is Room A one night and Room B the next, which is not a bookable stay |
| **365 days of rows generated in advance**, kept up to date by `ev_extend_availability` (daily) and `sp_add_room` (new rooms) | Booking only *updates* rows that already exist, so the transaction knows exactly which rows to lock. Storage stays bounded: rooms × 365 (2,000 rooms ≈ 730,000 rows) | Creating rows at booking time lets two guests insert the same night at the same moment; rows that don't exist yet can't be locked |
| **`SELECT ... FOR UPDATE` in `(room_id, stay_date)` order**, then `UPDATE ... SET status = 'HELD' WHERE ... AND status = 'OPEN'` and check the number of updated rows | Two guests racing for the last room: the second waits, then sees `HELD` and fails with `ROOM_UNAVAILABLE`. Locking in one fixed order avoids deadlocks | `SERIALIZABLE` locks far more than needed and causes more deadlocks under load |
| **15-minute `HELD` state**, released by `ev_expire_holds` (every minute) and inside `sp_create_booking` | The room is reserved while the guest pays, but is not blocked forever if they leave | Booking straight to `BOOKED` blocks rooms that are never paid for; no hold lets someone else take the room mid-payment |
 
#### 2. Data integrity
 
| Decision | Problem it solves |
|---|---|
| `CHECK ((booking_id IS NULL) = (status IN ('OPEN','CLOSED')))` on `room_availability` | A `HELD`/`BOOKED` night can never be stored without a booking, and a free night can never point at one |
| Composite FK `rooms(room_type_id, property_id)` → `room_types(id, property_id)` | A room can never belong to another property's room type. `rooms.property_id` is a deliberate redundancy kept only to enforce this |
| `night_count` as a **generated column** `DATEDIFF(check_out, check_in)` | The night count can never disagree with the dates |
| `CHECK (check_out > check_in)`, non-negative amounts, `ENUM` statuses | Invalid values are rejected by the database itself, not only by the web app |
| **Booking status rules** enforced by a `BEFORE UPDATE` trigger (see the state diagram below) | Illegal jumps such as `CANCELLED → CONFIRMED` are rejected whatever code runs the update |
| `ON DELETE RESTRICT` on bookings and payments | Booking and payment history can never disappear because a user or property was deleted |
| `reviews.booking_id` is `UNIQUE` + a `BEFORE INSERT` trigger checks the booking is the guest's own `COMPLETED` stay | One review per stay, and only from someone who actually stayed |
 
#### 3. History, reporting and performance
 
| Decision | Problem it solves | Why not the alternative |
|---|---|---|
| **Price snapshot** in `booking_nights` | Changing a room's price never rewrites what past guests paid; revenue reports stay correct | Reading the price from `room_availability` would change old bookings. This is a historical fact, not duplicated data, so it does not break 3NF |
| **`audit_logs` written by triggers** (old/new values, who, when) | Every change is recorded, even one made directly in MySQL Workbench | Logging in the web app misses changes made outside it |
| **`daily_property_stats`** refreshed nightly by `ev_refresh_daily_stats` | Dashboards read a small pre-aggregated table instead of grouping all bookings each time | A live `GROUP BY` on every page load gets slower as data grows (we measure both) |
| Composite indexes on the most frequent queries (availability search, booking history, expired-hold scan) | Each frequent query has an index that matches its filter | |
| **Partition `audit_logs` by month** only | Queries for one month scan one partition, and old months can be dropped quickly | InnoDB partitioned tables cannot have foreign keys, so tables with foreign keys (`bookings`, `room_availability`, `daily_property_stats`) stay unpartitioned |
 
#### 4. Security
 
| Decision | Problem it solves |
|---|---|
| `vinbnb_app` can `EXECUTE` procedures and read catalog views, but has **no direct `UPDATE`** on bookings, payments or inventory | Even with a bug in the web app, bookings and inventory can only change through the validated procedures |
| `vinbnb_analyst` reads reporting views only | People who only need reports never see passwords or personal data |
| Phone numbers encrypted with `AES_ENCRYPT` (key kept outside the database) | A leaked table dump does not expose guests' phone numbers |
| Passwords hashed with **bcrypt**, not `SHA2` | `SHA2` is fast, so stolen hashes are easy to brute-force; bcrypt is deliberately slow |
 
#### 5. Event pipeline
 
| Decision | Problem it solves | Why not the alternative |
|---|---|---|
| **Transactional outbox**: a trigger writes `outbox_events` in the same transaction as the booking or payment change | The change and its event commit or roll back together | If the app saved to MySQL and then sent to Kafka separately, a crash in between would lose the event or announce a change that never happened |
| Debezium reads the MySQL **binary log** | Only committed changes are captured, in order, without polling the tables | Polling adds load on business tables |
| `consumer_inbox` with PK `(consumer_name, event_id)` | Kafka may deliver an event twice; the second insert hits the key and is skipped, so the effect happens once | |
| **No foreign keys** on event tables | Events stay as history even after the booking they describe is deleted | |
 
### State diagrams
 
**Room-night status** (`room_availability.status`):
 
```mermaid
stateDiagram-v2
    [*] --> OPEN: window generated
    OPEN --> HELD: sp_create_booking
    HELD --> BOOKED: sp_confirm_payment
    HELD --> OPEN: hold expired / cancelled
    BOOKED --> OPEN: sp_cancel_booking
    OPEN --> CLOSED: host closes date
    CLOSED --> OPEN: host reopens date
```
 
**Booking status** (`bookings.status`, enforced by trigger):
 
```mermaid
stateDiagram-v2
    [*] --> PENDING_PAYMENT: sp_create_booking
    PENDING_PAYMENT --> CONFIRMED: payment succeeded
    PENDING_PAYMENT --> EXPIRED: 15-min hold passed
    PENDING_PAYMENT --> CANCELLED: guest cancels
    CONFIRMED --> CANCELLED: cancel before check-in day
    CONFIRMED --> COMPLETED: after check-out
    COMPLETED --> [*]
    CANCELLED --> [*]
    EXPIRED --> [*]
```
 
### Two guests, one last room
 
```mermaid
sequenceDiagram
    participant A as Guest A
    participant B as Guest B
    participant DB as MySQL (sp_create_booking)
    A->>DB: START TRANSACTION + SELECT ... FOR UPDATE (Room 101, Dec 20–21)
    B->>DB: START TRANSACTION + SELECT ... FOR UPDATE (same rows)
    Note over B,DB: B waits, rows are locked by A
    A->>DB: UPDATE status = 'HELD' WHERE status = 'OPEN' → 2 rows
    A->>DB: COMMIT
    DB-->>A: Booking created (PENDING_PAYMENT)
    Note over B,DB: Lock released, B now reads HELD
    B->>DB: UPDATE ... WHERE status = 'OPEN' → 0 rows
    DB-->>B: ROLLBACK, ROOM_UNAVAILABLE
```
 
### MySQL objects (preliminary)
 
| Type | Planned objects |
|---|---|
| Stored procedures | `sp_create_booking`, `sp_confirm_payment`, `sp_cancel_booking`, `sp_expire_holds`, `sp_add_room`, `sp_set_nightly_price`, `sp_refresh_daily_stats`, CRUD procedures |
| Triggers | Audit, booking status check, review eligibility, outbox |
| Views | `v_property_catalog`, `v_booking_detail`, revenue, occupancy and cancellation reports |
| Events | `ev_expire_holds`, `ev_extend_availability`, `ev_refresh_daily_stats` |
| Functions | `fn_occupancy_rate`, `fn_is_stay_available` |
| Tuning | Composite indexes; `audit_logs` partitioned by month |
 
### Security plan
 
| MySQL account | Privileges |
|---|---|
| `vinbnb_admin` | Full privileges on the `vinbnb` schema |
| `vinbnb_app` | `EXECUTE` on procedures and `SELECT` on catalog views; no direct update of bookings or inventory |
| `vinbnb_analyst` | `SELECT` on reporting views only |
| `vinbnb_staff` | Column-level `SELECT` on users (no password or phone); own catalog through procedures |
| `vinbnb_cdc` | Debezium only: `REPLICATION SLAVE`, `REPLICATION CLIENT`, `RELOAD`, `SHOW DATABASES`, `SELECT` on `outbox_events` |
 
---
 
## Tech stack
 
| Layer | Technology |
|---|---|
| Database | MySQL 8.4 (InnoDB), MySQL Workbench, MySQL CLI |
| Backend | Node.js 22, Express, `mysql2` prepared statements |
| Frontend | HTML, CSS, JavaScript, EJS, Chart.js |
| Authentication | bcrypt, JWT/session, role-based access |
| Event pipeline | Debezium (MySQL connector), Apache Kafka |
| Testing | SQL test scripts, Vitest, concurrency test |
| Performance | `EXPLAIN ANALYZE`, seed-data generator, k6 or Node load script |
| DevOps | Docker Compose, GitHub |
 
**Scope:** the MySQL database, Node.js backend, web UI and CDC pipeline are all part of the core system.
 
---
 
## Team members and roles
 
| Member | Student ID | Main responsibility |
|---|---|---|
| Vu Tue Anh | V202401619 | Backend core; requirements, ERD, 3NF, DDL, data dictionary; Debezium and Kafka pipeline |
| Nguyen Tan Phuc | V202502033 | Stored procedures, triggers, views, events, functions; reporting queries |
| Tran Cao Bao Thy | V202502523 | Security (accounts, grants, encryption, RBAC, injection tests); performance (seed data, indexing, partitioning, `EXPLAIN`) |
| Nguyen Thi Quynh Trang | V202502665 | Web UI, dashboard, end-to-end testing |
 
Everyone contributes to the report, slides and demo, and presents their own part in Q&A.
 
---
 
## Project timeline
 
| Date (2026) | Milestone | Activities |
|---|---|---|
| **Sun, Dec 13** | Topic registration | Finalize topic, requirements and README |
| Dec 14–18 | Design | ERD draft, normalization, first DDL, repository and Docker setup |
| Dec 19–24 | Implementation | Schema, seed data, MySQL objects, security, outbox, Debezium, Kafka, web UI |
| **Fri, Dec 25** | Design document | Final ERD, DDL scripts and task division |
| Dec 25–26 | Testing and tuning | Constraint, grant, concurrency and replay tests; `EXPLAIN` before/after |
| **Sun, Dec 27** | Final submission | Report, slides and code |
| **Mon, Dec 28** | Presentation | Demo: CRUD, concurrent booking, Kafka event, reports, permissions, performance |
 
---
 
## Planned repository structure
 
```text
.
├── sql/
│   ├── 01_schema.sql      # tables, keys, constraints
│   ├── 02_seed.sql        # sample data
│   ├── 03_objects.sql     # procedures, triggers, views, events, functions
│   ├── 04_security.sql    # accounts, grants, encryption
│   ├── 05_perf.sql        # indexes, partitioning, benchmarks
│   └── 06_tests.sql       # database tests
├── web/                   # Node.js + Express application
├── docker/debezium/       # connector config
├── docs/                  # ERD, report, slides
└── docker-compose.yml
```
 
