-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/05_perf.sql
-- Author: Tran Cao Bao Thy
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Description:
--   Performance measurements for NFR3: each query before and after tuning, on
--   about 700,000 inventory rows.
--     1. Search for free rooms   no index -> 3-column index -> covering index
--     2. Booking pages           old view -> rewritten view (number 8 in the result:
--                                the same views when a query reads all bookings)
--     3. Expired holds           no index -> index
--     4. Audit log of one month  all partitions -> one partition
--     5. Whole search procedure  the same three index variants as number 1
--     6. Daily revenue report    base tables -> summary table
--     7. Cost of the indexes     disk space and time to make a booking
--
-- Usage: load the large dataset first (it replaces the database), then this file:
--     docker compose stop web worker connect
--     cat sql/01_schema.sql sql/02_seed.sql sql/05_perf_seed.sql \
--         sql/03_objects.sql sql/04_security.sql \
--       | docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!'
--     docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!' -t vinbnb < sql/05_perf.sql
--
-- How it measures: every query runs once to warm up the cache, then 7 times.
--   The result table shows the median, so one slow run does not matter.
--   rows_read is the sum of the Handler_read counters of MySQL for one run. It
--   does not depend on the speed of the computer.
--   Everything this file creates is removed at the end, except about 1,600
--   cancelled test bookings from number 7. Load the dataset again before a second
--   run: these bookings also add audit rows, which makes number 4 slower.
-- =============================================================================

USE vinbnb;

-- Must be about 700,000. If it is 12,285, the large dataset was not loaded.
SELECT COUNT(*) AS inventory_rows FROM room_availability;

DROP TEMPORARY TABLE IF EXISTS perf_runs;
CREATE TEMPORARY TABLE perf_runs (
  test_no INT, query_name VARCHAR(40), variant VARCHAR(40), rows_read BIGINT, ms DECIMAL(12, 3)
);

-- Rows read by this connection so far
DROP FUNCTION IF EXISTS fn_perf_rows_read;
CREATE FUNCTION fn_perf_rows_read() RETURNS BIGINT READS SQL DATA
  RETURN (SELECT SUM(VARIABLE_VALUE) FROM performance_schema.session_status
          WHERE VARIABLE_NAME LIKE 'Handler_read%');


DROP PROCEDURE IF EXISTS sp_perf_measure;
DELIMITER $$
CREATE PROCEDURE sp_perf_measure(
  IN p_no INT, IN p_query VARCHAR(40), IN p_variant VARCHAR(40), IN p_sql TEXT
)
BEGIN
  DECLARE v_run    INT DEFAULT 0;
  DECLARE v_start  DATETIME(6);
  DECLARE v_empty  BIGINT;
  DECLARE v_before BIGINT;
  DECLARE v_rows   BIGINT;

  -- Reading the counters also counts as reading, so measure that first
  SET v_before = fn_perf_rows_read();
  SET v_empty  = fn_perf_rows_read() - v_before;

  SET @perf_sql = p_sql;
  PREPARE perf_stmt FROM @perf_sql;
  SET v_before = fn_perf_rows_read();
  WHILE v_run <= 7 DO
    -- SYSDATE() gives the current time; NOW() would stay fixed inside a procedure
    SET v_start = SYSDATE(6);
    EXECUTE perf_stmt;
    IF v_run = 0 THEN   -- run 0 is the warm-up, used to count the rows
      SET v_rows = fn_perf_rows_read() - v_before - v_empty;
    ELSE
      INSERT INTO perf_runs
      VALUES (p_no, p_query, p_variant, v_rows, TIMESTAMPDIFF(MICROSECOND, v_start, SYSDATE(6)) / 1000);
    END IF;
    SET v_run = v_run + 1;
  END WHILE;
  DEALLOCATE PREPARE perf_stmt;
END$$
DELIMITER ;


-- =============================================================================
-- 1. SEARCH: rooms that are free on all 3 nights
--    The first step of sp_search_available_stays, copied out because EXPLAIN
--    cannot look inside CALL.
-- =============================================================================

