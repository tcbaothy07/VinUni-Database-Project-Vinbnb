-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/01_schema.sql
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Description:
--   Creates the `vinbnb` schema with 13 core 3NF entities + 2 CDC event tables
--   (`outbox_events`, `consumer_inbox`), integrity constraints, composite FKs,
--   generated columns, and monthly range partitioning on `audit_logs`.
-- Design document: docs/erd/Vinbnb_Design_Document.pdf (rationale per table).
-- ON UPDATE is left at the InnoDB default (NO ACTION = RESTRICT) on every
-- foreign key, because surrogate primary keys are never updated.
-- =============================================================================

CREATE DATABASE IF NOT EXISTS vinbnb
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_0900_ai_ci;

USE vinbnb;

SET FOREIGN_KEY_CHECKS = 0;

DROP TABLE IF EXISTS consumer_inbox;
DROP TABLE IF EXISTS outbox_events;
DROP TABLE IF EXISTS daily_property_stats;
DROP TABLE IF EXISTS audit_logs;
DROP TABLE IF EXISTS reviews;
DROP TABLE IF EXISTS payments;
DROP TABLE IF EXISTS booking_nights;
DROP TABLE IF EXISTS room_availability;
DROP TABLE IF EXISTS bookings;
DROP TABLE IF EXISTS rooms;
DROP TABLE IF EXISTS room_types;
DROP TABLE IF EXISTS property_amenities;
DROP TABLE IF EXISTS amenities;
DROP TABLE IF EXISTS properties;
DROP TABLE IF EXISTS users;

SET FOREIGN_KEY_CHECKS = 1;

