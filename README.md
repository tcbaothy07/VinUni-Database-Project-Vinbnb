📌 Vinbnb: Hotel Booking & Property Management System

COMP3030 – Databases and Database Systems · Final Group Project · Fall 2026

📄 Brief Description

Vinbnb is a MySQL-based information system that small hotel and homestay operators use to manage their properties, rooms, nightly prices and bookings. Guests use it to search for rooms and reserve them online.

The problem. Many small lodging businesses still track rooms in spreadsheets or chat messages. That leads to three recurring problems:

Double booking: two guests reserve the same room for the same night, especially when they book at the same moment.
No reliable pricing history: a price change silently rewrites what past guests paid.
No business insight: owners can't easily see revenue, occupancy or cancellation trends.

Our approach. The database is the core of the system:

Inventory is stored as one row per physical room per night (room_availability). A stay is bookable only when the same room is free on every night, and a booking locks exactly those rows (SELECT ... FOR UPDATE), so double booking is impossible even under concurrent requests.
Business rules (booking, cancellation, payment confirmation, hold expiry) are implemented as stored procedures, triggers and scheduled events in MySQL. The web app only calls them.
Reporting views with GROUP BY and window functions give daily, monthly and annual revenue, occupancy rate, average daily rate (ADR) and cancellation rate.
Change data capture: triggers write booking and payment events to a transactional outbox, Debezium reads them from the MySQL binary log and publishes them to Kafka, so data and events never get out of step.
Security is enforced in MySQL through separate least-privilege accounts per role, encrypted personal data and prepared statements.

Vinbnb System Architecture

🎯 Functional & Non-functional Requirements
Actors
Actor	Description
Guest	Searches rooms, books, pays (simulated), cancels, reviews completed stays
Host / Staff	Manages their own properties, room types, rooms, prices and closed dates
Admin	Manages users and roles, views the audit log and system-wide reports
Analyst	Read-only access to reporting views
Functional requirements

FR1 – Authentication & roles

Register, log in and log out; each user has one role (GUEST, HOST, ADMIN).
The UI and API show and allow only what the user's role permits; hosts can manage only their own properties.

FR2 – Entities management (CRUD)

Add, edit, delete and search properties, room types, rooms and amenities.
Filter (city, price range, capacity, status), sort (price, rating, name) and paginate lists.
All operations use parameterized SQL / stored procedures.

FR3 – Inventory & pricing

Automatically generate 365 days of nightly availability when a room is created.
Set nightly prices for a date range (e.g. weekends, holidays).
Close a room for chosen dates (maintenance).

FR4 – Booking

Search available stays by city, check-in/check-out dates and number of guests.
Book a stay: the rooms are held for 15 minutes while payment is pending.
Confirm payment (simulated payment, no real gateway) → booking becomes CONFIRMED.
Expired holds are released automatically.
Cancel a booking (not allowed on or after the check-in day).

FR5 – Reviews

A guest can review a property only after their own completed stay.

FR6 – Analytics & reporting

Daily, monthly and annual revenue; occupancy rate; ADR; cancellation rate; top properties.
Month-over-month growth (LAG), property ranking (RANK), running totals (SUM() OVER), 7-day moving averages.
Dashboard with charts and CSV export.

FR7 – Audit

Every change to bookings, payments, prices and user roles is logged automatically (who, when, old value, new value).

FR8 – Event pipeline (CDC)

Booking and payment changes write an event to outbox_events in the same transaction.
Debezium captures committed events from the binary log and publishes them to Kafka.
A consumer handles each event exactly once in effect (log-only notification), using consumer_inbox to skip duplicates.
Non-functional requirements
ID	Requirement	How we measure it
NFR1	Consistency: no room-night is ever sold twice	Concurrency test: 50 parallel requests for the last room → exactly 1 succeeds
NFR2	Security: least privilege, encrypted personal data, no SQL injection	Per-account allow/deny test matrix; injection test payloads
NFR3	Performance: key queries stay fast on realistic data volume	EXPLAIN ANALYZE and timings before/after tuning on about 700k inventory rows
NFR4	Integrity: invalid data is rejected by the database itself	SQL test script for every constraint, FK and trigger
NFR5	Reproducibility: anyone can rebuild the system and get the same results	Fresh clone → docker compose up + numbered SQL scripts
NFR6	Usability: the main flows work in a web browser without training	Demo of guest, host and admin flows
NFR7	Event reliability: no committed change loses its event, and redelivery has no duplicate effect	Rollback test (no event); replay test (processed once)
🧱 Planned Core Entities
#	Entity	Purpose	Key attributes
1	users	Accounts for all roles	id, full_name, email (unique), password_hash, phone_encrypted, role, status
2	properties	A hotel / homestay	id, host_id → users, name, city, address, status
3	amenities	Wi-Fi, pool, parking…	id, name
4	property_amenities	Property ↔ amenity (M:N)	property_id, amenity_id
5	room_types	Room category inside a property	id, property_id, name, capacity, base_price
6	rooms	A physical room	id, room_type_id, property_id, room_number
7	room_availability	One room on one night	PK (room_id, stay_date), price, status (OPEN / HELD / BOOKED / CLOSED), booking_id
8	bookings	A reservation	id, user_id, room_type_id, check_in, check_out, night_count (generated), status, total_amount, hold_expires_at
9	booking_nights	Booked room-nights with the price snapshot	booking_id, room_id, stay_date, price
10	payments	Payment attempts	id, booking_id, amount, status, paid_at
11	reviews	Guest reviews	id, booking_id (unique), rating 1–5, comment
12	audit_logs	Change history (written by triggers)	id, table_name, record_id, action, old_data, new_data, changed_by, changed_at
13	daily_property_stats	Pre-aggregated reporting table (refreshed by an event)	property_id, stat_date, revenue, nights_sold, occupancy_rate