-- The index as it was before tuning
CREATE INDEX idx_perf_old_search ON room_availability (stay_date, status, room_id);

-- {INDEX} is replaced by an index hint for each variant
SET @search = "
  SELECT r.id, SUM(ra.price) AS stay_total
  FROM rooms r
  JOIN room_availability ra {INDEX} ON ra.room_id = r.id
  WHERE ra.stay_date >= CURDATE() + INTERVAL 30 DAY
    AND ra.stay_date <  CURDATE() + INTERVAL 33 DAY
    AND (ra.status = 'OPEN'
         OR (ra.status = 'HELD' AND EXISTS (
               SELECT 1 FROM bookings b
               WHERE b.id = ra.booking_id AND b.status = 'PENDING_PAYMENT'
                 AND b.hold_expires_at IS NOT NULL AND b.hold_expires_at <= NOW())))
  GROUP BY r.id
  HAVING COUNT(*) = 3";
SET @no_index  = REPLACE(@search, '{INDEX}', 'IGNORE INDEX (idx_room_avail_date_status, idx_perf_old_search)');
SET @old_index = REPLACE(@search, '{INDEX}', 'FORCE INDEX (idx_perf_old_search)');
SET @new_index = REPLACE(@search, '{INDEX}', 'FORCE INDEX (idx_room_avail_date_status)');

SET @s = CONCAT('SELECT COUNT(*), SUM(stay_total) INTO @a, @b FROM (', @no_index, ') t');
CALL sp_perf_measure(1, 'Search free rooms', '1. no index', @s);
SET @s = CONCAT('SELECT COUNT(*), SUM(stay_total) INTO @a, @b FROM (', @old_index, ') t');
CALL sp_perf_measure(1, 'Search free rooms', '2. index on 3 columns', @s);
SET @s = CONCAT('SELECT COUNT(*), SUM(stay_total) INTO @a, @b FROM (', @new_index, ') t');
CALL sp_perf_measure(1, 'Search free rooms', '3. covering index', @s);

-- Plans. Look for: "Table scan" or "Index scan" -> "Index range scan"
-- -> "Covering index range scan" (the table itself is not read at all).
SET @s = CONCAT('EXPLAIN ANALYZE ', @no_index);  PREPARE q FROM @s; EXECUTE q\G
SET @s = CONCAT('EXPLAIN ANALYZE ', @old_index); PREPARE q FROM @s; EXECUTE q\G
SET @s = CONCAT('EXPLAIN ANALYZE ', @new_index); PREPARE q FROM @s; EXECUTE q\G
DEALLOCATE PREPARE q;


-- =============================================================================
-- 5. WHOLE SEARCH PROCEDURE: what a guest really waits for
--    Number 1 measures only the step that finds the free rooms. The procedure
--    also reads ratings, joins the hotel and sorts, so it gains less.
--    An INVISIBLE index still exists, but the optimizer cannot use it.
-- =============================================================================
SET @call = "CALL sp_search_available_stays('Da Nang', CURDATE() + INTERVAL 30 DAY,
             CURDATE() + INTERVAL 33 DAY, 2, NULL, NULL, 'price_asc', 1, 0)";

ALTER TABLE room_availability ALTER INDEX idx_room_avail_date_status INVISIBLE;
CALL sp_perf_measure(5, 'Whole search procedure', '2. index on 3 columns', @call);
DROP INDEX idx_perf_old_search ON room_availability;
CALL sp_perf_measure(5, 'Whole search procedure', '1. no index', @call);
ALTER TABLE room_availability ALTER INDEX idx_room_avail_date_status VISIBLE;
CALL sp_perf_measure(5, 'Whole search procedure', '3. covering index', @call);
-- LIKE '%Da Nang%' cannot use an index. Without it the time is about the same.
CALL sp_perf_measure(5, 'Whole search procedure', '4. covering index, any city', REPLACE(@call, "'Da Nang'", 'NULL'));


