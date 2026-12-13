# 📌 Vinbnb — Hotel Booking & Property Management System on MySQL 8.4

![MySQL 8.4](https://img.shields.io/badge/MySQL-8.4%20InnoDB-4479A1?logo=mysql&logoColor=white)
![Node.js 22](https://img.shields.io/badge/Node.js-22-339933?logo=nodedotjs&logoColor=white)
![Express 5](https://img.shields.io/badge/Express-5-000000?logo=express&logoColor=white)
![React + Vite](https://img.shields.io/badge/React-Vite-61DAFB?logo=react&logoColor=black)
![Docker Compose](https://img.shields.io/badge/Docker-Compose-2496ED?logo=docker&logoColor=white)
![Course](https://img.shields.io/badge/VinUni-COMP3030-B91C1C)

> **COMP3030 Database Systems Final Project — VinUniversity**
> A high-concurrency hotel reservation, nightly inventory, and property management OLTP system engineered natively on **MySQL 8.4 (InnoDB)**.

---

## Table of Contents

- [📄 Brief Description](#-brief-description)
- [🎯 Functional & Non-Functional Requirements](#-functional--non-functional-requirements)
- [🧱 Planned Core Entities & Database Architecture](#-planned-core-entities--database-architecture)
- [🔧 Tech Stack & Reproducible Setup](#-tech-stack--reproducible-setup)
- [👥 Team Members and Roles](#-team-members-and-roles)
- [📅 Project Timeline](#-project-timeline)

---

## 📄 Brief Description

### Overview
**Vinbnb** is a full-stack **Hotel Booking & Property Management System** designed around a relational **MySQL 8.4 (InnoDB)** database. In Vinbnb, one unit of sellable inventory is **one physical room for one night**, enabling exact room-level availability tracking, per-night dynamic pricing, and strict transactional integrity across the entire booking lifecycle—from property discovery and shopping cart holds to ZaloPay sandbox payments, refunds, guest reviews, support tickets, and executive analytics.

### The Problem It Solves
Online hospitality and room reservation platforms face several classic database engineering challenges that naive CRUD applications fail to handle safely:
1. **Double-Booking Under Concurrent Load:** When multiple guests attempt to reserve the last available room on overlapping dates simultaneously, range-overlap checks suffer from race conditions and phantom-row anomalies.
2. **Whole-Stay Fragmentation:** Counting total free rooms per date is insufficient—two different rooms each free for half of a stay do not constitute one bookable continuous stay.
3. **Price & Financial Drift:** Updating seasonal or weekend room prices must never mutate historical booking totals, and deleted users or properties must never orphan financial records.
4. **Application-Only Business Rules & Security Gaps:** Relying solely on application code leaves inventory, audit trails, state transitions, and sensitive guest PII vulnerable to bypass, drift, or privilege escalation.

**Vinbnb** solves these problems directly at the **database layer** using a pre-generated rolling 365-day nightly inventory model (`room_availability`), deterministic `SELECT ... FOR UPDATE` row locking, `SQL SECURITY DEFINER` stored procedures, state-machine and audit triggers, least-privilege MySQL accounts, native `AES-256-CBC` PII encryption, and measured `EXPLAIN ANALYZE` query and index optimization.

![Vinbnb System Architecture](docs/images/architecture.png)

---

## 🎯 Functional & Non-Functional Requirements

### Functional Requirements

| Actor | Capabilities |
|---|---|
| **Guests (`GUEST`)** | • Register, log in, and manage profile details (with encrypted phone storage)<br>• Browse and search properties by city, check-in/check-out dates, guest count, amenities, and price range<br>• View a live nightly availability and pricing calendar per room type<br>• Add stays to a persistent shopping cart and convert cart items atomically into bookings<br>• Reserve rooms with an automatic **15-minute inventory hold** and pay via the **ZaloPay sandbox** (with retry & webhook reconciliation)<br>• Cancel eligible bookings (before check-in date) and process transactional refunds<br>• Submit verified post-stay reviews (restricted to the guest's own `COMPLETED` booking) and open guest support tickets |
| **Hosts & Staff (`HOST`, `STAFF`)** | • Full CRUD with search, filtering, sorting, and pagination for properties (ownership-scoped for hosts), room types, physical rooms, and amenities<br>• Block specific dates for maintenance (`CLOSED`) without affecting active reservations<br>• Set per-night dynamic pricing (weekends, holidays, seasonal rates) across future `OPEN` nights<br>• Triage and respond to guest support tickets in a dedicated ticket inbox |
| **Administrators (`ADMIN`)** | • Manage user accounts, statuses, and RBAC roles (`GUEST`, `HOST`, `STAFF`, `ADMIN`)<br>• Inspect partitioned database-level `audit_logs` (before/after JSON snapshots and executing DB user)<br>• View analytics dashboards: daily/monthly/annual revenue, occupancy heatmaps, Average Daily Rate (ADR), cancellation rate, month-over-month growth, and top properties<br>• Export operational and financial reports to **CSV** and **PDF** |

### Non-Functional Requirements & Measurable Targets

| Requirement | Implementation Approach | Target Acceptance Metric |
|---|---|---|
| **Zero Double Booking** | Pre-generated room-night rows + `SELECT ... FOR UPDATE ORDER BY room_id, stay_date` + conditional update row-count guard | **0 oversold room-nights** across 1,000 concurrent booking attempts (and 50-thread last-room race test) |
| **API & Payment Idempotency** | `UNIQUE(user_id, idempotency_key)` + SHA-256 `request_fingerprint`; unique payment attempt & callback keys (`app_trans_id`, `provider_trans_id`) | Safe client & webhook retries with **0 duplicate bookings or charges** |
| **Query & Reporting Performance** | Composite/covering indexes, time-ordered `BINARY(16)` UUIDs, HMAC keyset pagination, monthly/yearly partitioning, materialized `daily_property_stats` | Availability query **p95 < 20 ms** on 730k rows; monthly revenue report **≥ 10× faster** than live aggregate |
| **Least-Privilege Security & PII Privacy** | 6 scoped MySQL accounts (`vinbnb_*`), `SQL SECURITY DEFINER` procedures, `AES-256-CBC` + `SHA2` blind index, bcrypt (cost 10), `validate_password`, `REQUIRE SSL`, prepared statements | **100% pass rate** across allow/deny role matrix and automated SQL injection tests |
| **Reproducibility** | Containerized stack + numbered SQL bootstrap scripts (`01_schema.sql` … `06_tests.sql`) | Fresh clone → running demo via `docker compose up` + scripts |

---

## 🧱 Planned Core Entities & Database Architecture

Vinbnb's relational schema consists of **30 MySQL 8.4 tables** normalized to **3NF/BCNF** and organized into five cohesive domains.

### 1. Conceptual Overview

![Conceptual ERD Overview](docs/images/erd_01_conceptual_overview.png)

*Figure 1 — Conceptual ERD grouping the 14 core reservation and catalog tables around the `RoomAvailability` inventory core.*

### 2. Outline of Planned Database Entities

#### A. Core Catalog & Property Management (6 Tables)
| Entity / Table | Primary Key | Role & Key Relationships |
|---|---|---|
| `properties` | `id` (`BINARY(16)`) | Property listings owned by a host (`host_id → users`), indexed on `(status, city)` with geo-coordinates (`latitude`, `longitude`) and unique `slug` |
| `property_images` | `id` (`BINARY(16)`) | Ordered gallery media (`sort_order`) cascading on property delete |
| `amenities` | `id` (`BINARY(16)`) | Master catalog of searchable amenities (`code` unique, `name`, `icon`) |
| `property_amenities` | `(property_id, amenity_id)` | Many-to-many join between properties and amenities (`RESTRICT` on amenity delete) |
| `room_types` | `id` (`BINARY(16)`) | Room categories per property (`max_guests > 0`, `base_price >= 0`, `currency`); exposes `UNIQUE(id, property_id)` for composite room FK |
| `rooms` | `id` (`BINARY(16)`) | Physical room units (`UNIQUE(property_id, room_code)`); composite FK `(room_type_id, property_id) → room_types(id, property_id)` prevents cross-property mismatches |

#### B. Inventory, Users, Cart, Bookings & Payments (8 Tables)
| Entity / Table | Primary Key | Role & Key Relationships |
|---|---|---|
| `users` | `id` (`BINARY(16)`) | Accounts with case-insensitive `email` (`utf8mb4_0900_ai_ci`), RBAC `role` (`ENUM(4)`), bcrypt `password_hash`, `AES-256-CBC` encrypted `phone_enc`, and `SHA2` blind index `phone_hash` |
| `carts` & `cart_items` | `id` (`BINARY(16)`) | One shopping cart per user (`CASCADE` on user delete) holding prospective stay selections; atomically consumed on checkout |
| `room_availability` | `(room_id, stay_date)` | **Inventory core:** one row per physical room per night across a rolling 365-day window (~730k rows for 2,000 rooms) with per-night `price`, `status` (`OPEN`/`HELD`/`BOOKED`/`CLOSED`), and `CHECK ((booking_id IS NULL) = (status IN ('OPEN','CLOSED')))` |
| `bookings` | `id` (`BINARY(16)`) | Reservations with `booking_code`, 15-minute `hold_expires_at`, stored generated column `night_count AS (DATEDIFF(check_out, check_in)) STORED`, `CHECK (total_amount = subtotal - discount)`, and `UNIQUE(user_id, idempotency_key)` |
| `booking_rooms` | `(booking_id, room_id)` | Assigned physical rooms per booking (`RESTRICT` on room delete) |
| `booking_nights` | `(booking_id, room_id, stay_date)` | Immutable per-night `price` snapshot captured at booking time so later rate edits never rewrite financial history |
| `payments` | `id` (`BINARY(16)`) | Payment attempts (`UNIQUE(booking_id, provider, attempt_number)`, `UNIQUE(app_trans_id)`) linked to ZaloPay sandbox callbacks (`RESTRICT` on booking delete) |

#### C. Guest Relations & Refunds Module (4 Tables)
| Entity / Table | Primary Key | Role & Key Relationships |
|---|---|---|
| `refunds` | `id` (`BINARY(16)`) | Transactional refund ledger linked to `booking_id` and `payment_id`, populated atomically via `sp_refund_booking` |
| `reviews` | `id` (`BINARY(16)`) | Post-stay guest ratings (`CHECK (rating BETWEEN 1 AND 5)`, `UNIQUE(booking_id)`); `BEFORE INSERT` trigger restricts reviews to the guest's own `COMPLETED` booking |
| `support_tickets` | `id` (`BINARY(16)`) | Guest service tickets (`user_id`, optional `booking_id`, `assignee_id`, `category`, `priority`, `status`) |
| `ticket_messages` | `id` (`BIGINT`) | Threaded conversation history between guests and staff/hosts |

#### D. Audit Trail & Materialized Analytics (3 Tables)
| Entity / Table | Primary Key | Role & Key Relationships |
|---|---|---|
| `audit_logs` | `(id, changed_at)` | Trigger-populated change log (`old_data`, `new_data` JSON, `CURRENT_USER()`); FK-free and **partitioned by month** (`RANGE COLUMNS(changed_at)`) |
| `booking_status_history` | `id` (`BIGINT`) | Immutable state-machine transition log populated by `BEFORE UPDATE` trigger on `bookings` |
| `daily_property_stats` | `(stat_date, property_id)` | Materialized daily occupancy rate, revenue, ADR, and cancellations refreshed nightly by MySQL Event; FK-free and **partitioned by year** |

#### E. Event Reliability & Search Projection (9 FK-Free Durable Tables)
| Table | Primary Key | Purpose |
|---|---|---|
| `outbox_events` | `event_id` | Domain events written atomically in the same transaction via triggers (`UNIQUE(aggregate_type, aggregate_id, aggregate_version)`) |
| `consumer_inbox` | `(consumer_name, event_id)` | Consumer deduplication enforcing exactly-once effects over at-least-once delivery |
| `notification_jobs` | `id` | Transactional email queue with `FOR UPDATE SKIP LOCKED` leases (`locked_until`, `lock_token`) and duplicate-send protection |
| `consumer_failures` | `failure_id` | Dead-letter ledger recording topic, partition, and offset for safe replay |
| `catalog_versions` | `property_id` | Monotonic property catalog version and delete tombstone |
| `catalog_reference_versions` | `(reference_kind, reference_id)` | Version tracking for amenities and shared reference data |
| `search_projection_state` | `singleton (CHECK = 1)` | Active search index generation and maintenance flag |
| `search_projection_progress` | `(handler, topic, partition)` | Last applied binlog/Kafka offset per partition (evaluated by 60 s MySQL fallback gate) |
| `search_rebuild_runs` | `id` | Tracks zero-downtime reindex runs and cut-over status |

### 3. Physical Schema Diagrams (MySQL 8.4)

<details open>
<summary><strong>Inventory & Booking Physical Schema</strong> — exact row-lock targets, composite FK, and ownership CHECK</summary>

![Physical Schema — Inventory and Booking](docs/images/erd_02_inventory_booking.png)

</details>

<details>
<summary><strong>Property Catalog Physical Schema</strong> — properties, room types, images, and amenities</summary>

![Physical Schema — Property Catalog](docs/images/erd_03_catalog.png)

</details>

<details>
<summary><strong>Users, Cart & Payments Physical Schema</strong> — CASCADE carts vs. RESTRICT financial history</summary>

![Physical Schema — Users, Cart and Payments](docs/images/erd_04_users_cart_payments.png)

</details>

<details>
<summary><strong>Guest Relations & Refunds Module</strong> — verified reviews, support tickets, and refunds</summary>

![Guest Relations and Refunds Module](docs/images/erd_05_guest_relations_refunds.png)

</details>

<details>
<summary><strong>Audit Trail & Materialized Reporting</strong> — monthly/yearly partitioning & trigger logs</summary>

![Audit Trail and Materialized Reporting](docs/images/erd_06_audit_reporting.png)

</details>

### 4. Database-Enforced Logic, Security & Performance Highlights

- **Availability-First Rolling 365-Day Window:** `sp_add_room` automatically seeds 365 nightly rows when a room is created, and the daily MySQL event `ev_extend_availability` calls `sp_extend_availability_window(365)` using a **recursive CTE** to self-heal any missing dates up to `today + 364`.
- **Stored Procedures, Triggers, Views & Events (`03_objects.sql`):**
  - Procedures (`SQL SECURITY DEFINER`): `sp_create_booking`, `sp_confirm_payment`, `sp_cancel_booking`, `sp_refund_booking`, `sp_expire_holds`, `sp_add_room`, `sp_extend_availability_window`, `sp_set_nightly_price`, `sp_refresh_daily_stats`, and validated Admin CRUD procedures.
  - Triggers: `AFTER INSERT/UPDATE/DELETE` audit triggers (`bookings`, `payments`, `room_types`, `users`), `BEFORE UPDATE` booking state-machine guard + history writer, `BEFORE INSERT` verified-review guard, and `AFTER INSERT/UPDATE` transactional outbox triggers.
  - Views & Functions: `v_property_catalog`, `v_booking_detail`, `v_room_type_calendar`, integrity-check view `v_inventory_anomalies` (asserted empty in tests), analytical views using window functions (`SUM() OVER`, `LAG()`, `RANK()`, 7-day moving average occupancy), `fn_occupancy_rate`, and `fn_is_stay_available`.
  - Scheduled Events: `ev_expire_holds` (every minute), `ev_extend_availability` (daily), `ev_refresh_daily_stats` (nightly), plus archival/purge events.
- **Least-Privilege MySQL Roles (`04_security.sql`):** Six scoped accounts (`vinbnb_admin`, `vinbnb_app` with `EXECUTE` on `sp_*` and **no direct `UPDATE`** on `room_availability`/`bookings`/`payments`, `vinbnb_analyst` on reporting views only, `vinbnb_support` with column-level user grants + tickets, `vinbnb_migrator` DDL-only, and `vinbnb_cdc` replication + `outbox_events` only), hardened with `validate_password`, `FAILED_LOGIN_ATTEMPTS 5 PASSWORD_LOCK_TIME 1`, `REQUIRE SSL`, and `AES-256-CBC` phone encryption.
- **Evidence-Based Performance Tuning (`05_perf.sql`):** Benchmarked on ~50 properties, 2,000 rooms, ~730,000 availability rows, and ~50,000 seasonal bookings using `EXPLAIN ANALYZE` before/after, invisible indexes (`ALTER INDEX ... INVISIBLE`), `CHAR(36)` vs. time-ordered `BINARY(16)` UUID benchmarks, partition pruning on `audit_logs` and `daily_property_stats`, HMAC keyset vs. `LIMIT/OFFSET` pagination, and a 100-virtual-user OLTP concurrency test (`SHOW ENGINE INNODB STATUS`).

---

## 🔧 Tech Stack & Reproducible Setup

### Technology Stack

| Layer | Technologies | Purpose |
|---|---|---|
| **Database (Primary Core)** | **MySQL 8.4 (InnoDB)** | Relational schema, stored procedures, triggers, views, functions, Event Scheduler, partitioning, RBAC accounts, `AES-256-CBC` encryption, binary logging (`ROW` + GTID) |
| **Backend API & Workers** | **Node.js 22**, **Express 5**, **Knex**, **`mysql2`** | REST API, JWT HS256 + RBAC middleware, Joi validation, server-side prepared statements, ZaloPay sandbox integration, `SKIP LOCKED` notification & reconciliation workers |
| **Web Frontend** | **React**, **Vite** | Guest booking portal, Host/Staff inventory & ticket console, Admin user/audit/analytics dashboard with CSV/PDF export |
| **Caching & Rate Limiting** | **Redis** *(optional acceleration)* | Public catalog caching, per-IP/account rate limiting, optional per-room-type advisory lock with seamless MySQL fallback |
| **Event Streaming & Search** | **Debezium MySQL Connector**, **Kafka**, **Elasticsearch** *(optional `--profile cdc`)* | Binlog-based CDC from `outbox_events` for exactly-once consumers, cache invalidation, and geo-search with a 60-second MySQL fallback |
| **Testing & Infrastructure** | **Docker Compose**, **Vitest**, **Postman/Newman**, **Playwright**, **k6** | One-command setup, SQL verification suite (`06_tests.sql`), 50-thread booking race test, API/SQLi tests, E2E UI tests, and OLTP load benchmarks |

### Planned SQL Scripts & Repository Structure

```text
VinUni-Database-Project-BookingSystem/
├── docs/
│   ├── images/                     # System architecture & 6 ERD diagrams (2x PNG)
│   ├── report/                     # Final report PDF (requirements, 3NF/BCNF, data dictionary, benchmarks)
│   └── slides/                     # Presentation slides & timed live demo script
├── sql/
│   ├── 01_schema.sql               # 30 tables, composite FKs, CHECKs, generated columns, baseline indexes
│   ├── 02_seed.sql                 # Synthetic dataset (~50 properties, 2,000 rooms, 730k nights, 50k bookings)
│   ├── 03_objects.sql              # Stored procedures, triggers, views, window analytics, functions, events
│   ├── 04_security.sql             # 6 MySQL roles/accounts, grants, account hardening, AES-256-CBC helpers
│   ├── 05_perf.sql                 # Covering/invisible indexes, partitioning DDL, EXPLAIN ANALYZE suite
│   └── 06_tests.sql                # Automated SQL constraint, trigger, procedure, anomaly & grant tests
├── backend/                        # Node.js 22 + Express 5 + Knex (mysql2) REST API & workers
├── frontend/                       # React + Vite Web UI (Guest, Host/Staff, Admin)
├── tests/                          # Vitest, Newman collection, concurrency harness, Playwright E2E
├── docker-compose.yml              # Core stack (MySQL 8.4 + API + Web + Redis) + optional --profile cdc
└── README.md
```

### Quickstart (Target Reproducible Workflow)

```bash
# 1. Clone the repository
git clone https://github.com/tcbaothy07/VinUni-Database-Project-BookingSystem.git
cd VinUni-Database-Project-BookingSystem

# 2. Configure environment variables
cp .env.example .env

# 3. Launch the core stack (MySQL 8.4 + API + Web UI + Redis)
docker compose up -d --build

# (Optional) Launch with the Debezium MySQL CDC + Kafka + Elasticsearch extension profile
docker compose --profile cdc up -d --build
```

---

## 👥 Team Members and Roles

| Team Member | Primary Role | Key Responsibilities |
|---|---|---|
| **Vu Tue Anh** | **Database Architect & Core Backend Lead** | Conceptual & physical ERD design (30 tables), 3NF/BCNF normalization & data dictionary, `01_schema.sql`, concurrency-safe booking transaction, transactional outbox & Debezium MySQL binlog CDC pipeline |
| **Nguyen Tan Phuc** | **Database Logic & Performance Lead** | Stored procedures (`sp_*`), audit/state-machine/review/outbox triggers, analytical views with window functions, MySQL Events (`03_objects.sql`), synthetic large seed (`02_seed.sql`), `EXPLAIN ANALYZE` tuning, partitioning & OLTP load testing (`05_perf.sql`) |
| **Tran Cao Bao Thy** | **Database Security, RBAC & Integration Lead** | Least-privilege MySQL roles & grants (`04_security.sql`), `AES-256-CBC` PII encryption & `SHA2` blind indexing, MySQL account hardening, JWT/RBAC authorization & host ownership checks, ZaloPay webhook security, negative grant & SQL injection tests (`06_tests.sql`) |
| **Nguyen Thi Quynh Trang** | **Full-Stack Web UI, Analytics & QA Lead** | React + Vite Web UI (Guest booking flow, Host/Staff CRUD & pricing console, Admin dashboard with revenue/occupancy visualizations & CSV/PDF export), Newman API suite, concurrency race harness, Playwright E2E tests, final report & demo presentation |

*Note: All team members collaborate on peer reviews, schema & invariant verification, technical documentation, and live demo preparation.*

---

## 📅 Project Timeline

| Milestone Date | Deliverable | Planned Activities |
|---|---|---|
| **Sun, Dec 13** | **Team Registration & Proposal** | Finalize Vinbnb topic, requirements, conceptual & physical ERDs, team roles, and publish repository README |
| **Fri, Dec 18** | **Peer Review** | Review peer teams' proposals; finalize MySQL 8.4 `01_schema.sql` DDL and begin synthetic seed generator (`02_seed.sql`) |
| **Fri, Dec 25** | **Design Document** | Complete final ERD, 3NF/BCNF normalization proofs, data dictionary, `01_schema` + `03_objects` + `04_security` drafts, and MySQL data layer |
| **Sun, Dec 27** | **Final Submission & Slides** | Complete React Web UI, admin analytics dashboards, `EXPLAIN ANALYZE` & OLTP load-test evidence (`05_perf.sql`), SQL/concurrency/E2E tests (`06_tests.sql`), final report PDF, and slides |
| **Mon, Dec 28** | **Presentation & Live Demo** | Deliver 10–15 minute timed live demo (CRUD → concurrent booking race → analytics → role-denied queries → `EXPLAIN` before/after) and Q&A |
