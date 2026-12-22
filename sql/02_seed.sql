-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/02_seed.sql
-- Author: Tran Cao Bao Thy
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Usage (order matters):
--   1) 01_schema.sql   2) 02_seed.sql   3) 03_objects.sql   4) 06_tests_part2.sql
--   Always re-run 01_schema.sql first: it drops and recreates every table.
--
-- Description:
--   Small demo dataset: 12 users, 6 properties, 11 room types, 27 rooms,
--   90 days of history + 365 days of future inventory, and 256 bookings.
--   All dates are relative to CURDATE(), so the data never becomes outdated.
--   The same IDs and bookings are generated on every run.
--
-- IDs that 06_tests_part2.sql depends on (do not change):
--   user 1 = ADMIN | user 2 = host of property 1 | user 4 = host of room type 7
--   users 5, 6, 9, 10 = active guests
--   room type 7 = Entire Pine House, with exactly one room (room 19)
--   booking 11 = COMPLETED, owned by user 9, not reviewed yet
--   booking 20 = PENDING_PAYMENT whose 15-minute hold has already passed
--
-- Demo login for every account: password "Vinbnb@123" (development only).
-- =============================================================================

SET NAMES utf8mb4;
USE vinbnb;

-- Phone encryption: AES-256-CBC with a different random IV for each user.
-- Stored format: first 16 bytes = IV, remaining bytes = ciphertext.
-- The key below is for DEVELOPMENT ONLY. To use another key, set
-- @vinbnb_phone_key in the same session before running this file.
SET SESSION block_encryption_mode = 'aes-256-cbc';
SET @vinbnb_phone_key = COALESCE(@vinbnb_phone_key, UNHEX(SHA2('vinbnb-dev-only-key', 256)));

-- bcrypt hash (cost 10) of "Vinbnb@123"
SET @demo_hash = '$2b$10$OCTlIulwSImpZlpsm7hznuLlIcM9suwzpkZYs5lb8ofP12X9h2wAi';

-- Helper table: the booking plan. Everything about bookings is built from it.
-- *_day columns are day offsets from today (-10 = ten days ago).
DROP TEMPORARY TABLE IF EXISTS seed_bookings;
CREATE TEMPORARY TABLE seed_bookings (
  id            BIGINT UNSIGNED PRIMARY KEY,
  user_id       BIGINT UNSIGNED NOT NULL,
  room_id       BIGINT UNSIGNED NOT NULL,
  check_in_day  INT NOT NULL,
  nights        INT NOT NULL,
  guests        INT NOT NULL,
  status        VARCHAR(20) NOT NULL,
  created_at    DATETIME NOT NULL,
  is_paid       TINYINT(1) NOT NULL,       -- 1 = the payment succeeded
  cancelled_at  DATETIME NULL,
  cancel_reason VARCHAR(255) NULL
);

DROP TEMPORARY TABLE IF EXISTS seed_history;

-- All inserts succeed together or none of them do
START TRANSACTION;