-- =============================================================================
-- 2. BOOKING PAGES: v_booking_detail
--    Old view: grouped booking_nights and payments of ALL bookings, then
--    filtered. New view (03_objects.sql): looks them up per returned booking.
-- =============================================================================

CREATE OR REPLACE VIEW v_perf_old_booking_detail AS
SELECT
  b.id              AS booking_id,
  b.booking_code,
  b.status          AS booking_status,
  b.user_id         AS guest_id,
  u.full_name       AS guest_name,
  u.email           AS guest_email,
  p.id              AS property_id,
  p.name            AS property_name,
  p.city,
  p.host_id,
  rt.id             AS room_type_id,
  rt.name           AS room_type_name,
  COALESCE(bn_agg.room_numbers, '') AS room_numbers,
  b.check_in,
  b.check_out,
  b.night_count,
  b.guest_count,
  b.total_amount,
  b.hold_expires_at,
  b.confirmed_at,
  b.cancelled_at,
  b.cancellation_reason,
  COALESCE(pay_agg.latest_payment_status, 'UNPAID') AS payment_status,
  COALESCE(pay_agg.total_paid, 0.00)                AS total_paid,
  rv.rating         AS review_rating,
  b.created_at
FROM bookings b
JOIN users      u  ON u.id  = b.user_id
JOIN room_types rt ON rt.id = b.room_type_id
JOIN properties p  ON p.id  = rt.property_id
LEFT JOIN (
  SELECT
    bn.booking_id,
    GROUP_CONCAT(DISTINCT r.room_number ORDER BY r.room_number SEPARATOR ', ') AS room_numbers
  FROM booking_nights bn
  JOIN rooms r ON r.id = bn.room_id
  GROUP BY bn.booking_id
) bn_agg ON bn_agg.booking_id = b.id
LEFT JOIN (
  SELECT
    p1.booking_id,
    SUBSTRING_INDEX(GROUP_CONCAT(p1.status ORDER BY p1.id DESC), ',', 1) AS latest_payment_status,
    SUM(CASE WHEN p1.status = 'SUCCEEDED' THEN p1.amount ELSE 0 END)     AS total_paid
  FROM payments p1
  GROUP BY p1.booking_id
) pay_agg ON pay_agg.booking_id = b.id
LEFT JOIN reviews rv ON rv.booking_id = b.id;

-- 0 rows different in both directions = the new view returns the same data
SELECT
  (SELECT COUNT(*) FROM (SELECT * FROM v_perf_old_booking_detail EXCEPT SELECT * FROM v_booking_detail) x) AS only_in_old,
  (SELECT COUNT(*) FROM (SELECT * FROM v_booking_detail EXCEPT SELECT * FROM v_perf_old_booking_detail) x) AS only_in_new;

SET @list = "SELECT COUNT(*), MAX(CONCAT_WS('|', room_numbers, payment_status, total_paid)) INTO @a, @b
             FROM (SELECT * FROM {VIEW} WHERE guest_id = 1500 ORDER BY created_at DESC LIMIT 20) t";
SET @s = REPLACE(@list, '{VIEW}', 'v_perf_old_booking_detail');
CALL sp_perf_measure(2, 'Bookings of one guest', '1. old view', @s);
SET @s = REPLACE(@list, '{VIEW}', 'v_booking_detail');
CALL sp_perf_measure(2, 'Bookings of one guest', '2. new view', @s);

-- The other side: a query that needs ALL bookings
SET @all = "SELECT COUNT(*), MAX(CONCAT_WS('|', room_numbers, payment_status, total_paid)) INTO @a, @b FROM {VIEW}";
SET @s = REPLACE(@all, '{VIEW}', 'v_perf_old_booking_detail');
CALL sp_perf_measure(8, 'All bookings at once', '1. old view', @s);
SET @s = REPLACE(@all, '{VIEW}', 'v_booking_detail');
CALL sp_perf_measure(8, 'All bookings at once', '2. new view', @s);

EXPLAIN ANALYZE SELECT * FROM v_perf_old_booking_detail WHERE guest_id = 1500 ORDER BY created_at DESC LIMIT 20\G
EXPLAIN ANALYZE SELECT * FROM v_booking_detail          WHERE guest_id = 1500 ORDER BY created_at DESC LIMIT 20\G

