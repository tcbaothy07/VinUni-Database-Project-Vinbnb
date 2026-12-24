-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/05_perf_seed.sql
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Description:
--   Large dataset for the performance tests (NFR3): about 700,000 inventory rows.
--   For measuring only. Not part of the normal start.
--
-- Usage: load AFTER 02_seed.sql and BEFORE 03_objects.sql, so that the triggers
--   do not write one audit row and one event for every generated booking:
--     cat sql/01_schema.sql sql/02_seed.sql sql/05_perf_seed.sql \
--         sql/03_objects.sql sql/04_security.sql \
--       | docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!'
--   This deletes and rebuilds the vinbnb database. See docs/PERFORMANCE_SECURITY.md.
--
-- What it adds to the small seed (ids start at 1001, so nothing overlaps):
--   5,000 guests, 250 hosts, 250 properties, 500 room types, 1,500 rooms,
--   455 nights per room, and bookings, payments and reviews for these rooms.
--   CRC32 instead of RAND(): the same data on every run of the same day.
-- =============================================================================

USE vinbnb;
SET SESSION cte_max_recursion_depth = 10000;

DROP TEMPORARY TABLE IF EXISTS perf_n;
CREATE TEMPORARY TABLE perf_n (n INT PRIMARY KEY);
INSERT INTO perf_n
WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 5250)
SELECT n FROM seq;

START TRANSACTION;

-- Users 1001-6000 are guests, 6001-6250 are hosts. Same demo password as user 1.
INSERT INTO users (id, full_name, email, password_hash, role)
SELECT 1000 + n, CONCAT('Perf User ', n), CONCAT('perf', n, '@example.com'),
       (SELECT h.password_hash FROM (SELECT password_hash FROM users WHERE id = 1) h),
       IF(n <= 5000, 'GUEST', 'HOST')
FROM perf_n;

INSERT INTO properties (id, host_id, name, description, city, address)
SELECT 1000 + n, 6000 + n, CONCAT('Perf Hotel ', n), 'Generated for performance tests.',
       ELT(1 + n % 10, 'Ha Noi', 'Da Nang', 'Ho Chi Minh City', 'Da Lat', 'Hoi An',
           'Hue', 'Nha Trang', 'Sa Pa', 'Ha Long', 'Can Tho'),
       CONCAT(n, ' Perf Street')
FROM perf_n WHERE n <= 250;

INSERT INTO property_amenities (property_id, amenity_id)
SELECT p.id, a.id FROM properties p JOIN amenities a
WHERE p.id > 1000 AND CRC32(CONCAT('am-', p.id, '-', a.id)) % 2 = 0;

-- Room types 1001-1500: two per property
INSERT INTO room_types (id, property_id, name, capacity, base_price)
SELECT 1000 + n, 1001 + (n - 1) DIV 2, IF(n % 2, 'Double', 'Family'), IF(n % 2, 2, 4),
       (5 + CRC32(CONCAT('price-', n)) % 26) * 100000
FROM perf_n WHERE n <= 500;

-- Rooms 1001-2500: three per type
INSERT INTO rooms (id, room_type_id, property_id, room_number)
SELECT 1000 + n, 1001 + (n - 1) DIV 3, 1001 + (n - 1) DIV 6, CONCAT('P', 101 + (n - 1) % 6)
FROM perf_n WHERE n <= 1500;

INSERT INTO room_availability (room_id, stay_date, price)
SELECT r.id, CURDATE() + INTERVAL (d.n - 91) DAY, rt.base_price
FROM rooms r
JOIN room_types rt ON rt.id = r.room_type_id
JOIN perf_n d ON d.n <= 455
WHERE r.id > 1000;

-- Each room has 75 slots of 6 days. A slot has at most one booking of 1 to 4
-- nights, so bookings never overlap. Past slots are 60% full, future ones 25%.
DROP TEMPORARY TABLE IF EXISTS perf_bookings;
CREATE TEMPORARY TABLE perf_bookings (
  id INT AUTO_INCREMENT PRIMARY KEY, room_id BIGINT UNSIGNED, room_type_id BIGINT UNSIGNED,
  user_id BIGINT UNSIGNED, check_in DATE, nights INT, status VARCHAR(20), created_at DATETIME, price DECIMAL(15,2)
) AUTO_INCREMENT = 100001;