Vinbnb Planned Core Entities

Event tables (CDC pipeline)

Table	Purpose	Key attributes
outbox_events	Events written by triggers, captured by Debezium	event_id, aggregate_type, aggregate_id, aggregate_version (unique together), payload, created_at
consumer_inbox	Deduplication of processed events	PK (consumer_name, event_id), processed_at

Key integrity rules

Composite FK rooms(room_type_id, property_id) → room_types(id, property_id): a room can't belong to another property's room type.
CHECK (check_out > check_in), non-negative amounts, ENUM statuses.
CHECK: a HELD/BOOKED night must have a booking; an OPEN/CLOSED night must not.
Bookings and payments use ON DELETE RESTRICT to keep financial history.

Planned MySQL objects (preliminary)

Stored procedures: sp_create_booking, sp_confirm_payment, sp_cancel_booking, sp_expire_holds, sp_add_room, sp_set_nightly_price, sp_refresh_daily_stats, plus CRUD procedures
Triggers: audit triggers on bookings / payments / room_types / users; a booking status-transition check; a review eligibility check; outbox triggers on bookings / payments
Views: v_property_catalog, v_booking_detail, revenue / occupancy / cancellation report views
Events: ev_expire_holds (every minute), ev_extend_availability (daily), ev_refresh_daily_stats (nightly)
Functions: fn_occupancy_rate, fn_is_stay_available
Indexing & partitioning: composite indexes for search and reports; audit_logs partitioned by month

The full ERD and DDL will be submitted with the design document (Dec 25).

🔧 Tech Stack
Layer	Technology
Database	MySQL 8.4 (InnoDB, stored procedures, triggers, events, partitioning, AES_ENCRYPT)
DB tools	MySQL Workbench, MySQL CLI
Backend	Node.js 22 + Express, mysql2 (prepared statements)
Frontend	HTML/CSS/JavaScript (EJS templates) + Chart.js for dashboards
Auth	bcrypt (password hashing) + JWT/session with role-based access
Testing	SQL test scripts, Vitest (API), concurrency test script
Event pipeline	Debezium (MySQL connector) + Apache Kafka
Performance	EXPLAIN ANALYZE, a large seed-data generator, k6 or a Node load script (optional OLTP simulation)
DevOps	Docker Compose, GitHub

Scope

Core (graded): MySQL 8.4 + Node.js backend + web UI + transactional outbox with Debezium CDC and Kafka, as described above.
Out of scope: Redis and Elasticsearch. Locking and search are done in MySQL.

MySQL security plan

MySQL account	Privileges
vinbnb_admin	Full privileges on the vinbnb schema
vinbnb_app	EXECUTE on procedures + SELECT on catalog views; no direct UPDATE on bookings / inventory
vinbnb_analyst	SELECT on reporting views only
vinbnb_staff	Column-level SELECT on users (no password / phone), CRUD on own catalog via procedures
vinbnb_cdc	Debezium only: REPLICATION SLAVE, REPLICATION CLIENT, RELOAD, SHOW DATABASES, and SELECT on outbox_events
👥 Team Members and Roles
Member	Student ID	Main responsibility
Vu Tue Anh		Backend core (booking, payment, catalog APIs); requirements, ERD, normalization (3NF), DDL, data dictionary; Debezium + Kafka pipeline
Nguyen Tan Phuc		Stored procedures, triggers, views, events, functions; reporting queries
Tran Cao Bao Thy		Security (MySQL accounts and grants, encryption, RBAC, injection tests) and performance (seed data, indexing, partitioning, EXPLAIN before/after)
Nguyen Thi Quynh Trang		Web UI (guest / host / admin), dashboard, end-to-end testing

Everyone contributes to the report, slides and the final demo, and each member presents their own part in Q&A.

📅 Project Timeline
Date	Milestone	Planned activities
Sun, Dec 13	Team registration & topic selection	Finalize topic, requirements and this README
Dec 14–17	Design	ERD draft, normalization, first DDL; set up the repo and Docker
Fri, Dec 18	Peer review	Review other teams' proposals; collect feedback on ours
Dec 19–24	Physical implementation	Deploy schema, seed data, procedures / triggers / views / events, security script, outbox triggers, Debezium + Kafka setup, start the web UI
Fri, Dec 25	Design document	Submit the final ERD, DDL scripts and task division
Dec 25–26	Testing & tuning	Constraint / trigger / grant tests, concurrency test, event replay test, EXPLAIN before/after, dashboard
Sun, Dec 27	Final submission	Report (PDF), slides (PDF), code on GitHub
Mon, Dec 28	Final presentation	10–15 min demo: CRUD → concurrent booking → outbox event in Kafka → reports → admin and permission checks → performance evidence
Planned repository structure
sql/
  01_schema.sql      -- tables, keys, constraints
  02_seed.sql        -- sample data
  03_objects.sql     -- procedures, triggers, views, events, functions
  04_security.sql    -- accounts, roles, grants, encryption
  05_perf.sql        -- indexes, partitioning, benchmark queries
  06_tests.sql       -- constraint, trigger, procedure and grant tests
web/                 -- Node.js + Express web application
docker/debezium/     -- Debezium connector config
docs/                -- ERD, report, slides
docker-compose.yml
