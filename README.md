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
 
[Overview](#project-overview) · [Requirements](#requirements) · [Architecture](#system-architecture) · [Website](#website) · [Database](#database-design) · [Tech stack](#tech-stack) · [Team](#team-members-and-roles) · [Timeline](#project-timeline)
 
</div>
 
---
 
## Project overview
 
Vinbnb helps small hotel and homestay operators manage properties, rooms, nightly prices and bookings, while guests search for rooms and reserve them online.
 
The core question: **how can many guests compete for the last room without it being sold twice?**
 
| Problem | Our approach |
|---|---|
| **Double booking** when guests book at the same moment | One row per room per night, locked with `SELECT ... FOR UPDATE` |
| **Double click** or a repeated request | Idempotency key stored with the booking |
| **Lost price history** after a price change | Each booked night keeps its own price snapshot |
| **No business insight** | Reporting views for revenue, occupancy, ADR and cancellation rate |
| **Data and events out of step** | Transactional outbox, Debezium CDC and Kafka |
 
---
 
## Requirements
 
### Actors
 
| Actor | Access channel | Description |
|---|---|---|
| Guest | Web portal & API | Searches, books, pays (simulated), cancels and reviews completed stays |
| Admin | Web portal & API | Manages properties, rooms, prices, amenities, users and roles; views the audit log and system-wide reports |
| Host | Web portal & API | Manages only their own hotels, rooms and prices, and sees their calendar and bookings; ownership is enforced in every management procedure |
| Staff / Analyst | MySQL accounts only (no web portal) | Least-privilege database accounts: `vinbnb_staff` manages catalog via procedures; `vinbnb_analyst` reads reporting views only |
 
### Functional requirements
 
| ID | Area | What the system does |
|---|---|---|
| FR1 | Authentication and roles | Register, log in, log out; each user has one role (GUEST, HOST, ADMIN); hosts manage only their own properties |
| FR2 | Catalog management | CRUD, search, filter, sort and pagination for properties, room types, rooms and amenities |
| FR3 | Inventory and pricing | Generate 365 days of availability per room; set nightly prices; close dates for maintenance |
| FR4 | Booking | Search by city, dates and guests; 15-minute hold; simulated payment; automatic hold expiry; a repeated click never books twice; no cancellation from the check-in day |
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
| NFR6 | **Usability** | Guest, host and admin flows work in a web browser; checked with end-to-end tests |
| NFR7 | **Event reliability** | Rollback leaves no event; replayed events are processed once |
 
---
 
## System architecture
 
![System architecture: the browser calls the web service, which calls MySQL and optionally Redis; Debezium, Kafka and the worker handle events after the commit](docs/diagrams/png/system-architecture.png)

MySQL alone keeps the data correct. If Redis stops, the site is only without cache; if Kafka or Debezium stops, bookings continue and the events arrive later.

## Run the project

Needs Docker with about 4 GB of memory.

```bash
git clone https://github.com/tcbaothy07/VinUni-Database-Project-Vinbnb.git
cd VinUni-Database-Project-Vinbnb
docker compose up -d --build --wait     # first start: a few minutes
curl http://localhost:3000/health
docker compose down                     # stop, keep the data (add -v to delete it)
```

| What | Where |
|---|---|
| Website | `http://localhost:3000` |
| API | `http://localhost:3000/api`, see [`web/README.md`](web/README.md) |
| MySQL | `127.0.0.1:3307`, accounts in `sql/04_security.sql`, root password `Dev_Root_2026!` |
| Demo log-in | `admin@example.com`, `host.hai@example.com`, `guest5@example.com`; password `Vinbnb@123` |
| Events | `docker compose logs -f worker` |

MySQL loads `sql/01` to `sql/04` only when its volume is empty. After changing one of these files, run `docker compose down -v` and start again. Ports and passwords can be changed in `.env` (see `.env.example`).

### Sample data

The sample data is in `sql/02_seed.sql`. It loads automatically on the first start: 12 users, 6 hotels, 27 rooms, 12,285 room-nights and 256 bookings. All dates are relative to the day it is loaded.

To delete everything and load it again:

```bash
docker compose down -v
docker compose up -d --build --wait
```

The large dataset for the performance tests (about 700,000 rows) is loaded separately, see [`docs/PERFORMANCE_SECURITY.md`](docs/PERFORMANCE_SECURITY.md).

### Tests

Run the tests on a fresh database, in this order:

```bash
for f in 06_tests_part2 06_tests_schema; do
  docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!' -t vinbnb < sql/$f.sql
done
bash sql/06_tests_security.sh
cd web && npm install && npm test
npm run test:browser  # clicks through the website in Chrome or Edge
npm run test:race     # 50 parallel bookings, repeated requests, late payments
```

Expected: 20, 46, 55, 52 and 10 passed, then `All concurrency tests passed.` What each test checks is in [`docs/TESTING.md`](docs/TESTING.md).
 
### Event flow
 
![Event flow: a booking change and its outbox row commit together, Debezium and Kafka carry the event, and the worker processes it once](docs/diagrams/png/event-flow.png)

| Step | Flow | Why it matters |
|---|---|---|
| 1 | Web app calls a stored procedure | Business rules stay inside the database |
| 2 | Trigger writes to `outbox_events` | The change and its event commit or roll back together |
| 3 | Debezium reads the binary log | Only committed changes are captured, without polling |
| 4 | Kafka delivers the event | Follow-up work runs separately from the booking |
| 5 | Consumer checks `consumer_inbox` | A redelivered event is not processed twice |
| 6 | Unreadable messages go to `vinbnb.events.dlq` | One bad message does not block the others |
 
---
 
## Website

The website is for guests, hosts and admins. It has no business rules of its own: every page calls the API, and MySQL decides.

| Search | Hotel page |
|---|---|
| ![Search results with filters, sorting and the total price of each stay](docs/screenshots/search.png) | ![Hotel page with photos, score and the booking box](docs/screenshots/hotel.png) |
| **Booking with the 15-minute hold** | **Dashboard** |
| ![Booking page with the countdown and the payment button](docs/screenshots/booking.png) | ![Dashboard with revenue, occupancy and charts](docs/screenshots/dashboard.png) |
| **Hotel management** | **Calendar** |
| ![List of hotels with search, filters and sorting](docs/screenshots/hotels.png) | ![Calendar with free, waiting and booked nights](docs/screenshots/calendar.png) |

| Who | What they can do |
|---|---|
| Everyone | Search by city, dates and guests, filter and sort, see rooms, prices, facilities and reviews, register |
| Guest | Reserve and pay within 15 minutes, cancel, review a finished stay, see all own bookings |
| Host | Add, edit and delete own hotels, room types and rooms, choose facilities, see the calendar and the bookings |
| Admin | The same for all hotels, and also the dashboard with CSV export, users and roles, and the audit log |

Hotel photos: [SmartHotel360](https://github.com/microsoft/SmartHotel360-Backend) (MIT). Icons: [Lucide](https://lucide.dev) (ISC). Fonts: Lexend and Manrope (OFL). The licences are next to the files in `web/public`.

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
| 8 | `bookings` | Reservation | id, booking_code, idempotency_key, user_id, room_type_id, check_in, check_out, night_count, status, total_amount, hold_expires_at |
| 9 | `booking_nights` | Price snapshot per booked night | booking_id, room_id, stay_date, price |
| 10 | `payments` | Payment attempts | id, booking_id, amount, status, paid_at |
| 11 | `reviews` | Guest reviews | id, booking_id (unique), rating 1 to 5, comment |
| 12 | `audit_logs` | Change history | id, table_name, record_id, action, old_data, new_data, changed_by, changed_at |
| 13 | `daily_property_stats` | Reporting table | property_id, stat_date, revenue, nights_sold, occupancy_rate |
 
![Vinbnb entity-relationship diagram](docs/erd/png/01-er-overview.png)

Full design document (requirements, ERD, 3NF proof, DDL, project plan): [`docs/erd/Vinbnb_Design_Document.pdf`](docs/erd/Vinbnb_Design_Document.pdf). Detailed diagrams per domain are in [`docs/erd/png`](docs/erd/png).
 
### Event tables
 
| Table | Purpose | Key attributes |
|---|---|---|
| `outbox_events` | Events captured by Debezium | event_id, aggregate_type, aggregate_id, aggregate_version (unique together), payload, created_at |
| `consumer_inbox` | Deduplication | consumer_name, event_id (primary key), processed_at |
 
### Key design decisions
 
#### Why this design
 
**1. One row per room per night.** A stay is bookable only if the *same* room is free on *every* night. Counting free rooms per date is not enough: "1 room free each night" can mean Room A one night and Room B the next, which no guest can book. Storing each room-night as a row also gives every night its own price and lets a host close single dates for maintenance.
 
**2. 365 days of rows generated in advance.** Because every sellable room-night already exists, a booking only *updates* rows, so the transaction knows exactly which rows to lock. If rows were created at booking time, two guests could insert the same night at the same moment, and rows that don't exist yet can't be locked. The window is kept up to date by a daily event (`ev_extend_availability`) and by `sp_add_room` for new rooms, and its size stays bounded (rooms × 365).
 
**3. Row locks instead of `SERIALIZABLE`.** `sp_create_booking` first locks the `room_types` row with `SELECT ... FOR UPDATE`, so bookings for the same room type run one at a time while other room types are not blocked. It then checks the rooms in `id` order, locking each room's nights in `room_availability` until it finds one that is open for the whole stay. This fixed lock order lowers the risk of deadlocks. Finally it runs `UPDATE ... WHERE status = 'OPEN'` and checks how many rows changed, as a second safeguard. A second guest racing for the last room waits at the `room_types` lock, then finds no open room and gets `ROOM_UNAVAILABLE`. `SERIALIZABLE` would lock far more than needed and cause more deadlocks.
 
**4. Transactional outbox.** A trigger writes the booking's event to `outbox_events` in the same transaction as the booking change, so both commit or both roll back. If the app saved to MySQL and then sent to Kafka separately, a crash in between could lose the event or announce a booking that never happened.
 
#### Other decisions
 
| Decision | What it solves |
|---|---|
| 15-minute `HELD` state, released by `ev_expire_holds` | The room is reserved while the guest pays, but never blocked forever |
| `CHECK ((booking_id IS NULL) = (status IN ('OPEN','CLOSED')))` | A held or booked night always has a booking; a free night never does |
| Composite FK `rooms(room_type_id, property_id)` → `room_types(id, property_id)` | A room can't belong to another property's room type |
| `night_count` as a generated column | The night count can never disagree with the dates |
| Booking status rules enforced by a trigger (diagram below) | Illegal changes such as `CANCELLED → CONFIRMED` are rejected |
| Unique `(user_id, idempotency_key)` on `bookings`, checked while the guest's row is locked | Ten clicks create one booking, even for the last room |
| Redis lock per room type in front of `sp_create_booking` | A crowd waits outside MySQL; the row locks still decide, so losing Redis is harmless |
| `booking_nights` key is `(booking_id, stay_date)` | A booking uses exactly one room per night |
| Unique index `uq_payments_one_settled` on a `CASE` expression | A booking can fail payment many times but is paid only once |
| Price snapshot in `booking_nights` | A price change never rewrites what past guests paid (a historical fact, so it doesn't break 3NF) |
| `ON DELETE RESTRICT` on bookings and payments | Financial history can't be deleted by accident |
| `audit_logs` written by triggers | Every change of bookings, payments, room types and users is logged, even one made outside the web app |
| `daily_property_stats` refreshed every 5 minutes | Dashboards read a small pre-aggregated table instead of grouping all bookings |
| Only `audit_logs` is partitioned (by month, `RANGE COLUMNS (changed_at)`) | MySQL doesn't allow foreign keys on partitioned tables; `audit_logs` has none |
| App account can only call procedures, no direct `UPDATE` on bookings or inventory | Even a buggy web app can't bypass the booking rules |
| Phones encrypted with `AES_ENCRYPT`; passwords hashed with bcrypt | Leaked data doesn't expose phone numbers; password hashes are slow to crack |
| `consumer_inbox` keyed by `(consumer_name, event_id)` | An event delivered twice is processed once |
 
### Booking status
 
![Booking status: PENDING_PAYMENT becomes CONFIRMED, EXPIRED or CANCELLED; CONFIRMED becomes COMPLETED or CANCELLED; the other three are final](docs/erd/png/06-booking-state.png)
 
### Two guests, one last room
 
Room type with one room left, stay from December 20 to 22 (two nights). Both guests run `sp_create_booking` at the same moment.

![Two guests, one last room: guest A locks the room type, holds both nights and commits; guest B waits, then finds no open night and gets ROOM_UNAVAILABLE](docs/diagrams/png/last-room-sequence.png)

The lock on the `room_types` row makes B wait. When B continues, it reads the nights as A left them, so it finds none open.
 
### MySQL objects
 
| Type | Objects |
|---|---|
| Stored procedures | 21 for booking, payment, inventory, catalog and reports; 5 for accounts |
| Triggers | Audit, booking status check, review eligibility, outbox |
| Views | `v_property_catalog`, `v_booking_detail`, revenue, occupancy and cancellation reports |
| Events | `ev_expire_holds`, `ev_extend_availability`, `ev_complete_stays`, `ev_refresh_daily_stats` |
| Functions | `fn_occupancy_rate`, `fn_is_stay_available` |
| Tuning | Composite indexes; `audit_logs` partitioned by month |
 
### Security
 
| MySQL account | Privileges |
|---|---|
| `vinbnb_admin` | Full privileges on the `vinbnb` schema |
| `vinbnb_app` | `EXECUTE` on 22 procedures; `SELECT` on catalog tables, views and reports, and on `users` without password or phone; `INSERT` only into `consumer_inbox`; no direct change of bookings, payments or inventory |
| `vinbnb_analyst` | `SELECT` on reporting views only |
| `vinbnb_staff` | Column-level `SELECT` on users (no password or phone); own catalog through procedures |
| `vinbnb_cdc` | Debezium only: `REPLICATION SLAVE`, `REPLICATION CLIENT`, `RELOAD`, `SHOW DATABASES`, `SELECT` on `outbox_events` |
 
---
 
## Tech stack
 
| Layer | Technology |
|---|---|
| Database | MySQL 8.4 (InnoDB), MySQL Workbench, MySQL CLI |
| Backend | Node.js 22, Express, `mysql2` prepared statements |
| Cache, queue, rate limit | Redis 7.4 (optional at run time) |
| Frontend | HTML, CSS, JavaScript, EJS, Chart.js |
| Authentication | bcrypt, JWT in an HttpOnly cookie, role-based access |
| Event pipeline | Debezium (MySQL connector), Apache Kafka |
| Testing | SQL test scripts, Vitest, browser tests with Playwright, concurrency test |
| Performance | `EXPLAIN ANALYZE`, seed-data generator, before/after SQL script |
| DevOps | Docker Compose, GitHub |
 
**Scope:** the MySQL database, Node.js backend, web UI, Redis and CDC pipeline are all part of the core system.
 
---
 
## Team members and roles
 
| Member | Student ID | Main responsibility |
|---|---|---|
| Vu Hoang Tue Anh | V202401619 | Backend core; requirements, ERD, 3NF, data dictionary; Redis; Debezium and Kafka pipeline |
| Nguyen Tan Phuc | V202502033 | DDL; stored procedures, triggers, views, events, functions; reporting queries |
| Tran Cao Bao Thy | V202502523 | Security (accounts, grants, encryption, RBAC, injection tests); performance (seed data, indexing, partitioning, `EXPLAIN`) |
| Nguyen Thi Quynh Trang | V202502665 | Web UI, dashboard, end-to-end testing |
 
Everyone contributes to the report, slides and demo, and presents their own part in Q&A.
 
---
 
## Project timeline
 
| Date | Milestone | Activities |
|---|---|---|
| **Sun, Dec 13** | Topic registration | Finalize topic, requirements and README |
| Dec 14–18 | Design | ERD draft, normalization, first DDL, repository and Docker setup |
| Dec 19–24 | Implementation | Schema, seed data, MySQL objects, security, outbox, Debezium, Kafka, web UI |
| **Mon, Dec 28** | Design document | Final ERD, DDL scripts and task division |
| Dec 29–31 | Testing and tuning | Constraint, grant, concurrency and replay tests; `EXPLAIN` before/after |
| **Fri, Jan 1, 2027** | Final submission | Report, slides and code |
| **Mon, Jan 4 and Fri, Jan 8, 2027** | Presentation and Q&A | Demo: CRUD, concurrent booking, Kafka event, reports, permissions, performance |
 
---
 
## Guides for the team

| Guide | For | Content |
|---|---|---|
| [`docs/PERFORMANCE_SECURITY.md`](docs/PERFORMANCE_SECURITY.md) | Bao Thy | Results before and after tuning, how to measure again, privilege matrix, known risks |
| [`docs/TESTING.md`](docs/TESTING.md) | everyone | How to run all tests and what each of them checks |
| [`web/README.md`](web/README.md) | everyone | API reference |

## Repository structure
 
```text
.
├── sql/
│   ├── 01_schema.sql      # tables, keys, constraints
│   ├── 02_seed.sql        # sample data
│   ├── 03_objects.sql     # procedures, triggers, views, events, functions
│   ├── 03_reporting_queries.sql # revenue, occupancy and other report queries
│   ├── 04_security.sql    # accounts, grants, encryption
│   ├── 05_perf_seed.sql   # about 700,000 inventory rows, for measuring only
│   ├── 05_perf.sql        # before/after measurements
│   ├── 06_tests_part2.sql # procedure, trigger and view tests
│   ├── 06_tests_schema.sql # constraint and foreign key tests
│   ├── 06_tests_security.sh # grants, roles, encryption and injection tests
│   └── 07_demo_injection.sql # unsafe and safe query side by side
├── web/                   # Node.js + Express: API, event worker, tests (UI in views/, public/)
├── docker/                # Debezium connector, Kafka topics
├── docs/erd/              # design document, ERD (HTML + PNG), build scripts
├── docs/diagrams/         # README diagrams (HTML source + PNG)
├── docs/screenshots/      # pictures of the website
├── docs/                  # guides listed above
└── docker-compose.yml
```
 