-- -----------------------------------------------------------------------------
-- 1. Users (fake names, example.com emails, fake phone numbers)
--    phone_encrypted first holds only the random IV; the UPDATE adds the
--    encrypted phone number after it.
-- -----------------------------------------------------------------------------
INSERT INTO users (id, full_name, email, password_hash, phone_encrypted, role, status) VALUES
  ( 1, 'Quản Trị Viên',   'admin@example.com',   @demo_hash, RANDOM_BYTES(16), 'ADMIN', 'ACTIVE'),
  ( 2, 'Nguyễn Văn Hải',  'host.hai@example.com', @demo_hash, RANDOM_BYTES(16), 'HOST',  'ACTIVE'),
  ( 3, 'Trần Thị Mai',    'host.mai@example.com', @demo_hash, RANDOM_BYTES(16), 'HOST',  'ACTIVE'),
  ( 4, 'Lê Quang Đạt',    'host.dat@example.com', @demo_hash, RANDOM_BYTES(16), 'HOST',  'ACTIVE'),
  ( 5, 'Phạm Minh Anh',   'guest5@example.com',  @demo_hash, RANDOM_BYTES(16), 'GUEST', 'ACTIVE'),
  ( 6, 'Hoàng Gia Bảo',   'guest6@example.com',  @demo_hash, RANDOM_BYTES(16), 'GUEST', 'ACTIVE'),
  ( 7, 'Vũ Thu Hà',       'guest7@example.com',  @demo_hash, RANDOM_BYTES(16), 'GUEST', 'ACTIVE'),
  ( 8, 'Đặng Quốc Khánh', 'guest8@example.com',  @demo_hash, RANDOM_BYTES(16), 'GUEST', 'ACTIVE'),
  ( 9, 'Bùi Ngọc Lan',    'guest9@example.com',  @demo_hash, RANDOM_BYTES(16), 'GUEST', 'ACTIVE'),
  (10, 'Đỗ Hoàng Nam',    'guest10@example.com', @demo_hash, RANDOM_BYTES(16), 'GUEST', 'ACTIVE'),
  (11, 'Emma Wilson',     'guest11@example.com', @demo_hash, RANDOM_BYTES(16), 'GUEST', 'ACTIVE'),
  (12, 'Tài Khoản Bị Khóa', 'blocked@example.com', @demo_hash, RANDOM_BYTES(16), 'GUEST', 'BLOCKED');

UPDATE users
SET phone_encrypted = CONCAT(
      phone_encrypted,
      AES_ENCRYPT(CONCAT('09000000', LPAD(id, 2, '0')), @vinbnb_phone_key, phone_encrypted)
    );

-- -----------------------------------------------------------------------------
-- 2. Properties, amenities, room types
-- -----------------------------------------------------------------------------
INSERT INTO properties (id, host_id, name, description, city, address, status) VALUES
  (1, 2, 'Hoan Kiem Boutique Hotel', 'Small hotel near the Old Quarter.',      'Ha Noi',           '12 Demo Street, Hoan Kiem', 'ACTIVE'),
  (2, 2, 'My Khe Beach Hotel',       'Sea-view rooms close to the beach.',     'Da Nang',          '34 Demo Street, Son Tra',   'ACTIVE'),
  (3, 3, 'Ben Thanh City Stay',      'Modern studios in the city centre.',     'Ho Chi Minh City', '56 Demo Street, District 1', 'ACTIVE'),
  (4, 4, 'Pine Hill Da Lat',         'Quiet homestay surrounded by pines.',    'Da Lat',           '78 Demo Street, Ward 3',    'ACTIVE'),
  (5, 3, 'Hoi An Riverside Homestay','Family-run homestay by the river.',      'Hoi An',           '90 Demo Street, Cam Nam',   'ACTIVE'),
  (6, 4, 'Old Lake House (closed)',  'Inactive property for negative tests.',  'Da Lat',           '99 Demo Street, Ward 10',   'INACTIVE');

INSERT INTO amenities (id, code, name, icon) VALUES
  (1, 'WIFI',      'Wi-Fi',            'wifi'),
  (2, 'POOL',      'Swimming pool',    'pool'),
  (3, 'PARKING',   'Free parking',     'parking'),
  (4, 'BREAKFAST', 'Breakfast',        'coffee'),
  (5, 'AC',        'Air conditioning', 'snowflake'),
  (6, 'GYM',       'Gym',              'dumbbell'),
  (7, 'KITCHEN',   'Shared kitchen',   'utensils'),
  (8, 'PET',       'Pet friendly',     'paw');

INSERT INTO property_amenities (property_id, amenity_id) VALUES
  (1,1),(1,4),(1,5),
  (2,1),(2,2),(2,3),(2,4),(2,5),(2,6),
  (3,1),(3,5),(3,6),
  (4,1),(4,3),(4,7),(4,8),
  (5,1),(5,3),(5,4),(5,7),
  (6,1);

