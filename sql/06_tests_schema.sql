-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/06_tests_schema.sql
-- Author: Vu Hoang Tue Anh (schema and constraint tests)
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Usage: run after 01_schema.sql, 02_seed.sql and 03_objects.sql:
--     mysql -u root -p vinbnb < sql/06_tests_schema.sql
--
-- Almost every statement below breaks one rule on purpose. A test passes only
-- when MySQL answers with the expected error number (0 = the statement must be
-- accepted). All work is rolled back.
--   1062 duplicate key | 1451 parent row is referenced | 1452 parent not found
--   3819 CHECK violated
-- =============================================================================

USE vinbnb;

DROP PROCEDURE IF EXISTS sp_test_expect;
DROP PROCEDURE IF EXISTS sp_run_schema_tests;

DROP TEMPORARY TABLE IF EXISTS tmp_schema_tests;
CREATE TEMPORARY TABLE tmp_schema_tests (
  test_no   INT AUTO_INCREMENT PRIMARY KEY,
  rule_name VARCHAR(80)  NOT NULL,
  expected  INT          NOT NULL,
  actual    INT          NOT NULL,
  detail    VARCHAR(255) NULL
) ENGINE=MEMORY;   -- MEMORY rows survive the ROLLBACK inside each test

DELIMITER $$

-- Runs one statement, records the error number it raised (0 = accepted)
CREATE PROCEDURE sp_test_expect(IN p_rule VARCHAR(80), IN p_expected INT, IN p_sql TEXT)
BEGIN
  DECLARE v_errno INT DEFAULT 0;
  DECLARE v_msg   TEXT DEFAULT 'accepted';

  START TRANSACTION;
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
      GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
    SET @test_sql = p_sql;
    PREPARE stmt FROM @test_sql;
    EXECUTE stmt;
    DEALLOCATE PREPARE stmt;
  END;
  ROLLBACK;

  INSERT INTO tmp_schema_tests (rule_name, expected, actual, detail)
  VALUES (p_rule, p_expected, v_errno, LEFT(v_msg, 255));
END$$