DROP VIEW v_perf_old_booking_detail;


-- =============================================================================
-- 3. EXPIRED HOLDS: runs every minute (ev_expire_holds)
-- =============================================================================
CALL sp_perf_measure(3, 'Find expired holds', '1. no index',
  "SELECT COUNT(*) INTO @a FROM bookings IGNORE INDEX (idx_bookings_status_hold)
   WHERE status = 'PENDING_PAYMENT' AND hold_expires_at <= NOW()");
CALL sp_perf_measure(3, 'Find expired holds', '2. index (status, hold_expires_at)',
  "SELECT COUNT(*) INTO @a FROM bookings
   WHERE status = 'PENDING_PAYMENT' AND hold_expires_at <= NOW()");

EXPLAIN ANALYZE SELECT id FROM bookings IGNORE INDEX (idx_bookings_status_hold)
WHERE status = 'PENDING_PAYMENT' AND hold_expires_at <= NOW()\G
EXPLAIN ANALYZE SELECT id FROM bookings
WHERE status = 'PENDING_PAYMENT' AND hold_expires_at <= NOW()\G


-- =============================================================================
-- 4. AUDIT LOG OF ONE MONTH: partition pruning
--    Both queries ask for December 2026. A function around the column hides the
--    date from the optimizer, so all 19 partitions are read. A plain date range
--    reads one. Look at the "partitions" line of the plans.
-- =============================================================================
CALL sp_perf_measure(4, 'Audit log, one month', '1. function on column: 19 partitions',
  "SELECT COUNT(*) INTO @a FROM audit_logs WHERE YEAR(changed_at) = 2026 AND MONTH(changed_at) = 12");
CALL sp_perf_measure(4, 'Audit log, one month', '2. date range: 1 partition',
  "SELECT COUNT(*) INTO @a FROM audit_logs WHERE changed_at >= '2026-12-01' AND changed_at < '2027-01-01'");

EXPLAIN SELECT COUNT(*) FROM audit_logs
WHERE YEAR(changed_at) = 2026 AND MONTH(changed_at) = 12\G
EXPLAIN SELECT COUNT(*) FROM audit_logs
WHERE changed_at >= '2026-12-01' AND changed_at < '2027-01-01'\G


-- =============================================================================
-- 6. DAILY REVENUE REPORT: the last 90 days, one row per day
--    Without daily_property_stats the report has to count every sold night and
--    every room again. The summary table is filled by ev_refresh_daily_stats.
-- =============================================================================
CREATE OR REPLACE VIEW v_perf_report_base AS
SELECT inv.stay_date AS stat_date, COALESCE(sold.revenue, 0) AS revenue,
       COALESCE(sold.nights_sold, 0) AS nights_sold, inv.total_rooms
FROM (
  SELECT stay_date, COUNT(*) AS total_rooms
  FROM room_availability
  WHERE stay_date >= CURDATE() - INTERVAL 90 DAY AND stay_date < CURDATE()
  GROUP BY stay_date
) inv
LEFT JOIN (
  SELECT bn.stay_date, SUM(bn.price) AS revenue, COUNT(*) AS nights_sold
  FROM booking_nights bn
  JOIN bookings b ON b.id = bn.booking_id
  WHERE b.status IN ('CONFIRMED', 'COMPLETED')
    AND bn.stay_date >= CURDATE() - INTERVAL 90 DAY AND bn.stay_date < CURDATE()
  GROUP BY bn.stay_date
) sold ON sold.stay_date = inv.stay_date;

CREATE OR REPLACE VIEW v_perf_report_summary AS
SELECT stat_date, SUM(revenue) AS revenue, SUM(nights_sold) AS nights_sold, SUM(total_rooms) AS total_rooms
FROM daily_property_stats
WHERE stat_date >= CURDATE() - INTERVAL 90 DAY AND stat_date < CURDATE()
GROUP BY stat_date;

-- 90 days, 0 days different = both ways give the same report
SELECT COUNT(*) AS days_compared,
       SUM(b.revenue <> s.revenue OR b.nights_sold <> s.nights_sold OR b.total_rooms <> s.total_rooms) AS days_different
FROM v_perf_report_base b JOIN v_perf_report_summary s ON s.stat_date = b.stat_date;

SET @report = "SELECT COUNT(*), SUM(revenue), SUM(nights_sold), SUM(total_rooms) INTO @a, @b, @c, @d FROM {VIEW}";
SET @s = REPLACE(@report, '{VIEW}', 'v_perf_report_base');
CALL sp_perf_measure(6, 'Daily revenue, 90 days', '1. base tables', @s);
SET @s = REPLACE(@report, '{VIEW}', 'v_perf_report_summary');
CALL sp_perf_measure(6, 'Daily revenue, 90 days', '2. summary table', @s);

EXPLAIN ANALYZE SELECT * FROM v_perf_report_base\G
EXPLAIN ANALYZE SELECT * FROM v_perf_report_summary\G

DROP VIEW v_perf_report_base;
DROP VIEW v_perf_report_summary;


-- =============================================================================
-- 7. COST: indexes use space and make every INSERT and UPDATE slower
-- =============================================================================
ANALYZE TABLE room_availability, bookings;
SELECT table_name, index_name, ROUND(stat_value * @@innodb_page_size / 1048576, 1) AS size_mb
FROM mysql.innodb_index_stats
WHERE database_name = 'vinbnb' AND stat_name = 'size'
  AND table_name IN ('room_availability', 'bookings')
ORDER BY table_name, size_mb DESC;

-- Makes p_count bookings of 3 nights and cancels each one, so the rooms are free
-- again for the next run. A booking that finds no free room is skipped.
DROP PROCEDURE IF EXISTS sp_perf_book;
DELIMITER $$
CREATE PROCEDURE sp_perf_book(IN p_count INT)
BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE v_guest BIGINT UNSIGNED;
  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' SET @perf_skipped = @perf_skipped + 1;

  WHILE i < p_count DO
    SET v_guest = 1001 + i;
    SET @perf_id = NULL;
    CALL sp_create_booking(v_guest, 1001 + (i * 7) % 500,
                           CURDATE() + INTERVAL (10 + (i * 13) % 300) DAY,
                           CURDATE() + INTERVAL (13 + (i * 13) % 300) DAY,
                           1, NULL, @perf_id, @perf_code, @perf_total, @perf_replay);
    IF @perf_id IS NOT NULL THEN
      CALL sp_cancel_booking(@perf_id, v_guest, NULL);
    END IF;
    SET i = i + 1;
  END WHILE;
END$$
DELIMITER ;

SET @perf_skipped = 0;
CALL sp_perf_measure(7, '100 bookings made and cancelled', '2. with covering index', 'CALL sp_perf_book(100)');
DROP INDEX idx_room_avail_date_status ON room_availability;
CALL sp_perf_measure(7, '100 bookings made and cancelled', '1. without this index', 'CALL sp_perf_book(100)');
CREATE INDEX idx_room_avail_date_status
  ON room_availability (stay_date, status, room_id, price, booking_id);
SELECT @perf_skipped AS bookings_without_free_room;
DROP PROCEDURE sp_perf_book;


-- =============================================================================
-- RESULT: median of 7 runs. "times_faster" compares with the first variant;
-- below 1.0 means slower.
-- =============================================================================
WITH ranked AS (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY test_no, variant ORDER BY ms) AS rn
  FROM perf_runs
)
SELECT test_no, query_name, variant, rows_read, ms AS median_ms,
       ROUND(FIRST_VALUE(ms) OVER (PARTITION BY test_no ORDER BY variant) / ms, 1) AS times_faster
FROM ranked
WHERE rn = 4
ORDER BY test_no, variant;

DROP TEMPORARY TABLE perf_runs;
DROP PROCEDURE sp_perf_measure;
DROP FUNCTION fn_perf_rows_read;