INSERT INTO room_types (id, property_id, name, description, capacity, base_price) VALUES
  ( 1, 1, 'Standard Double',   'One double bed.',                       2,  800000),
  ( 2, 1, 'Family Suite',      'Two bedrooms.',                         4, 1500000),
  ( 3, 2, 'Sea View Double',   'Double bed with a sea-view balcony.',   2, 1200000),
  ( 4, 2, 'Beach Family Room', 'Two double beds.',                      4, 1900000),
  ( 5, 3, 'City Studio',       'Studio with a small kitchen.',          2, 1000000),
  ( 6, 3, 'Twin Room',         'Two single beds.',                      2,  900000),
  ( 7, 4, 'Entire Pine House', 'The whole house; only one exists.',     6, 3500000),
  ( 8, 4, 'Garden Double',     'Double bed with a garden view.',        2,  700000),
  ( 9, 5, 'Riverside Double',  'Double bed with a river view.',         2,  850000),
  (10, 5, 'Family Loft',       'Loft with one double and two singles.', 4, 1300000),
  (11, 6, 'Lake Double',       'Belongs to the inactive property.',     2,  600000);

-- -----------------------------------------------------------------------------
-- 3. Rooms (27)
-- -----------------------------------------------------------------------------
INSERT INTO rooms (id, room_type_id, property_id, room_number) VALUES
  ( 1, 1,1,'101'), ( 2, 1,1,'102'), ( 3, 1,1,'103'), ( 4, 1,1,'104'),
  ( 5, 2,1,'201'), ( 6, 2,1,'202'),
  ( 7, 3,2,'301'), ( 8, 3,2,'302'), ( 9, 3,2,'303'), (10, 3,2,'304'),
  (11, 4,2,'401'), (12, 4,2,'402'),
  (13, 5,3,'501'), (14, 5,3,'502'), (15, 5,3,'503'),
  (16, 6,3,'601'), (17, 6,3,'602'), (18, 6,3,'603'),
  (19, 7,4,'HOUSE'),
  (20, 8,4,'G1'),  (21, 8,4,'G2'),  (22, 8,4,'G3'),
  (23, 9,5,'R1'),  (24, 9,5,'R2'),
  (25,10,5,'L1'),  (26,10,5,'L2'),
  (27,11,6,'OLD1');

-- -----------------------------------------------------------------------------
-- 4. room_availability: one row per room per night
--    From 90 days ago to 364 days ahead = 455 nights x 27 rooms = 12,285 rows.
--    Friday and Saturday nights cost 20% more.
-- -----------------------------------------------------------------------------
INSERT INTO room_availability (room_id, stay_date, price, status, booking_id)
WITH RECURSIVE days(n) AS (
  SELECT -90
  UNION ALL
  SELECT n + 1 FROM days WHERE n < 364
)
SELECT
  r.id,
  DATE_ADD(CURDATE(), INTERVAL d.n DAY),
  rt.base_price * IF(DAYOFWEEK(DATE_ADD(CURDATE(), INTERVAL d.n DAY)) IN (6, 7), 1.2, 1),
  'OPEN',
  NULL
FROM rooms r
JOIN room_types rt ON rt.id = r.room_type_id
CROSS JOIN days d;