CREATE PROCEDURE sp_run_schema_tests()
BEGIN
  -- CHECK constraints ---------------------------------------------------------
  CALL sp_test_expect('chk_room_types_capacity', 3819,
    'INSERT INTO room_types (property_id, name, capacity, base_price) VALUES (1, ''T'', 0, 1)');
  CALL sp_test_expect('chk_room_types_base_price', 3819,
    'INSERT INTO room_types (property_id, name, capacity, base_price) VALUES (1, ''T'', 1, -1)');
  CALL sp_test_expect('chk_bookings_dates', 3819,
    'INSERT INTO bookings (booking_code, user_id, room_type_id, check_in, check_out, total_amount, hold_expires_at) VALUES (''T'', 5, 1, ''2027-01-02'', ''2027-01-02'', 1, NOW())');
  CALL sp_test_expect('chk_bookings_guest_count', 3819,
    'INSERT INTO bookings (booking_code, user_id, room_type_id, check_in, check_out, guest_count, total_amount, hold_expires_at) VALUES (''T'', 5, 1, ''2027-01-01'', ''2027-01-02'', 0, 1, NOW())');
  CALL sp_test_expect('chk_bookings_total_amount', 3819,
    'INSERT INTO bookings (booking_code, user_id, room_type_id, check_in, check_out, total_amount, hold_expires_at) VALUES (''T'', 5, 1, ''2027-01-01'', ''2027-01-02'', -1, NOW())');
  CALL sp_test_expect('chk_bookings_pending_hold', 3819,
    'INSERT INTO bookings (booking_code, user_id, room_type_id, check_in, check_out, total_amount) VALUES (''T'', 5, 1, ''2027-01-01'', ''2027-01-02'', 1)');
  CALL sp_test_expect('chk_bookings_confirmed_at', 3819,
    'INSERT INTO bookings (booking_code, user_id, room_type_id, check_in, check_out, status, total_amount) VALUES (''T'', 5, 1, ''2027-01-01'', ''2027-01-02'', ''CONFIRMED'', 1)');
  CALL sp_test_expect('chk_bookings_cancelled_at', 3819,
    'INSERT INTO bookings (booking_code, user_id, room_type_id, check_in, check_out, status, total_amount) VALUES (''T'', 5, 1, ''2027-01-01'', ''2027-01-02'', ''CANCELLED'', 1)');
  CALL sp_test_expect('chk_room_avail_price', 3819,
    'UPDATE room_availability SET price = -1 WHERE room_id = 1 AND stay_date = CURDATE()');
  CALL sp_test_expect('chk_room_avail_booking_status (HELD without booking)', 3819,
    'UPDATE room_availability SET status = ''HELD'', booking_id = NULL WHERE room_id = 4 AND stay_date = CURDATE() + INTERVAL 20 DAY');
  CALL sp_test_expect('chk_room_avail_booking_status (CLOSED with booking)', 3819,
    'UPDATE room_availability SET booking_id = 1 WHERE room_id = 4 AND stay_date = CURDATE() + INTERVAL 20 DAY');
  CALL sp_test_expect('chk_booking_nights_price', 3819,
    'UPDATE booking_nights SET price = -1 WHERE booking_id = 1');
  CALL sp_test_expect('chk_payments_amount', 3819,
    'INSERT INTO payments (booking_id, amount) VALUES (1, -1)');
  CALL sp_test_expect('chk_payments_paid_at', 3819,
    'UPDATE payments SET paid_at = NULL WHERE booking_id = 1');
  CALL sp_test_expect('chk_reviews_rating', 3819,
    'UPDATE reviews SET rating = 6 WHERE booking_id = 1');
  CALL sp_test_expect('chk_dps_revenue', 3819,
    'UPDATE daily_property_stats SET revenue = -1 WHERE property_id = 1');
  CALL sp_test_expect('chk_dps_occupancy', 3819,
    'UPDATE daily_property_stats SET occupancy_rate = 101 WHERE property_id = 1');
  CALL sp_test_expect('chk_outbox_version', 3819,
    'INSERT INTO outbox_events VALUES (UUID(), ''booking'', 1, 0, ''T'', ''{}'', NOW(3))');

  -- UNIQUE keys and primary keys ----------------------------------------------
  CALL sp_test_expect('uq_users_email (case-insensitive)', 1062,
    'INSERT INTO users (full_name, email, password_hash) SELECT ''T'', UPPER(email), ''x'' FROM users WHERE id = 5');
  CALL sp_test_expect('uq_amenities_code', 1062,
    'INSERT INTO amenities (code, name) SELECT code, ''T'' FROM amenities WHERE id = 1');
  CALL sp_test_expect('uq_amenities_name', 1062,
    'INSERT INTO amenities (code, name) SELECT ''T'', name FROM amenities WHERE id = 1');
  CALL sp_test_expect('PK property_amenities', 1062,
    'INSERT INTO property_amenities SELECT * FROM property_amenities LIMIT 1');
  CALL sp_test_expect('uq_room_types_property_name', 1062,
    'INSERT INTO room_types (property_id, name, capacity, base_price) SELECT property_id, name, 1, 1 FROM room_types WHERE id = 1');
  CALL sp_test_expect('uq_rooms_property_number', 1062,
    'INSERT INTO rooms (room_type_id, property_id, room_number) SELECT room_type_id, property_id, room_number FROM rooms WHERE id = 1');
  CALL sp_test_expect('uq_bookings_code', 1062,
    'INSERT INTO bookings (booking_code, user_id, room_type_id, check_in, check_out, total_amount, hold_expires_at) SELECT booking_code, 5, 1, ''2027-01-01'', ''2027-01-02'', 1, NOW() FROM bookings WHERE id = 1');
  CALL sp_test_expect('PK room_availability (one row per room-night)', 1062,
    'INSERT INTO room_availability (room_id, stay_date, price) VALUES (1, CURDATE(), 1)');
  CALL sp_test_expect('PK booking_nights (one room per booking-night)', 1062,
    'INSERT INTO booking_nights SELECT booking_id, room_id + 1, stay_date, price FROM booking_nights WHERE booking_id = 1 LIMIT 1');
  CALL sp_test_expect('uq_payments_tx_ref', 1062,
    'INSERT INTO payments (booking_id, amount, transaction_ref) SELECT booking_id, 1, transaction_ref FROM payments WHERE booking_id = 1');
  CALL sp_test_expect('uq_payments_one_settled (paid twice)', 1062,
    'INSERT INTO payments (booking_id, amount, status, transaction_ref, paid_at) VALUES (1, 1, ''SUCCEEDED'', ''T'', NOW())');
  CALL sp_test_expect('uq_payments_one_settled allows repeated FAILED', 0,
    'INSERT INTO payments (booking_id, amount, status) VALUES (1, 1, ''FAILED''), (1, 1, ''FAILED'')');
  CALL sp_test_expect('uq_reviews_booking', 1062,
    'INSERT INTO reviews (booking_id, rating) VALUES (1, 5)');
  CALL sp_test_expect('PK daily_property_stats', 1062,
    'INSERT INTO daily_property_stats (property_id, stat_date) SELECT property_id, stat_date FROM daily_property_stats LIMIT 1');
  CALL sp_test_expect('uq_outbox_aggregate_version', 1062,
    'INSERT INTO outbox_events VALUES (UUID(), ''booking'', 1, 999, ''T'', ''{}'', NOW(3)), (UUID(), ''booking'', 1, 999, ''T'', ''{}'', NOW(3))');
  CALL sp_test_expect('PK consumer_inbox (event processed once)', 1062,
    'INSERT INTO consumer_inbox (consumer_name, event_id) VALUES (''t'', ''e''), (''t'', ''e'')');

  CALL sp_test_expect('uq_bookings_user_idempotency', 1062,
    'INSERT INTO bookings (booking_code, idempotency_key, user_id, room_type_id, check_in, check_out, total_amount, hold_expires_at) VALUES (''T1'', ''k'', 5, 1, ''2027-01-01'', ''2027-01-02'', 1, NOW()), (''T2'', ''k'', 5, 1, ''2027-01-01'', ''2027-01-02'', 1, NOW())');
  CALL sp_test_expect('uq_bookings_user_idempotency (another guest may use it)', 0,
    'INSERT INTO bookings (booking_code, idempotency_key, user_id, room_type_id, check_in, check_out, total_amount, hold_expires_at) VALUES (''T1'', ''k'', 5, 1, ''2027-01-01'', ''2027-01-02'', 1, NOW()), (''T2'', ''k'', 6, 1, ''2027-01-01'', ''2027-01-02'', 1, NOW())');

  -- Foreign keys: child without parent ----------------------------------------
  CALL sp_test_expect('fk_properties_host', 1452,
    'INSERT INTO properties (host_id, name, city, address) VALUES (999999, ''T'', ''T'', ''T'')');
  CALL sp_test_expect('fk_rooms_room_type_property (type of another property)', 1452,
    'INSERT INTO rooms (room_type_id, property_id, room_number) SELECT 1, id, ''T'' FROM properties WHERE id <> (SELECT property_id FROM room_types WHERE id = 1) LIMIT 1');
  CALL sp_test_expect('fk_room_avail_booking', 1452,
    'UPDATE room_availability SET status = ''HELD'', booking_id = 999999 WHERE room_id = 4 AND stay_date = CURDATE() + INTERVAL 20 DAY');

  -- Foreign keys: ON DELETE behaviour -----------------------------------------
  CALL sp_test_expect('users RESTRICT (host owns a property)', 1451, 'DELETE FROM users WHERE id = 2');
  CALL sp_test_expect('users RESTRICT (guest has bookings)', 1451, 'DELETE FROM users WHERE id = 5');
  CALL sp_test_expect('amenities RESTRICT (in use)', 1451,
    'DELETE FROM amenities WHERE id = (SELECT amenity_id FROM property_amenities LIMIT 1)');
  CALL sp_test_expect('room_types RESTRICT (has rooms or bookings)', 1451, 'DELETE FROM room_types WHERE id = 1');
  CALL sp_test_expect('properties CASCADE is stopped by RESTRICT children', 1451, 'DELETE FROM properties WHERE id = 1');
  CALL sp_test_expect('bookings RESTRICT (nights, payments)', 1451, 'DELETE FROM bookings WHERE id = 1');
  CALL sp_test_expect('rooms RESTRICT (has booked nights)', 1451, 'DELETE FROM rooms WHERE id = 1');
END$$

DELIMITER ;

CALL sp_run_schema_tests();

SELECT test_no, rule_name, expected, actual,
       IF(expected = actual, 'PASS', 'FAIL') AS result, LEFT(detail, 90) AS detail
FROM tmp_schema_tests ORDER BY test_no;

SELECT COUNT(*) AS total, SUM(expected = actual) AS passed, SUM(expected <> actual) AS failed
FROM tmp_schema_tests;

-- Partition pruning: a one-month filter must read one partition, not all 19
EXPLAIN SELECT COUNT(*) FROM audit_logs
WHERE changed_at >= '2026-12-01' AND changed_at < '2027-01-01';

DROP PROCEDURE sp_test_expect;
DROP PROCEDURE sp_run_schema_tests;
DROP TEMPORARY TABLE tmp_schema_tests;