INSERT INTO perf_bookings (room_id, room_type_id, user_id, check_in, nights, status, created_at, price)
SELECT room_id, room_type_id, 1001 + CRC32(CONCAT('u-', room_id, '-', k)) % 5000,
       check_in, nights,
       CASE WHEN CRC32(CONCAT('c-', room_id, '-', k)) % 10 = 0 THEN 'CANCELLED'
            WHEN check_in + INTERVAL nights DAY <= CURDATE() THEN 'COMPLETED'
            ELSE 'CONFIRMED' END,
       LEAST(check_in - INTERVAL 1 DAY, CURDATE() - INTERVAL 1 DAY) - INTERVAL CRC32(CONCAT('l-', room_id, '-', k)) % 60 DAY,
       base_price
FROM (
  SELECT r.id AS room_id, r.room_type_id, rt.base_price, s.n AS k,
         CURDATE() + INTERVAL (-90 + (s.n - 1) * 6) DAY AS check_in,
         1 + CRC32(CONCAT('n-', r.id, '-', s.n)) % 4 AS nights
  FROM rooms r
  JOIN room_types rt ON rt.id = r.room_type_id
  JOIN perf_n s ON s.n <= 75
  WHERE r.id > 1000
    AND CRC32(CONCAT('b-', r.id, '-', s.n)) % 100 < IF(s.n <= 15, 60, 25)
) slots;

INSERT INTO bookings (id, booking_code, user_id, room_type_id, check_in, check_out, guest_count, status,
                      total_amount, confirmed_at, cancelled_at, event_version, created_at)
SELECT id, CONCAT('VNB-PERF-', id), user_id, room_type_id, check_in, check_in + INTERVAL nights DAY, 1, status,
       price * nights, created_at, IF(status = 'CANCELLED', created_at + INTERVAL 1 HOUR, NULL), 1, created_at
FROM perf_bookings;

INSERT INTO booking_nights (booking_id, room_id, stay_date, price)
SELECT b.id, b.room_id, b.check_in + INTERVAL (d.n - 1) DAY, b.price
FROM perf_bookings b JOIN perf_n d ON d.n <= b.nights;

UPDATE room_availability ra
JOIN booking_nights bn ON bn.room_id = ra.room_id AND bn.stay_date = ra.stay_date
JOIN bookings b ON b.id = bn.booking_id
SET ra.status = 'BOOKED', ra.booking_id = b.id
WHERE b.id > 100000 AND b.status IN ('CONFIRMED', 'COMPLETED');

INSERT INTO payments (booking_id, amount, status, payment_method, transaction_ref, paid_at, event_version, created_at)
SELECT id, total_amount, IF(status = 'CANCELLED', 'REFUNDED', 'SUCCEEDED'), 'SIMULATED',
       CONCAT('SIM-PERF-', id), created_at, 1, created_at
FROM bookings WHERE id > 100000;

INSERT INTO reviews (booking_id, rating, comment)
SELECT id, 3 + CRC32(CONCAT('r-', id)) % 3, 'Generated review.'
FROM bookings WHERE id > 100000 AND status = 'COMPLETED' AND CRC32(CONCAT('v-', id)) % 2 = 0;

COMMIT;

-- 20,000 audit rows spread over 2026, to show partition pruning
INSERT INTO audit_logs (table_name, record_id, action, new_data, changed_at)
SELECT 'bookings', 100000 + a.n + (b.n - 1) * 5000, 'INSERT', JSON_OBJECT('source', 'perf'),
       '2026-01-01' + INTERVAL CRC32(CONCAT('t-', a.n, '-', b.n)) % 357 DAY
FROM (SELECT n FROM perf_n WHERE n <= 5000) a
JOIN (SELECT 1 AS n UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4) b;

DROP TEMPORARY TABLE perf_bookings;
DROP TEMPORARY TABLE perf_n;

ANALYZE TABLE users, properties, room_types, rooms, room_availability, bookings,
              booking_nights, payments, reviews, audit_logs;

SELECT (SELECT COUNT(*) FROM room_availability) AS inventory_rows,
       (SELECT COUNT(*) FROM bookings)          AS bookings,
       (SELECT COUNT(*) FROM booking_nights)    AS booked_nights,
       (SELECT COUNT(*) FROM payments)          AS payments,
       (SELECT COUNT(*) FROM reviews)           AS reviews,
       (SELECT COUNT(*) FROM audit_logs)        AS audit_rows;