-- -----------------------------------------------------------------------------
-- 5. Booking plan, part A: 20 fixed bookings that cover every status
-- -----------------------------------------------------------------------------
INSERT INTO seed_bookings VALUES
  -- Finished stays
  ( 1,  5,  1, -85, 3, 2, 'COMPLETED', CURDATE() - INTERVAL 95 DAY + INTERVAL  9 HOUR, 1, NULL, NULL),
  ( 2,  6,  1, -60, 2, 2, 'COMPLETED', CURDATE() - INTERVAL 70 DAY + INTERVAL 10 HOUR, 1, NULL, NULL),
  ( 3,  7,  5, -72, 4, 4, 'COMPLETED', CURDATE() - INTERVAL 80 DAY + INTERVAL 11 HOUR, 1, NULL, NULL),
  ( 4,  8,  7, -66, 3, 2, 'COMPLETED', CURDATE() - INTERVAL 75 DAY + INTERVAL 14 HOUR, 1, NULL, NULL),
  ( 5,  9, 11, -50, 5, 4, 'COMPLETED', CURDATE() - INTERVAL 62 DAY + INTERVAL 15 HOUR, 1, NULL, NULL),
  ( 6, 10, 13, -45, 2, 1, 'COMPLETED', CURDATE() - INTERVAL 50 DAY + INTERVAL 16 HOUR, 1, NULL, NULL),
  ( 7, 11, 16, -40, 3, 2, 'COMPLETED', CURDATE() - INTERVAL 48 DAY + INTERVAL 20 HOUR, 1, NULL, NULL),
  ( 8,  5, 19, -35, 3, 6, 'COMPLETED', CURDATE() - INTERVAL 55 DAY + INTERVAL  9 HOUR, 1, NULL, NULL),
  ( 9,  6, 20, -30, 2, 2, 'COMPLETED', CURDATE() - INTERVAL 37 DAY + INTERVAL 13 HOUR, 1, NULL, NULL),
  (10,  7, 23, -25, 4, 2, 'COMPLETED', CURDATE() - INTERVAL 33 DAY + INTERVAL 18 HOUR, 1, NULL, NULL),
  (11,  9,  7, -14, 3, 2, 'COMPLETED', CURDATE() - INTERVAL 24 DAY + INTERVAL 19 HOUR, 1, NULL, NULL),
  (12, 10,  2, -10, 2, 2, 'COMPLETED', CURDATE() - INTERVAL 15 DAY + INTERVAL  8 HOUR, 1, NULL, NULL),
  (13,  8, 25,  -7, 3, 3, 'COMPLETED', CURDATE() - INTERVAL 20 DAY + INTERVAL 21 HOUR, 1, NULL, NULL),
  -- Guest is staying right now
  (14, 11,  8,  -1, 3, 2, 'CONFIRMED', CURDATE() - INTERVAL 12 DAY + INTERVAL 10 HOUR, 1, NULL, NULL),
  -- Upcoming paid stays
  (15,  5,  3,   5, 2, 2, 'CONFIRMED', CURDATE() - INTERVAL  4 DAY + INTERVAL 12 HOUR, 1, NULL, NULL),
  (16,  6, 12,  12, 3, 4, 'CONFIRMED', CURDATE() - INTERVAL  3 DAY + INTERVAL 17 HOUR, 1, NULL, NULL),
  -- Cancelled after payment (refunded) / cancelled before payment
  (17,  7, 14,  20, 2, 2, 'CANCELLED', CURDATE() - INTERVAL  6 DAY + INTERVAL  9 HOUR, 1,
       CURDATE() - INTERVAL 2 DAY + INTERVAL 9 HOUR, 'Change of travel plans'),
  (18,  8, 19,  25, 2, 4, 'CANCELLED', CURDATE() - INTERVAL  3 DAY + INTERVAL 11 HOUR, 0,
       CURDATE() - INTERVAL 3 DAY + INTERVAL 11 HOUR + INTERVAL 6 MINUTE, 'Booked the wrong dates'),
  -- Guest never paid
  (19, 10, 21, -20, 2, 2, 'EXPIRED',   CURDATE() - INTERVAL 28 DAY + INTERVAL 22 HOUR, 0, NULL, NULL),
  -- Hold ended 5 minutes ago; ev_expire_holds will release it
  (20, 11, 17,   9, 2, 2, 'PENDING_PAYMENT', NOW() - INTERVAL 20 MINUTE, 0, NULL, NULL);