-- -----------------------------------------------------------------------------
-- 1. users — Accounts for all roles (GUEST, HOST, ADMIN)
-- -----------------------------------------------------------------------------
CREATE TABLE users (
  id              BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  full_name       VARCHAR(150)    NOT NULL,
  email           VARCHAR(255)    NOT NULL,
  password_hash   VARCHAR(255)    NOT NULL,
  phone_encrypted VARBINARY(255)  NULL,
  role            ENUM('GUEST', 'HOST', 'ADMIN') NOT NULL DEFAULT 'GUEST',
  status          ENUM('ACTIVE', 'BLOCKED', 'DELETED') NOT NULL DEFAULT 'ACTIVE',
  created_at      DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at      DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_users_email (email),
  KEY idx_users_role_status (role, status)
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 2. properties — Hotels / homestays owned by a HOST user
-- -----------------------------------------------------------------------------
CREATE TABLE properties (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  host_id     BIGINT UNSIGNED NOT NULL,
  name        VARCHAR(200)    NOT NULL,
  description TEXT            NULL,
  city        VARCHAR(100)    NOT NULL,
  address     VARCHAR(255)    NOT NULL,
  status      ENUM('ACTIVE', 'INACTIVE') NOT NULL DEFAULT 'ACTIVE',
  created_at  DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  KEY idx_properties_status_city (status, city),
  KEY idx_properties_host (host_id),
  CONSTRAINT fk_properties_host
    FOREIGN KEY (host_id) REFERENCES users (id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 3. amenities — Catalog of property amenities (Wi-Fi, pool, parking, ...)
-- -----------------------------------------------------------------------------
CREATE TABLE amenities (
  id   BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  code VARCHAR(50)     NOT NULL,
  name VARCHAR(100)    NOT NULL,
  icon VARCHAR(50)     NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_amenities_code (code),
  UNIQUE KEY uq_amenities_name (name)
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 4. property_amenities — Many-to-many join between properties and amenities
-- -----------------------------------------------------------------------------
CREATE TABLE property_amenities (
  property_id BIGINT UNSIGNED NOT NULL,
  amenity_id  BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (property_id, amenity_id),
  KEY idx_property_amenities_amenity (amenity_id),
  CONSTRAINT fk_pa_property
    FOREIGN KEY (property_id) REFERENCES properties (id)
    ON DELETE CASCADE,
  CONSTRAINT fk_pa_amenity
    FOREIGN KEY (amenity_id) REFERENCES amenities (id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 5. room_types — Room categories inside a property
--    All money columns in this schema are VND; there is no currency column.
--    uq_room_types_id_property looks redundant next to the PK, but it is the
--    parent key that the composite FK in `rooms` needs.
-- -----------------------------------------------------------------------------
CREATE TABLE room_types (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  property_id BIGINT UNSIGNED NOT NULL,
  name        VARCHAR(150)    NOT NULL,
  description TEXT            NULL,
  capacity    INT UNSIGNED    NOT NULL,
  base_price  DECIMAL(15, 2)  NOT NULL,
  created_at  DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_room_types_id_property (id, property_id),
  UNIQUE KEY uq_room_types_property_name (property_id, name),
  KEY idx_room_types_price_cap (base_price, capacity),
  CONSTRAINT chk_room_types_capacity CHECK (capacity > 0),
  CONSTRAINT chk_room_types_base_price CHECK (base_price >= 0),
  CONSTRAINT fk_room_types_property
    FOREIGN KEY (property_id) REFERENCES properties (id)
    ON DELETE CASCADE
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 6. rooms — Individually bookable physical rooms
--    Composite FK guarantees a room cannot reference another property's type.
-- -----------------------------------------------------------------------------
CREATE TABLE rooms (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  room_type_id BIGINT UNSIGNED NOT NULL,
  property_id  BIGINT UNSIGNED NOT NULL,
  room_number  VARCHAR(30)     NOT NULL,
  created_at   DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at   DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_rooms_property_number (property_id, room_number),
  KEY idx_rooms_type_property (room_type_id, property_id),
  CONSTRAINT fk_rooms_room_type_property
    FOREIGN KEY (room_type_id, property_id)
    REFERENCES room_types (id, property_id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 8. bookings — Guest reservations (created before room_availability for FK)
--    night_count is a STORED generated column so it never drifts from dates.
-- -----------------------------------------------------------------------------
CREATE TABLE bookings (
  id                  BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  booking_code        VARCHAR(32)     NOT NULL,
  -- Sent by the client. A repeated request with the same key returns the first
  -- booking. NULL for bookings that did not come from the web app.
  idempotency_key     VARCHAR(64)     CHARACTER SET ascii COLLATE ascii_bin NULL,
  user_id             BIGINT UNSIGNED NOT NULL,
  room_type_id        BIGINT UNSIGNED NOT NULL,
  check_in            DATE            NOT NULL,
  check_out           DATE            NOT NULL,
  guest_count         INT UNSIGNED    NOT NULL DEFAULT 1,
  night_count         INT             GENERATED ALWAYS AS (DATEDIFF(check_out, check_in)) STORED,
  status              ENUM('PENDING_PAYMENT', 'CONFIRMED', 'CANCELLED', 'EXPIRED', 'COMPLETED')
                        NOT NULL DEFAULT 'PENDING_PAYMENT',
  total_amount        DECIMAL(15, 2)  NOT NULL,
  hold_expires_at     DATETIME        NULL,
  confirmed_at        DATETIME        NULL,
  cancelled_at        DATETIME        NULL,
  cancellation_reason VARCHAR(255)    NULL,
  event_version       BIGINT UNSIGNED NOT NULL DEFAULT 0,
  created_at          DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at          DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_bookings_code (booking_code),
  UNIQUE KEY uq_bookings_user_idempotency (user_id, idempotency_key),
  KEY idx_bookings_user_created (user_id, created_at),
  KEY idx_bookings_status_hold (status, hold_expires_at),
  KEY idx_bookings_room_type_dates (room_type_id, check_in, check_out, status),
  KEY idx_bookings_created_status (created_at, status),
  CONSTRAINT chk_bookings_dates CHECK (check_out > check_in),
  CONSTRAINT chk_bookings_guest_count CHECK (guest_count > 0),
  CONSTRAINT chk_bookings_total_amount CHECK (total_amount >= 0),
  -- A pending booking without an expiry time would hold its room forever
  CONSTRAINT chk_bookings_pending_hold CHECK (
    status <> 'PENDING_PAYMENT' OR hold_expires_at IS NOT NULL
  ),
  CONSTRAINT chk_bookings_confirmed_at CHECK (
    status NOT IN ('CONFIRMED', 'COMPLETED') OR confirmed_at IS NOT NULL
  ),
  CONSTRAINT chk_bookings_cancelled_at CHECK (
    status <> 'CANCELLED' OR cancelled_at IS NOT NULL
  ),
  CONSTRAINT fk_bookings_user
    FOREIGN KEY (user_id) REFERENCES users (id)
    ON DELETE RESTRICT,
  CONSTRAINT fk_bookings_room_type
    FOREIGN KEY (room_type_id) REFERENCES room_types (id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 7. room_availability — Inventory core: 1 row per physical room per night
-- -----------------------------------------------------------------------------
CREATE TABLE room_availability (
  room_id    BIGINT UNSIGNED NOT NULL,
  stay_date  DATE            NOT NULL,
  price      DECIMAL(15, 2)  NOT NULL,
  status     ENUM('OPEN', 'HELD', 'BOOKED', 'CLOSED') NOT NULL DEFAULT 'OPEN',
  booking_id BIGINT UNSIGNED NULL,
  updated_at DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (room_id, stay_date),
  KEY idx_room_avail_date_status (stay_date, status, room_id, price, booking_id),
  KEY idx_room_avail_booking (booking_id),
  CONSTRAINT chk_room_avail_price CHECK (price >= 0),
  CONSTRAINT chk_room_avail_booking_status CHECK (
    (status IN ('OPEN', 'CLOSED') AND booking_id IS NULL)
    OR
    (status IN ('HELD', 'BOOKED') AND booking_id IS NOT NULL)
  ),
  CONSTRAINT fk_room_avail_room
    FOREIGN KEY (room_id) REFERENCES rooms (id)
    ON DELETE CASCADE,
  CONSTRAINT fk_room_avail_booking
    FOREIGN KEY (booking_id) REFERENCES bookings (id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 9. booking_nights — Immutable price snapshot per booked physical room-night
--    PK (booking_id, stay_date): a booking occupies exactly one room per night.
--    The same (room_id, stay_date) may appear again under another booking after
--    a cancellation, so double booking is prevented in room_availability.
-- -----------------------------------------------------------------------------
CREATE TABLE booking_nights (
  booking_id BIGINT UNSIGNED NOT NULL,
  room_id    BIGINT UNSIGNED NOT NULL,
  stay_date  DATE            NOT NULL,
  price      DECIMAL(15, 2)  NOT NULL,
  PRIMARY KEY (booking_id, stay_date),
  KEY idx_booking_nights_room_date (room_id, stay_date),
  KEY idx_booking_nights_stay_date (stay_date, room_id),
  CONSTRAINT chk_booking_nights_price CHECK (price >= 0),
  CONSTRAINT fk_bn_booking
    FOREIGN KEY (booking_id) REFERENCES bookings (id)
    ON DELETE RESTRICT,
  CONSTRAINT fk_bn_room
    FOREIGN KEY (room_id) REFERENCES rooms (id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 10. payments — Simulated payment attempts per booking
--     uq_payments_one_settled is the MySQL form of a partial unique index: the
--     key is NULL for PENDING/FAILED rows, and NULLs never collide. A booking
--     can fail many times but can be paid only once.
-- -----------------------------------------------------------------------------
CREATE TABLE payments (
  id              BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  booking_id      BIGINT UNSIGNED NOT NULL,
  amount          DECIMAL(15, 2)  NOT NULL,
  status          ENUM('PENDING', 'SUCCEEDED', 'FAILED', 'REFUNDED') NOT NULL DEFAULT 'PENDING',
  payment_method  VARCHAR(50)     NOT NULL DEFAULT 'SIMULATED',
  transaction_ref VARCHAR(100)    NULL,
  paid_at         DATETIME        NULL,
  event_version   BIGINT UNSIGNED NOT NULL DEFAULT 0,
  created_at      DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at      DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_payments_tx_ref (transaction_ref),
  UNIQUE KEY uq_payments_one_settled (
    (CASE WHEN status IN ('SUCCEEDED', 'REFUNDED') THEN booking_id END)
  ),
  KEY idx_payments_booking_status (booking_id, status),
  KEY idx_payments_paid_at (paid_at),
  CONSTRAINT chk_payments_amount CHECK (amount >= 0),
  CONSTRAINT chk_payments_paid_at CHECK (
    status NOT IN ('SUCCEEDED', 'REFUNDED') OR paid_at IS NOT NULL
  ),
  CONSTRAINT fk_payments_booking
    FOREIGN KEY (booking_id) REFERENCES bookings (id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 11. reviews — One review per completed booking
-- -----------------------------------------------------------------------------
CREATE TABLE reviews (
  id         BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
  booking_id BIGINT UNSIGNED  NOT NULL,
  rating     TINYINT UNSIGNED NOT NULL,
  comment    TEXT             NULL,
  created_at DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (id),
  UNIQUE KEY uq_reviews_booking (booking_id),
  CONSTRAINT chk_reviews_rating CHECK (rating BETWEEN 1 AND 5),
  CONSTRAINT fk_reviews_booking
    FOREIGN KEY (booking_id) REFERENCES bookings (id)
    ON DELETE RESTRICT
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 12. audit_logs — Trigger-written change log (partitioned by month)
--     No foreign keys (MySQL forbids FKs on partitioned tables).
--     RANGE COLUMNS on the raw column lets the optimizer prune partitions;
--     an expression such as YEAR(x)*100+MONTH(x) does not prune range filters.
-- -----------------------------------------------------------------------------
CREATE TABLE audit_logs (
  id         BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  table_name VARCHAR(64)     NOT NULL,
  record_id  BIGINT UNSIGNED NOT NULL,
  action     ENUM('INSERT', 'UPDATE', 'DELETE') NOT NULL,
  old_data   JSON            NULL,
  new_data   JSON            NULL,
  changed_by BIGINT UNSIGNED NULL,
  changed_at DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (id, changed_at),
  KEY idx_audit_table_record (table_name, record_id, changed_at),
  KEY idx_audit_changed_by (changed_by, changed_at)
) ENGINE=InnoDB
PARTITION BY RANGE COLUMNS (changed_at) (
  PARTITION p2026_01 VALUES LESS THAN ('2026-02-01'),
  PARTITION p2026_02 VALUES LESS THAN ('2026-03-01'),
  PARTITION p2026_03 VALUES LESS THAN ('2026-04-01'),
  PARTITION p2026_04 VALUES LESS THAN ('2026-05-01'),
  PARTITION p2026_05 VALUES LESS THAN ('2026-06-01'),
  PARTITION p2026_06 VALUES LESS THAN ('2026-07-01'),
  PARTITION p2026_07 VALUES LESS THAN ('2026-08-01'),
  PARTITION p2026_08 VALUES LESS THAN ('2026-09-01'),
  PARTITION p2026_09 VALUES LESS THAN ('2026-10-01'),
  PARTITION p2026_10 VALUES LESS THAN ('2026-11-01'),
  PARTITION p2026_11 VALUES LESS THAN ('2026-12-01'),
  PARTITION p2026_12 VALUES LESS THAN ('2027-01-01'),
  PARTITION p2027_01 VALUES LESS THAN ('2027-02-01'),
  PARTITION p2027_02 VALUES LESS THAN ('2027-03-01'),
  PARTITION p2027_03 VALUES LESS THAN ('2027-04-01'),
  PARTITION p2027_04 VALUES LESS THAN ('2027-05-01'),
  PARTITION p2027_05 VALUES LESS THAN ('2027-06-01'),
  PARTITION p2027_06 VALUES LESS THAN ('2027-07-01'),
  PARTITION p_future VALUES LESS THAN (MAXVALUE)
);

-- -----------------------------------------------------------------------------
-- 13. daily_property_stats — Pre-aggregated daily reporting table
-- -----------------------------------------------------------------------------
CREATE TABLE daily_property_stats (
  property_id        BIGINT UNSIGNED NOT NULL,
  stat_date          DATE            NOT NULL,
  revenue            DECIMAL(15, 2)  NOT NULL DEFAULT 0.00,
  nights_sold        INT UNSIGNED    NOT NULL DEFAULT 0,
  total_rooms        INT UNSIGNED    NOT NULL DEFAULT 0,
  occupancy_rate     DECIMAL(5, 2)   NOT NULL DEFAULT 0.00,
  cancelled_bookings INT UNSIGNED    NOT NULL DEFAULT 0,
  updated_at         DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (property_id, stat_date),
  KEY idx_daily_stats_date (stat_date),
  CONSTRAINT chk_dps_revenue CHECK (revenue >= 0),
  CONSTRAINT chk_dps_occupancy CHECK (occupancy_rate BETWEEN 0.00 AND 100.00),
  CONSTRAINT fk_dps_property
    FOREIGN KEY (property_id) REFERENCES properties (id)
    ON DELETE CASCADE
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 14. outbox_events — Transactional outbox for Debezium MySQL CDC -> Kafka
--     Insert-only. Column mapping for the Debezium Outbox Event Router:
--       event_id       -> table.field.event.id
--       aggregate_type -> route.by.field   (selects the Kafka topic)
--       aggregate_id   -> table.field.event.key (keeps order per aggregate)
--       event_type     -> table.fields.additional.placement (header)
--       payload        -> table.field.event.payload
--       created_at     -> not mapped: DATETIME has no time zone, so Kafka uses
--                         the commit time from the binary log instead
-- -----------------------------------------------------------------------------
CREATE TABLE outbox_events (
  event_id          CHAR(36)        NOT NULL,
  aggregate_type    ENUM('booking', 'payment', 'catalog') NOT NULL,
  aggregate_id      BIGINT UNSIGNED NOT NULL,
  aggregate_version BIGINT UNSIGNED NOT NULL,
  event_type        VARCHAR(100)    NOT NULL,
  payload           JSON            NOT NULL,
  created_at        DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (event_id),
  UNIQUE KEY uq_outbox_aggregate_version (aggregate_type, aggregate_id, aggregate_version),
  KEY idx_outbox_created_at (created_at),
  CONSTRAINT chk_outbox_version CHECK (aggregate_version > 0)
) ENGINE=InnoDB;

-- -----------------------------------------------------------------------------
-- 15. consumer_inbox — Idempotent consumer deduplication table
-- -----------------------------------------------------------------------------
CREATE TABLE consumer_inbox (
  consumer_name VARCHAR(100) NOT NULL,
  event_id      CHAR(36)     NOT NULL,
  processed_at  DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (consumer_name, event_id),
  KEY idx_consumer_inbox_processed (processed_at)
) ENGINE=InnoDB;
