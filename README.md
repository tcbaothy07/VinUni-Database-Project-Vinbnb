# Anhbnb: Hotel Booking & Property Management System on MySQL

Final project for **COMP3030** (the "You name it" option). Anhbnb is a reservation and inventory OLTP system in which one unit of "stock" is **one room for one night**.

## Starting point

The project builds on **Anhbnb**, our existing backend from COMP3080 (Node.js 22, Express 5, Knex, PostgreSQL, Redis, Kafka with Debezium CDC, Elasticsearch). COMP3030 requires MySQL only, so we will:

1. Port the schema and data layer from PostgreSQL to **MySQL 8.4**.
2. Move the core business rules into the database: stored procedures, triggers, views, events and functions.
3. Add what Anhbnb never had: role-based access control (RBAC), a web UI with admin CRUD, analytics and reporting, database security configuration, and measured performance tuning.

## Key requirements

**Functional**
- **Guests:** register and log in; search properties by city, dates, number of guests and price; view the availability calendar; add stays to a cart; book with a 15-minute hold; pay through the ZaloPay sandbox; cancel; review a stay; open a support ticket.
- **Hosts/Staff:** CRUD for properties, room types, rooms and amenities; close dates for maintenance; set nightly prices; handle tickets.
- **Admin:** manage users and roles, view the audit log, see dashboards (revenue, occupancy, ADR, cancellation rate, top properties), export reports.

**Non-functional:** no double booking under concurrent load; idempotent booking and payment APIs; least-privilege database accounts; encrypted PII; p95 latency measured before and after tuning; reproducible with `docker compose up` and numbered SQL scripts.

## Data design

- **23 tables**: 14 core tables (users, properties, room_types, rooms, room_availability, bookings, booking_nights, payments, …) and 9 event/reliability tables (outbox, inbox, notification jobs, consumer failures, catalog/search versions).
- **`room_availability`** has the primary key `(room_id, stay_date)`: each row is one physical room on one night, with its own price and a status of `OPEN / HELD / BOOKED / CLOSED`. Rows are pre-generated for a rolling 365-day window, so a booking locks exactly the rows it needs with `SELECT ... FOR UPDATE` and never hits phantom rows.
- Integrity constraints: composite FK `rooms(room_type_id, property_id)`; a `CHECK` on room-night ownership; `CHECK (total = subtotal - discount)`; `UNIQUE(user_id, idempotency_key)`; nightly prices snapshotted in `booking_nights`.
- **Add-ons:** `users.role`, `properties.host_id`, `audit_logs`, `booking_status_history`, `reviews`, `support_tickets`/`ticket_messages`, `refunds`, `daily_property_stats`.

## Plan by rubric category

| Category (pts) | Work |
|---|---|
| Conceptual & Physical Design (4) | Port to MySQL, requirements document, 3NF/BCNF normalization proof, data dictionary, `night_count` as a generated column |
| Implementation of DB Entities (4) | Procedures `sp_create_booking`, `sp_confirm_payment`, `sp_cancel_booking`, `sp_refund_booking`, …; triggers for auditing, the booking state machine and the outbox; reporting views with window functions; events `ev_expire_holds`, `ev_extend_availability`, `ev_refresh_daily_stats` |
| Performance Tuning (3) | Large seed (~2,000 rooms, ~50k bookings); `EXPLAIN ANALYZE` before and after; invisible indexes; UUID `CHAR(36)` vs `BINARY(16)`; partitioning `audit_logs`; keyset vs OFFSET pagination; concurrent booking load test |
| Security Configuration (3) | MySQL roles (`admin`, `app`, `analyst`, `support`, `migrator`, `cdc`) with allow/deny tests; `AES_ENCRYPT` for phone numbers with a SHA2 blind index; account hardening; app RBAC; SQL injection tests |
| E2E Testing & Web Integration (4) | Web UI for guests, hosts and admins; SQL test scripts; 50 parallel requests racing for the last room; Newman suite; Playwright E2E tests |
| Presentation & Documentation (2) | Report PDF, slides, 10–15 minute demo script, scripts `01_schema` … `06_tests.sql` |

Kafka, Debezium and Elasticsearch move to an optional Compose profile. The database side of the event pipeline (transactional outbox, binlog-based CDC, inbox table for exactly-once effects) is presented as a database topic.

## Measurable targets

- 0 oversold room-nights across 1,000 concurrent booking attempts.
- Availability query p95 < 20 ms on 730k inventory rows.
- Monthly revenue report at least 10× faster from `daily_property_stats` than the live aggregate.
- Every role passes its allow/deny test matrix.
- A fresh clone runs the demo with `docker compose up` and the scripts.

## Timeline

| Date | Deliverable |
|---|---|
| Sun Dec 13 | Team registration and proposal |
| Fri Dec 18 | Peer review; MySQL schema port done |
| Fri Dec 25 | Design document (ERD, DDL, task division) |
| Sun Dec 27 | Final submission and slides |
| Mon Dec 28 | Presentation and live demo |

## Planned SQL scripts

| Script | Content |
|---|---|
| `01_schema.sql` | Tables, keys, constraints |
| `02_seed.sql` | Sample data |
| `03_objects.sql` | Procedures, triggers, views, events, functions |
| `04_security.sql` | Roles, accounts, grants, encryption |
| `05_perf.sql` | Benchmark queries, indexes, partitioning |
| `06_tests.sql` | Constraint, trigger, procedure and grant tests |