-- -----------------------------------------------------------------------------
-- 6. Booking plan, part B: generated history so the reports have enough data
--    Each room's last 90 days are split into 15 slots of 6 days, with at most
--    one booking per slot, so generated stays can never overlap.
--    CRC32 gives numbers that look random but are the same on every run.
-- -----------------------------------------------------------------------------
CREATE TEMPORARY TABLE seed_history AS
WITH RECURSIVE slots(k) AS (
  SELECT 0
  UNION ALL
  SELECT k + 1 FROM slots WHERE k < 14
),
candidates AS (
  SELECT
    r.id AS room_id,
    rt.capacity,
    s.k,
    CAST(CRC32(CONCAT('pick-',  r.id, '-', s.k)) AS SIGNED) % 100 AS pick,
    -90 + s.k * 6 + CAST(CRC32(CONCAT('start-', r.id, '-', s.k)) AS SIGNED) % 2 AS check_in_day,
    1 + CAST(CRC32(CONCAT('len-',   r.id, '-', s.k)) AS SIGNED) % 4 AS nights,
    3 + CAST(CRC32(CONCAT('lead-',  r.id, '-', s.k)) AS SIGNED) % 25 AS lead_days,
    5 + CAST(CRC32(CONCAT('user-',  r.id, '-', s.k)) AS SIGNED) % 7 AS user_id,
    8 * 60 + CAST(CRC32(CONCAT('time-', r.id, '-', s.k)) AS SIGNED) % 840 AS created_minute
  FROM rooms r
  JOIN room_types rt ON rt.id = r.room_type_id
  JOIN properties p  ON p.id  = rt.property_id AND p.status = 'ACTIVE'
  CROSS JOIN slots s
)
SELECT
  20 + ROW_NUMBER() OVER (ORDER BY c.k, c.room_id) AS id,
  c.user_id,
  c.room_id,
  c.check_in_day,
  c.nights,
  1 + c.pick % c.capacity AS guests,
  CASE
    WHEN c.pick < 50 THEN 'COMPLETED'
    WHEN c.pick < 57 THEN 'CANCELLED'
    ELSE 'EXPIRED'
  END AS status,
  CURDATE() + INTERVAL (c.check_in_day - c.lead_days) DAY
            + INTERVAL c.created_minute MINUTE AS created_at
FROM candidates c
WHERE c.pick < 60                       -- the other slots stay empty
  AND NOT EXISTS (                      -- skip slots used by the fixed bookings
    SELECT 1
    FROM seed_bookings f
    WHERE f.room_id = c.room_id
      AND f.check_in_day < c.check_in_day + c.nights
      AND f.check_in_day + f.nights > c.check_in_day
  );

INSERT INTO seed_bookings
SELECT
  id, user_id, room_id, check_in_day, nights, guests, status, created_at,
  IF(status = 'EXPIRED', 0, 1),
  IF(status = 'CANCELLED', created_at + INTERVAL 1 DAY, NULL),
  IF(status = 'CANCELLED', 'Change of travel plans', NULL)
FROM seed_history;

-- -----------------------------------------------------------------------------
-- 7. bookings (total_amount is the sum of the nightly prices)
-- -----------------------------------------------------------------------------
INSERT INTO bookings (
  id, booking_code, user_id, room_type_id, check_in, check_out, guest_count,
  status, total_amount, hold_expires_at, confirmed_at, cancelled_at,
  cancellation_reason, event_version, created_at
)
SELECT
  s.id,
  CONCAT('VNB-SEED-', LPAD(s.id, 5, '0')),
  s.user_id,
  r.room_type_id,
  CURDATE() + INTERVAL s.check_in_day DAY,
  CURDATE() + INTERVAL (s.check_in_day + s.nights) DAY,
  s.guests,
  s.status,
  (SELECT SUM(ra.price)
   FROM room_availability ra
   WHERE ra.room_id = s.room_id
     AND ra.stay_date >= CURDATE() + INTERVAL s.check_in_day DAY
     AND ra.stay_date <  CURDATE() + INTERVAL (s.check_in_day + s.nights) DAY),
  IF(s.status IN ('PENDING_PAYMENT', 'EXPIRED'), s.created_at + INTERVAL 15 MINUTE, NULL),
  IF(s.is_paid = 1, s.created_at + INTERVAL 5 MINUTE, NULL),
  s.cancelled_at,
  s.cancel_reason,
  1,
  s.created_at
FROM seed_bookings s
JOIN rooms r ON r.id = s.room_id
ORDER BY s.id;

-- -----------------------------------------------------------------------------
-- 8. booking_nights: price snapshot for each night (kept after cancellation)
-- -----------------------------------------------------------------------------
INSERT INTO booking_nights (booking_id, room_id, stay_date, price)
SELECT s.id, ra.room_id, ra.stay_date, ra.price
FROM seed_bookings s
JOIN room_availability ra
  ON  ra.room_id    = s.room_id
  AND ra.stay_date >= CURDATE() + INTERVAL s.check_in_day DAY
  AND ra.stay_date <  CURDATE() + INTERVAL (s.check_in_day + s.nights) DAY;

-- Only active or finished bookings occupy the room.
-- CANCELLED and EXPIRED bookings leave their nights OPEN.
UPDATE room_availability ra
JOIN booking_nights bn ON bn.room_id = ra.room_id AND bn.stay_date = ra.stay_date
JOIN bookings b        ON b.id = bn.booking_id
SET ra.status     = IF(b.status = 'PENDING_PAYMENT', 'HELD', 'BOOKED'),
    ra.booking_id = b.id
WHERE b.status IN ('PENDING_PAYMENT', 'CONFIRMED', 'COMPLETED');

-- Room 104 (id 4) is closed for maintenance for 5 nights
UPDATE room_availability
SET status = 'CLOSED'
WHERE room_id = 4
  AND stay_date BETWEEN CURDATE() + INTERVAL 20 DAY AND CURDATE() + INTERVAL 24 DAY
  AND status = 'OPEN';

-- -----------------------------------------------------------------------------
-- 9. payments: SUCCEEDED for paid stays, REFUNDED for paid then cancelled
-- -----------------------------------------------------------------------------
INSERT INTO payments (booking_id, amount, status, payment_method, transaction_ref, paid_at, event_version, created_at)
SELECT
  b.id,
  b.total_amount,
  IF(b.status = 'CANCELLED', 'REFUNDED', 'SUCCEEDED'),
  'SIMULATED',
  CONCAT('SIM-SEED-', LPAD(b.id, 5, '0')),
  b.confirmed_at,
  1,
  b.confirmed_at
FROM bookings b
WHERE b.confirmed_at IS NOT NULL
ORDER BY b.id;

-- Booking 15: the first payment attempt failed, the second one succeeded
INSERT INTO payments (booking_id, amount, status, payment_method, transaction_ref, paid_at, event_version, created_at)
SELECT id, total_amount, 'FAILED', 'SIMULATED', 'SIM-SEED-00015-FAILED', NULL, 1, created_at + INTERVAL 2 MINUTE
FROM bookings
WHERE id = 15;

-- -----------------------------------------------------------------------------
-- 10. reviews (booking 11 has none on purpose: test T8 writes it)
-- -----------------------------------------------------------------------------
INSERT INTO reviews (booking_id, rating, comment, created_at)
SELECT
  b.id,
  5 - CRC32(CONCAT('rate-', b.id)) % 3,
  ELT(1 + CRC32(CONCAT('rate-', b.id)) % 3,
      'Excellent stay, would come back.',
      'Clean room and friendly host.',
      'Good location, a bit noisy at night.'),
  LEAST(NOW(), b.check_out + INTERVAL 1 DAY)
FROM bookings b
WHERE b.status = 'COMPLETED'
  AND b.id <> 11
  AND (b.id <= 10 OR CRC32(CONCAT('review-', b.id)) % 100 < 40)
ORDER BY b.id;

COMMIT;

DROP TEMPORARY TABLE IF EXISTS seed_bookings;
DROP TEMPORARY TABLE IF EXISTS seed_history;

-- -----------------------------------------------------------------------------
-- 11. Summary
-- -----------------------------------------------------------------------------
SELECT 'users' AS table_name, COUNT(*) AS row_count FROM users
UNION ALL SELECT 'properties',        COUNT(*) FROM properties
UNION ALL SELECT 'room_types',        COUNT(*) FROM room_types
UNION ALL SELECT 'rooms',             COUNT(*) FROM rooms
UNION ALL SELECT 'room_availability', COUNT(*) FROM room_availability
UNION ALL SELECT 'bookings',          COUNT(*) FROM bookings
UNION ALL SELECT 'booking_nights',    COUNT(*) FROM booking_nights
UNION ALL SELECT 'payments',          COUNT(*) FROM payments
UNION ALL SELECT 'reviews',           COUNT(*) FROM reviews;
