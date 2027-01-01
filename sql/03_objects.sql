-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/03_objects.sql
-- Author: Nguyen Tan Phuc (Part 2 — MySQL Objects & Reporting Views)
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Description:
--   Implements all in-database business logic for Vinbnb:
--     1. Stored Functions   (2): fn_occupancy_rate, fn_is_stay_available
--     2. Stored Procedures (21): booking, payment, cancellation, hold expiry,
--                                stay completion, room/inventory/pricing mgmt,
--                                daily stats refresh, search, CRUD, reviews
--     3. Triggers          (15): booking status machine, audit logs (incl. DELETE),
--                                review eligibility, transactional outbox (CDC)
--     4. Views             (10): catalog, booking detail, daily/monthly/annual
--                                revenue (LAG, RANK, SUM OVER, 7d moving avg),
--                                occupancy & ADR, cancellation rate, top
--                                properties, audit summary
--     5. Scheduled Events   (4): ev_expire_holds, ev_extend_availability,
--                                ev_complete_stays, ev_refresh_daily_stats
--
-- Notes:
--   - Ensure `event_scheduler = ON` in MySQL config (default ON in MySQL 8.4).
--   - All stored functions declare READS SQL DATA for binary-log/CDC safety.
--   - Applications/procedures set `@current_user_id` before DML so audit
--     triggers record the actor; direct SQL changes still log with NULL actor.
-- =============================================================================

USE vinbnb;

-- Clean drop of existing objects for idempotent re-runs
DROP EVENT IF EXISTS ev_refresh_daily_stats;
DROP EVENT IF EXISTS ev_complete_stays;
DROP EVENT IF EXISTS ev_extend_availability;
DROP EVENT IF EXISTS ev_expire_holds;

DROP VIEW IF EXISTS v_audit_summary;
DROP VIEW IF EXISTS v_report_top_properties;
DROP VIEW IF EXISTS v_report_cancellation_rate;
DROP VIEW IF EXISTS v_report_occupancy_adr;
DROP VIEW IF EXISTS v_report_annual_revenue;
DROP VIEW IF EXISTS v_report_monthly_revenue;
DROP VIEW IF EXISTS v_report_daily_property_revenue;
DROP VIEW IF EXISTS v_report_daily_revenue;
DROP VIEW IF EXISTS v_booking_detail;
DROP VIEW IF EXISTS v_property_catalog;

DROP TRIGGER IF EXISTS trg_reviews_before_insert;
DROP TRIGGER IF EXISTS trg_users_after_delete;
DROP TRIGGER IF EXISTS trg_users_after_update;
DROP TRIGGER IF EXISTS trg_room_types_after_delete;
DROP TRIGGER IF EXISTS trg_room_types_after_update;
DROP TRIGGER IF EXISTS trg_payments_after_delete;
DROP TRIGGER IF EXISTS trg_payments_after_update;
DROP TRIGGER IF EXISTS trg_payments_before_update;
DROP TRIGGER IF EXISTS trg_payments_after_insert;
DROP TRIGGER IF EXISTS trg_payments_before_insert;
DROP TRIGGER IF EXISTS trg_bookings_after_delete;
DROP TRIGGER IF EXISTS trg_bookings_after_update;
DROP TRIGGER IF EXISTS trg_bookings_before_update;
DROP TRIGGER IF EXISTS trg_bookings_after_insert;
DROP TRIGGER IF EXISTS trg_bookings_before_insert;

DROP PROCEDURE IF EXISTS sp_delete_amenity;
DROP PROCEDURE IF EXISTS sp_upsert_amenity;
DROP PROCEDURE IF EXISTS sp_delete_room;
DROP PROCEDURE IF EXISTS sp_update_room;
DROP PROCEDURE IF EXISTS sp_delete_room_type;
DROP PROCEDURE IF EXISTS sp_submit_review;
DROP PROCEDURE IF EXISTS sp_set_property_amenity;
DROP PROCEDURE IF EXISTS sp_upsert_room_type;
DROP PROCEDURE IF EXISTS sp_delete_property;
DROP PROCEDURE IF EXISTS sp_upsert_property;
DROP PROCEDURE IF EXISTS sp_search_available_stays;
DROP PROCEDURE IF EXISTS sp_refresh_daily_stats;
DROP PROCEDURE IF EXISTS sp_extend_availability;
DROP PROCEDURE IF EXISTS sp_set_room_closed;
DROP PROCEDURE IF EXISTS sp_set_nightly_price;
DROP PROCEDURE IF EXISTS sp_add_room;
DROP PROCEDURE IF EXISTS sp_complete_stays;
DROP PROCEDURE IF EXISTS sp_expire_holds;
DROP PROCEDURE IF EXISTS sp_cancel_booking;
DROP PROCEDURE IF EXISTS sp_confirm_payment;
DROP PROCEDURE IF EXISTS sp_create_booking;

DROP FUNCTION IF EXISTS fn_is_stay_available;
DROP FUNCTION IF EXISTS fn_occupancy_rate;

DELIMITER $$

-- =============================================================================
-- SECTION 1: STORED FUNCTIONS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- fn_occupancy_rate
--   Calculates property occupancy percentage across [p_start_date, p_end_date]
--   inclusive: (BOOKED room-nights / non-CLOSED sellable room-nights) * 100.
-- -----------------------------------------------------------------------------
CREATE FUNCTION fn_occupancy_rate(
  p_property_id BIGINT UNSIGNED,
  p_start_date  DATE,
  p_end_date    DATE
)
RETURNS DECIMAL(5, 2)
READS SQL DATA
BEGIN
  DECLARE v_sellable_nights BIGINT DEFAULT 0;
  DECLARE v_booked_nights   BIGINT DEFAULT 0;

  IF p_property_id IS NULL OR p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date THEN
    RETURN 0.00;
  END IF;

  SELECT
    COALESCE(SUM(CASE WHEN ra.status <> 'CLOSED' THEN 1 ELSE 0 END), 0),
    COALESCE(SUM(CASE WHEN ra.status = 'BOOKED'  THEN 1 ELSE 0 END), 0)
  INTO v_sellable_nights, v_booked_nights
  FROM room_availability ra
  JOIN rooms r ON r.id = ra.room_id
  WHERE r.property_id = p_property_id
    AND ra.stay_date BETWEEN p_start_date AND p_end_date;

  IF v_sellable_nights = 0 THEN
    RETURN 0.00;
  END IF;

  RETURN LEAST(100.00, ROUND((v_booked_nights / v_sellable_nights) * 100, 2));
END$$

-- -----------------------------------------------------------------------------
-- fn_is_stay_available
--   Returns 1 if at least one physical room of p_room_type_id (in an ACTIVE
--   property) is OPEN on EVERY night in [p_check_in, p_check_out); else 0.
-- -----------------------------------------------------------------------------
CREATE FUNCTION fn_is_stay_available(
  p_room_type_id BIGINT UNSIGNED,
  p_check_in     DATE,
  p_check_out    DATE
)
RETURNS TINYINT(1)
READS SQL DATA
BEGIN
  DECLARE v_nights    INT DEFAULT 0;
  DECLARE v_available TINYINT(1) DEFAULT 0;

  IF p_room_type_id IS NULL OR p_check_in IS NULL OR p_check_out IS NULL OR p_check_out <= p_check_in THEN
    RETURN 0;
  END IF;

  SET v_nights = DATEDIFF(p_check_out, p_check_in);

  SELECT EXISTS (
    SELECT 1
    FROM rooms r
    JOIN room_types rt ON rt.id = r.room_type_id
    JOIN properties p  ON p.id  = rt.property_id
    JOIN room_availability ra ON ra.room_id = r.id
    WHERE r.room_type_id = p_room_type_id
      AND p.status = 'ACTIVE'
      AND ra.stay_date >= p_check_in
      AND ra.stay_date <  p_check_out
      AND (
        ra.status = 'OPEN'
        OR (
          ra.status = 'HELD'
          AND EXISTS (
            SELECT 1
            FROM bookings b
            WHERE b.id = ra.booking_id
              AND b.status = 'PENDING_PAYMENT'
              AND b.hold_expires_at IS NOT NULL
              AND b.hold_expires_at <= NOW()
          )
        )
      )
    GROUP BY r.id
    HAVING COUNT(*) = v_nights
  ) INTO v_available;

  RETURN v_available;
END$$


-- =============================================================================
-- SECTION 2: CORE TRANSACTIONAL & INVENTORY STORED PROCEDURES
-- =============================================================================

-- -----------------------------------------------------------------------------
-- sp_create_booking (FR4, NFR1)
--   Atomically reserves one physical room for all nights in [p_check_in, p_check_out)
--   with a 15-minute HELD lock.
--   Concurrency guarantee:
--     - Locks the single `room_types` row by PK before reclaiming expired holds
--       or scanning rooms, so competing bookings for the same room type
--       serialize without InnoDB lock-order/gap-lock deadlocks while other room
--       types remain fully parallel.
--     - Iterates physical rooms in deterministic r.id ASC order and locks each
--       candidate room's stay dates via `SELECT ... FOR UPDATE` on the clustered
--       PK (room_id, stay_date).
--     - Conditionally updates `WHERE status = 'OPEN'` and verifies ROW_COUNT().
--     - Writes immutable nightly prices into `booking_nights`.
--   Idempotency guarantee:
--     - Locks the guest's `users` row first, so two requests of one guest run
--       one after the other. The second one finds the key and returns the first
--       booking (p_is_replay = 1) instead of creating another.
--     - The same key with different booking details is rejected.
--     - p_idempotency_key may be NULL for SQL scripts; the web app always sends it.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_create_booking(
  IN  p_user_id      BIGINT UNSIGNED,
  IN  p_room_type_id BIGINT UNSIGNED,
  IN  p_check_in     DATE,
  IN  p_check_out    DATE,
  IN  p_guest_count  INT UNSIGNED,
  IN  p_idempotency_key VARCHAR(64) CHARACTER SET ascii COLLATE ascii_bin,
  OUT p_booking_id   BIGINT UNSIGNED,
  OUT p_booking_code VARCHAR(32),
  OUT p_total_amount DECIMAL(15, 2),
  OUT p_is_replay    TINYINT(1)
)
proc: BEGIN
  DECLARE v_nights            INT DEFAULT 0;
  DECLARE v_user_status       VARCHAR(20);
  DECLARE v_capacity          INT UNSIGNED;
  DECLARE v_property_id       BIGINT UNSIGNED;
  DECLARE v_property_status   VARCHAR(20);
  DECLARE v_candidate_room_id BIGINT UNSIGNED;
  DECLARE v_assigned_room_id  BIGINT UNSIGNED DEFAULT NULL;
  DECLARE v_open_nights        INT DEFAULT 0;
  DECLARE v_room_total         DECIMAL(15, 2) DEFAULT 0.00;
  DECLARE v_done               TINYINT(1) DEFAULT 0;
  DECLARE v_same_request       TINYINT(1);
  DECLARE v_expired_booking_id BIGINT UNSIGNED;
  DECLARE v_reclaimable        INT DEFAULT 0;

  -- Non-locking scan avoids InnoDB gap/next-key locks on bookings that would
  -- otherwise deadlock with concurrent INSERT INTO bookings under high load.
  DECLARE cur_expired_holds CURSOR FOR
    SELECT b.id
    FROM bookings b
    WHERE b.room_type_id = p_room_type_id
      AND b.status = 'PENDING_PAYMENT'
      AND b.hold_expires_at IS NOT NULL
      AND b.hold_expires_at <= NOW()
      AND b.check_in  < p_check_out
      AND b.check_out > p_check_in
    ORDER BY b.id ASC;

  DECLARE cur_rooms CURSOR FOR
    SELECT r.id
    FROM rooms r
    WHERE r.room_type_id = p_room_type_id
    ORDER BY r.id ASC;

  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_booking_id   = NULL;
  SET p_booking_code = NULL;
  SET p_total_amount = NULL;
  SET p_is_replay    = 0;
  SET p_idempotency_key = NULLIF(TRIM(p_idempotency_key), '');

  START TRANSACTION;

  -- Verify active guest account. The lock also queues the guest's own requests.
  SELECT u.status INTO v_user_status
  FROM users u
  WHERE u.id = p_user_id
  FOR UPDATE;

  IF v_user_status IS NULL OR v_user_status <> 'ACTIVE' THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'USER_NOT_ACTIVE: Guest account does not exist or is not ACTIVE.';
  END IF;

  -- Has this request been processed before?
  IF p_idempotency_key IS NOT NULL THEN
    SELECT b.id, b.booking_code, b.total_amount,
           (b.room_type_id <=> p_room_type_id AND b.check_in <=> p_check_in
            AND b.check_out <=> p_check_out AND b.guest_count <=> p_guest_count)
    INTO p_booking_id, p_booking_code, p_total_amount, v_same_request
    FROM bookings b
    WHERE b.user_id = p_user_id
      AND b.idempotency_key = p_idempotency_key;

    IF v_same_request = 0 THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'IDEMPOTENCY_KEY_REUSED: This key belongs to a different booking request.';
    END IF;
  END IF;

  IF v_same_request = 1 THEN
    SET p_is_replay = 1;
    COMMIT;
    LEAVE proc;
  END IF;

  -- Basic input checks
  IF p_check_in IS NULL OR p_check_out IS NULL OR p_check_out <= p_check_in THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_DATES: check_out must be strictly after check_in.';
  END IF;

  IF p_check_in < CURDATE() THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_DATES: check_in cannot be in the past.';
  END IF;

  IF p_guest_count IS NULL OR p_guest_count = 0 THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_GUEST_COUNT: guest_count must be at least 1.';
  END IF;

  -- Lock the target room_type row by PK to serialize competing bookings for the
  -- same room type before reclaiming overdue holds or locking room_availability.
  SELECT rt.capacity, rt.property_id
  INTO v_capacity, v_property_id
  FROM room_types rt
  WHERE rt.id = p_room_type_id
  FOR UPDATE;

  IF v_capacity IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_TYPE_NOT_FOUND: Requested room type does not exist.';
  END IF;

  SELECT p.status
  INTO v_property_status
  FROM properties p
  WHERE p.id = v_property_id;

  IF v_property_status <> 'ACTIVE' THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'PROPERTY_INACTIVE: Property is not accepting bookings.';
  END IF;

  IF p_guest_count > v_capacity THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'CAPACITY_EXCEEDED: guest_count exceeds room type capacity.';
  END IF;

  SET v_nights = DATEDIFF(p_check_out, p_check_in);

  -- Reclaim any overdue holds overlapping this stay window inline so rooms are
  -- never stuck even if MySQL event_scheduler is disabled or slightly behind.
  SET @current_user_id = NULL;
  SET v_done = 0;
  OPEN cur_expired_holds;

  reclaim_loop: LOOP
    FETCH cur_expired_holds INTO v_expired_booking_id;
    IF v_done = 1 THEN
      LEAVE reclaim_loop;
    END IF;

    -- Point-lock only this overdue booking by PK (no gap lock on bookings)
    SELECT COUNT(*) INTO v_reclaimable
    FROM bookings b
    WHERE b.id = v_expired_booking_id
      AND b.status = 'PENDING_PAYMENT'
      AND b.hold_expires_at IS NOT NULL
      AND b.hold_expires_at <= NOW()
    FOR UPDATE SKIP LOCKED;

    IF v_reclaimable = 1 THEN
      UPDATE room_availability
      SET status     = 'OPEN',
          booking_id = NULL
      WHERE booking_id = v_expired_booking_id
        AND status     = 'HELD';

      UPDATE bookings
      SET status = 'EXPIRED'
      WHERE id     = v_expired_booking_id
        AND status = 'PENDING_PAYMENT';
    END IF;
  END LOOP;

  CLOSE cur_expired_holds;

  SET @current_user_id = p_user_id;

  -- Scan candidate rooms in ascending PK order and lock their night rows
  SET v_done = 0;
  OPEN cur_rooms;

  room_loop: LOOP
    FETCH cur_rooms INTO v_candidate_room_id;
    IF v_done = 1 THEN
      LEAVE room_loop;
    END IF;

    SELECT COUNT(*), COALESCE(SUM(ra.price), 0.00)
    INTO v_open_nights, v_room_total
    FROM room_availability ra
    WHERE ra.room_id = v_candidate_room_id
      AND ra.stay_date >= p_check_in
      AND ra.stay_date <  p_check_out
      AND ra.status = 'OPEN'
    FOR UPDATE;

    IF v_open_nights = v_nights THEN
      SET v_assigned_room_id = v_candidate_room_id;
      SET p_total_amount     = v_room_total;
      LEAVE room_loop;
    END IF;
  END LOOP;

  CLOSE cur_rooms;

  IF v_assigned_room_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_UNAVAILABLE: No physical room is open for all requested nights.';
  END IF;

  SET p_booking_code = CONCAT(
    'VNB-',
    DATE_FORMAT(NOW(), '%Y%m%d'),
    '-',
    UPPER(LEFT(REPLACE(UUID(), '-', ''), 8))
  );

  INSERT INTO bookings (
    booking_code, idempotency_key, user_id, room_type_id, check_in, check_out,
    guest_count, status, total_amount, hold_expires_at
  ) VALUES (
    p_booking_code, p_idempotency_key, p_user_id, p_room_type_id, p_check_in, p_check_out,
    p_guest_count, 'PENDING_PAYMENT', p_total_amount, DATE_ADD(NOW(), INTERVAL 15 MINUTE)
  );

  SET p_booking_id = LAST_INSERT_ID();

  -- Transition locked OPEN rows to HELD and double-check affected row count
  UPDATE room_availability
  SET status     = 'HELD',
      booking_id = p_booking_id
  WHERE room_id   = v_assigned_room_id
    AND stay_date >= p_check_in
    AND stay_date <  p_check_out
    AND status    = 'OPEN';

  IF ROW_COUNT() <> v_nights THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_UNAVAILABLE: Concurrent modification prevented holding all nights.';
  END IF;

  -- Write immutable nightly price snapshots
  INSERT INTO booking_nights (booking_id, room_id, stay_date, price)
  SELECT p_booking_id, ra.room_id, ra.stay_date, ra.price
  FROM room_availability ra
  WHERE ra.room_id    = v_assigned_room_id
    AND ra.stay_date >= p_check_in
    AND ra.stay_date <  p_check_out
    AND ra.booking_id = p_booking_id;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_confirm_payment (FR4, FR8)
--   Records a simulated payment and atomically promotes PENDING_PAYMENT -> CONFIRMED
--   and HELD room-nights -> BOOKED if the 15-minute hold has not expired.
--   Verifies p_actor_id is the booking owner or an ACTIVE ADMIN inside the DB.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_confirm_payment(
  IN  p_booking_id      BIGINT UNSIGNED,
  IN  p_actor_id        BIGINT UNSIGNED,
  IN  p_amount          DECIMAL(15, 2),
  IN  p_payment_method  VARCHAR(50),
  IN  p_transaction_ref VARCHAR(100),
  OUT p_payment_id      BIGINT UNSIGNED
)
BEGIN
  DECLARE v_user_id         BIGINT UNSIGNED;
  DECLARE v_actor_role      VARCHAR(20);
  DECLARE v_status          VARCHAR(20);
  DECLARE v_total_amount    DECIMAL(15, 2);
  DECLARE v_hold_expires_at DATETIME;
  DECLARE v_night_count     INT;
  DECLARE v_tx_ref          VARCHAR(100);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_payment_id = NULL;

  START TRANSACTION;

  SELECT b.user_id, b.status, b.total_amount, b.hold_expires_at, b.night_count
  INTO v_user_id, v_status, v_total_amount, v_hold_expires_at, v_night_count
  FROM bookings b
  WHERE b.id = p_booking_id
  FOR UPDATE;

  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'BOOKING_NOT_FOUND: Booking does not exist.';
  END IF;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_actor_id AND u.status = 'ACTIVE';

  IF v_actor_role IS NULL OR (p_actor_id <> v_user_id AND v_actor_role <> 'ADMIN') THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only the booking guest or an ADMIN may confirm payment.';
  END IF;

  SET @current_user_id = p_actor_id;

  IF v_status <> 'PENDING_PAYMENT' THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_BOOKING_STATUS: Booking is not in PENDING_PAYMENT state.';
  END IF;

  IF v_hold_expires_at IS NULL OR v_hold_expires_at <= NOW() THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'HOLD_EXPIRED: 15-minute payment hold has expired.';
  END IF;

  IF p_amount IS NULL OR p_amount <> v_total_amount THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'PAYMENT_AMOUNT_MISMATCH: Payment amount must equal booking total_amount.';
  END IF;

  SET v_tx_ref = COALESCE(
    NULLIF(TRIM(p_transaction_ref), ''),
    CONCAT('SIM-', DATE_FORMAT(NOW(), '%Y%m%d%H%i%s'), '-', UPPER(LEFT(REPLACE(UUID(), '-', ''), 8)))
  );

  INSERT INTO payments (
    booking_id, amount, status, payment_method, transaction_ref, paid_at
  ) VALUES (
    p_booking_id,
    p_amount,
    'SUCCEEDED',
    COALESCE(NULLIF(TRIM(p_payment_method), ''), 'SIMULATED'),
    v_tx_ref,
    NOW()
  );

  SET p_payment_id = LAST_INSERT_ID();

  UPDATE room_availability
  SET status = 'BOOKED'
  WHERE booking_id = p_booking_id
    AND status     = 'HELD';

  IF ROW_COUNT() <> v_night_count THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVENTORY_MISMATCH: Expected held nights were not found.';
  END IF;

  UPDATE bookings
  SET status          = 'CONFIRMED',
      confirmed_at    = NOW(),
      hold_expires_at = NULL
  WHERE id = p_booking_id;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_cancel_booking (FR4)
--   Cancels a PENDING_PAYMENT or CONFIRMED booking (disallowed on/after check-in
--   day for CONFIRMED bookings), releases inventory back to OPEN, and marks any
--   SUCCEEDED payment as REFUNDED.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_cancel_booking(
  IN p_booking_id BIGINT UNSIGNED,
  IN p_actor_id   BIGINT UNSIGNED,
  IN p_reason     VARCHAR(255)
)
BEGIN
  DECLARE v_owner_id   BIGINT UNSIGNED;
  DECLARE v_status     VARCHAR(20);
  DECLARE v_check_in   DATE;
  DECLARE v_actor_role VARCHAR(20);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;

  SELECT b.user_id, b.status, b.check_in
  INTO v_owner_id, v_status, v_check_in
  FROM bookings b
  WHERE b.id = p_booking_id
  FOR UPDATE;

  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'BOOKING_NOT_FOUND: Booking does not exist.';
  END IF;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_actor_id AND u.status = 'ACTIVE';

  IF v_actor_role IS NULL OR (p_actor_id <> v_owner_id AND v_actor_role <> 'ADMIN') THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only the booking guest or an ADMIN may cancel this booking.';
  END IF;

  IF v_status NOT IN ('PENDING_PAYMENT', 'CONFIRMED') THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_BOOKING_STATUS: Only PENDING_PAYMENT or CONFIRMED bookings can be cancelled.';
  END IF;

  IF v_status = 'CONFIRMED' AND CURDATE() >= v_check_in THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'CANCELLATION_DEADLINE_PASSED: Cannot cancel a confirmed booking on or after check-in day.';
  END IF;

  SET @current_user_id = p_actor_id;

  -- Release room-nights back to OPEN (must clear booking_id to satisfy CHECK constraint)
  UPDATE room_availability
  SET status     = 'OPEN',
      booking_id = NULL
  WHERE booking_id = p_booking_id
    AND status IN ('HELD', 'BOOKED');

  UPDATE bookings
  SET status              = 'CANCELLED',
      cancelled_at        = NOW(),
      cancellation_reason = COALESCE(NULLIF(TRIM(p_reason), ''), 'Cancelled by user'),
      hold_expires_at     = NULL
  WHERE id = p_booking_id;

  -- Refund any succeeded payment associated with this booking
  UPDATE payments
  SET status = 'REFUNDED'
  WHERE booking_id = p_booking_id
    AND status     = 'SUCCEEDED';

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_expire_holds (FR4)
--   Expires overdue PENDING_PAYMENT bookings whose hold_expires_at <= NOW() and
--   releases their HELD nights back to OPEN. Uses FOR UPDATE SKIP LOCKED so it
--   never blocks an in-flight payment confirmation.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_expire_holds(
  OUT p_expired_count INT
)
BEGIN
  DECLARE v_booking_id  BIGINT UNSIGNED;
  DECLARE v_reclaimable INT DEFAULT 0;
  DECLARE v_done        TINYINT(1) DEFAULT 0;

  DECLARE cur_expired CURSOR FOR
    SELECT b.id
    FROM bookings b
    WHERE b.status = 'PENDING_PAYMENT'
      AND b.hold_expires_at IS NOT NULL
      AND b.hold_expires_at <= NOW()
    ORDER BY b.id ASC;

  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_expired_count  = 0;
  SET @current_user_id = NULL;

  START TRANSACTION;

  OPEN cur_expired;

  expire_loop: LOOP
    FETCH cur_expired INTO v_booking_id;
    IF v_done = 1 THEN
      LEAVE expire_loop;
    END IF;

    SELECT COUNT(*) INTO v_reclaimable
    FROM bookings b
    WHERE b.id = v_booking_id
      AND b.status = 'PENDING_PAYMENT'
      AND b.hold_expires_at IS NOT NULL
      AND b.hold_expires_at <= NOW()
    FOR UPDATE SKIP LOCKED;

    IF v_reclaimable = 1 THEN
      UPDATE room_availability
      SET status     = 'OPEN',
          booking_id = NULL
      WHERE booking_id = v_booking_id
        AND status     = 'HELD';

      UPDATE bookings
      SET status = 'EXPIRED'
      WHERE id     = v_booking_id
        AND status = 'PENDING_PAYMENT';

      SET p_expired_count = p_expired_count + 1;
    END IF;
  END LOOP;

  CLOSE cur_expired;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_complete_stays (FR5 lifecycle support)
--   Promotes CONFIRMED bookings whose check_out <= CURDATE() to COMPLETED,
--   making guests eligible to submit reviews.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_complete_stays(
  OUT p_completed_count INT
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_completed_count = 0;
  SET @current_user_id  = NULL;

  START TRANSACTION;

  UPDATE bookings
  SET status = 'COMPLETED'
  WHERE status = 'CONFIRMED'
    AND check_out <= CURDATE();

  SET p_completed_count = ROW_COUNT();

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_add_room (FR3)
--   Adds a physical room under (p_room_type_id, p_property_id) and automatically
--   generates p_days (default 365) rows in room_availability starting today.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_add_room(
  IN  p_host_id      BIGINT UNSIGNED,
  IN  p_room_type_id BIGINT UNSIGNED,
  IN  p_property_id  BIGINT UNSIGNED,
  IN  p_room_number  VARCHAR(30),
  IN  p_days         INT,
  OUT p_room_id      BIGINT UNSIGNED
)
BEGIN
  DECLARE v_owner_id   BIGINT UNSIGNED;
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_base_price DECIMAL(15, 2);
  DECLARE v_days       INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_room_id = NULL;
  SET v_days    = IF(p_days IS NULL OR p_days <= 0, 365, LEAST(p_days, 730));

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  SELECT p.host_id INTO v_owner_id
  FROM properties p
  WHERE p.id = p_property_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'PROPERTY_NOT_FOUND: Property does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only add rooms to their own properties.';
  END IF;

  SELECT rt.base_price INTO v_base_price
  FROM room_types rt
  WHERE rt.id = p_room_type_id
    AND rt.property_id = p_property_id;

  IF v_base_price IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_TYPE_MISMATCH: Room type does not belong to the specified property.';
  END IF;

  SET @current_user_id = p_host_id;

  START TRANSACTION;

  INSERT INTO rooms (room_type_id, property_id, room_number)
  VALUES (p_room_type_id, p_property_id, TRIM(p_room_number));

  SET p_room_id = LAST_INSERT_ID();

  INSERT INTO room_availability (room_id, stay_date, price, status, booking_id)
  WITH RECURSIVE seq(n) AS (
    SELECT 0
    UNION ALL
    SELECT n + 1 FROM seq WHERE n < v_days - 1
  )
  SELECT p_room_id, DATE_ADD(CURDATE(), INTERVAL n DAY), v_base_price, 'OPEN', NULL
  FROM seq;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_set_nightly_price (FR3, FR7)
--   Overrides nightly prices across [p_start_date, p_end_date] for OPEN/CLOSED
--   nights of a room type without altering HELD/BOOKED nights or past snapshots.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_set_nightly_price(
  IN p_host_id      BIGINT UNSIGNED,
  IN p_room_type_id BIGINT UNSIGNED,
  IN p_start_date   DATE,
  IN p_end_date     DATE,
  IN p_new_price    DECIMAL(15, 2)
)
BEGIN
  DECLARE v_owner_id            BIGINT UNSIGNED;
  DECLARE v_actor_role          VARCHAR(20);
  DECLARE v_affected            INT DEFAULT 0;
  DECLARE v_old_row_count       INT DEFAULT 0;
  DECLARE v_old_min_price       DECIMAL(15, 2);
  DECLARE v_old_max_price       DECIMAL(15, 2);
  DECLARE v_old_distinct_prices TEXT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_DATE_RANGE: end_date must be >= start_date.';
  END IF;

  IF p_new_price IS NULL OR p_new_price < 0 THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_PRICE: price must be non-negative.';
  END IF;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  SELECT p.host_id INTO v_owner_id
  FROM room_types rt
  JOIN properties p ON p.id = rt.property_id
  WHERE rt.id = p_room_type_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_TYPE_NOT_FOUND: Room type does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only set prices for their own properties.';
  END IF;

  SET @current_user_id = p_host_id;

  START TRANSACTION;

  -- Snapshot previous nightly prices before updating so audit_logs records old_data
  SELECT
    COUNT(*),
    MIN(ra.price),
    MAX(ra.price),
    GROUP_CONCAT(DISTINCT ra.price ORDER BY ra.price SEPARATOR ',')
  INTO v_old_row_count, v_old_min_price, v_old_max_price, v_old_distinct_prices
  FROM room_availability ra
  JOIN rooms r ON r.id = ra.room_id
  WHERE r.room_type_id = p_room_type_id
    AND ra.stay_date BETWEEN p_start_date AND p_end_date
    AND ra.status IN ('OPEN', 'CLOSED')
  FOR UPDATE;

  UPDATE room_availability ra
  JOIN rooms r ON r.id = ra.room_id
  SET ra.price = p_new_price
  WHERE r.room_type_id = p_room_type_id
    AND ra.stay_date BETWEEN p_start_date AND p_end_date
    AND ra.status IN ('OPEN', 'CLOSED');

  SET v_affected = ROW_COUNT();

  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'room_availability',
    p_room_type_id,
    'UPDATE',
    JSON_OBJECT(
      'room_type_id',    p_room_type_id,
      'start_date',      p_start_date,
      'end_date',        p_end_date,
      'min_old_price',   v_old_min_price,
      'max_old_price',   v_old_max_price,
      'distinct_prices', v_old_distinct_prices,
      'matching_rows',   v_old_row_count
    ),
    JSON_OBJECT(
      'room_type_id', p_room_type_id,
      'start_date',   p_start_date,
      'end_date',     p_end_date,
      'new_price',    p_new_price,
      'rows_updated', v_affected
    ),
    p_host_id
  );

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_set_room_closed (FR3)
--   Closes (p_close_flag = 1) or reopens (p_close_flag = 0) a physical room for
--   maintenance across [p_start_date, p_end_date]. Rejects if HELD/BOOKED.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_set_room_closed(
  IN p_host_id    BIGINT UNSIGNED,
  IN p_room_id    BIGINT UNSIGNED,
  IN p_start_date DATE,
  IN p_end_date   DATE,
  IN p_close_flag TINYINT(1)
)
BEGIN
  DECLARE v_owner_id   BIGINT UNSIGNED;
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_conflicts  INT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_DATE_RANGE: end_date must be >= start_date.';
  END IF;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  SELECT p.host_id INTO v_owner_id
  FROM rooms r
  JOIN properties p ON p.id = r.property_id
  WHERE r.id = p_room_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_NOT_FOUND: Room does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only manage rooms in their own properties.';
  END IF;

  SET @current_user_id = p_host_id;

  START TRANSACTION;

  IF p_close_flag = 1 THEN
    SELECT COUNT(*) INTO v_conflicts
    FROM room_availability
    WHERE room_id = p_room_id
      AND stay_date BETWEEN p_start_date AND p_end_date
      AND status IN ('HELD', 'BOOKED')
    FOR UPDATE;

    IF v_conflicts > 0 THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ROOM_HAS_ACTIVE_BOOKING: Cannot close dates that are HELD or BOOKED.';
    END IF;

    UPDATE room_availability
    SET status = 'CLOSED'
    WHERE room_id = p_room_id
      AND stay_date BETWEEN p_start_date AND p_end_date
      AND status = 'OPEN';
  ELSE
    UPDATE room_availability
    SET status = 'OPEN'
    WHERE room_id = p_room_id
      AND stay_date BETWEEN p_start_date AND p_end_date
      AND status = 'CLOSED';
  END IF;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_extend_availability (FR3)
--   Ensures every physical room has inventory rows through CURDATE() + p_window_days - 1.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_extend_availability(
  IN p_window_days INT
)
BEGIN
  DECLARE v_days INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_days = IF(p_window_days IS NULL OR p_window_days <= 0, 365, LEAST(p_window_days, 730));

  START TRANSACTION;

  INSERT IGNORE INTO room_availability (room_id, stay_date, price, status, booking_id)
  WITH RECURSIVE seq(n) AS (
    SELECT 0
    UNION ALL
    SELECT n + 1 FROM seq WHERE n < v_days - 1
  )
  SELECT
    r.id,
    DATE_ADD(CURDATE(), INTERVAL seq.n DAY),
    rt.base_price,
    'OPEN',
    NULL
  FROM rooms r
  JOIN room_types rt ON rt.id = r.room_type_id
  CROSS JOIN seq;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_refresh_daily_stats (FR6)
--   Recomputes and upserts pre-aggregated metrics in `daily_property_stats`
--   for every property across [p_start_date, p_end_date] inclusive.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_refresh_daily_stats(
  IN p_start_date DATE,
  IN p_end_date   DATE
)
BEGIN
  DECLARE v_span INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_DATE_RANGE: end_date must be >= start_date.';
  END IF;

  SET v_span = DATEDIFF(p_end_date, p_start_date);
  IF v_span > 730 THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'DATE_RANGE_TOO_LARGE: Maximum refresh span is 730 days.';
  END IF;

  -- Read without locks, so that the refresh never blocks a booking
  SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
  START TRANSACTION;

  INSERT INTO daily_property_stats (
    property_id, stat_date, revenue, nights_sold, total_rooms, occupancy_rate, cancelled_bookings
  )
  WITH RECURSIVE date_series(stat_date) AS (
    SELECT p_start_date
    UNION ALL
    SELECT DATE_ADD(stat_date, INTERVAL 1 DAY)
    FROM date_series
    WHERE stat_date < p_end_date
  ),
  sold_stats AS (
    SELECT
      r.property_id,
      bn.stay_date AS stat_date,
      SUM(bn.price) AS revenue,
      COUNT(*)      AS nights_sold
    FROM booking_nights bn
    JOIN bookings b ON b.id = bn.booking_id
    JOIN rooms    r ON r.id = bn.room_id
    WHERE b.status IN ('CONFIRMED', 'COMPLETED')
      AND bn.stay_date BETWEEN p_start_date AND p_end_date
    GROUP BY r.property_id, bn.stay_date
  ),
  inv_stats AS (
    SELECT
      r.property_id,
      ra.stay_date AS stat_date,
      COUNT(*) AS total_rooms,
      SUM(CASE WHEN ra.status <> 'CLOSED' THEN 1 ELSE 0 END) AS sellable_rooms
    FROM room_availability ra
    JOIN rooms r ON r.id = ra.room_id
    WHERE ra.stay_date BETWEEN p_start_date AND p_end_date
    GROUP BY r.property_id, ra.stay_date
  ),
  cancel_stats AS (
    SELECT
      rt.property_id,
      DATE(b.cancelled_at) AS stat_date,
      COUNT(*) AS cancelled_bookings
    FROM bookings b
    JOIN room_types rt ON rt.id = b.room_type_id
    WHERE b.status = 'CANCELLED'
      AND b.cancelled_at IS NOT NULL
      AND DATE(b.cancelled_at) BETWEEN p_start_date AND p_end_date
    GROUP BY rt.property_id, DATE(b.cancelled_at)
  ),
  fallback_rooms AS (
    SELECT property_id, COUNT(*) AS room_count
    FROM rooms
    GROUP BY property_id
  ),
  computed AS (
    SELECT
      p.id AS property_id,
      ds.stat_date,
      COALESCE(ss.revenue, 0.00) AS revenue,
      COALESCE(ss.nights_sold, 0) AS nights_sold,
      COALESCE(inv.total_rooms, fr.room_count, 0) AS total_rooms,
      CASE
        WHEN COALESCE(inv.sellable_rooms, fr.room_count, 0) > 0
          THEN LEAST(
            100.00,
            ROUND((COALESCE(ss.nights_sold, 0) / COALESCE(inv.sellable_rooms, fr.room_count)) * 100, 2)
          )
        ELSE 0.00
      END AS occupancy_rate,
      COALESCE(cs.cancelled_bookings, 0) AS cancelled_bookings
    FROM properties p
    CROSS JOIN date_series ds
    LEFT JOIN sold_stats     ss  ON ss.property_id  = p.id AND ss.stat_date  = ds.stat_date
    LEFT JOIN inv_stats      inv ON inv.property_id = p.id AND inv.stat_date = ds.stat_date
    LEFT JOIN cancel_stats   cs  ON cs.property_id  = p.id AND cs.stat_date  = ds.stat_date
    LEFT JOIN fallback_rooms fr  ON fr.property_id  = p.id
  )
  SELECT
    property_id,
    stat_date,
    revenue,
    nights_sold,
    total_rooms,
    occupancy_rate,
    cancelled_bookings
  FROM computed AS new_vals
  ON DUPLICATE KEY UPDATE
    revenue            = new_vals.revenue,
    nights_sold        = new_vals.nights_sold,
    total_rooms        = new_vals.total_rooms,
    occupancy_rate     = new_vals.occupancy_rate,
    cancelled_bookings = new_vals.cancelled_bookings;

  COMMIT;
END$$


-- =============================================================================
-- SECTION 3: SEARCH, CATALOG CRUD & REVIEW STORED PROCEDURES
-- =============================================================================

-- -----------------------------------------------------------------------------
-- sp_search_available_stays (FR2, FR4)
--   Searches bookable room types by city, dates, guest count, and nightly price
--   range, with sorting (`price_asc`, `price_desc`, `rating_desc`, `name_asc`)
--   and pagination.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_search_available_stays(
  IN p_city      VARCHAR(100),
  IN p_check_in  DATE,
  IN p_check_out DATE,
  IN p_guests    INT UNSIGNED,
  IN p_min_price DECIMAL(15, 2),
  IN p_max_price DECIMAL(15, 2),
  IN p_sort_by   VARCHAR(20),
  IN p_limit     INT,
  IN p_offset    INT
)
BEGIN
  DECLARE v_nights INT;
  DECLARE v_limit  INT;
  DECLARE v_offset INT;
  DECLARE v_guests INT UNSIGNED;
  DECLARE v_sort   VARCHAR(20);

  IF p_check_in IS NULL OR p_check_out IS NULL OR p_check_out <= p_check_in THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_DATES: check_out must be strictly after check_in.';
  END IF;

  IF p_check_in < CURDATE() THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_DATES: check_in cannot be in the past.';
  END IF;

  SET v_nights = DATEDIFF(p_check_out, p_check_in);
  SET v_guests = COALESCE(NULLIF(p_guests, 0), 1);
  SET v_limit  = IF(p_limit  IS NULL OR p_limit  <= 0, 20, LEAST(p_limit, 100));
  SET v_offset = IF(p_offset IS NULL OR p_offset <  0, 0,  p_offset);
  SET v_sort   = COALESCE(NULLIF(LOWER(TRIM(p_sort_by)), ''), 'price_asc');

  WITH open_rooms AS (
    SELECT
      r.id AS room_id,
      r.room_type_id,
      SUM(ra.price) AS stay_total
    FROM rooms r
    JOIN room_availability ra ON ra.room_id = r.id
    WHERE ra.stay_date >= p_check_in
      AND ra.stay_date <  p_check_out
      AND (
        ra.status = 'OPEN'
        OR (
          ra.status = 'HELD'
          AND EXISTS (
            SELECT 1
            FROM bookings b
            WHERE b.id = ra.booking_id
              AND b.status = 'PENDING_PAYMENT'
              AND b.hold_expires_at IS NOT NULL
              AND b.hold_expires_at <= NOW()
          )
        )
      )
    GROUP BY r.id, r.room_type_id
    HAVING COUNT(*) = v_nights
  ),
  rt_availability AS (
    SELECT
      room_type_id,
      COUNT(*) AS available_rooms,
      MIN(stay_total) AS min_stay_total,
      ROUND(MIN(stay_total) / v_nights, 2) AS avg_nightly_price
    FROM open_rooms
    GROUP BY room_type_id
  ),
  prop_ratings AS (
    SELECT
      rt.property_id,
      ROUND(AVG(rv.rating), 2) AS avg_rating,
      COUNT(rv.id) AS review_count
    FROM reviews rv
    JOIN bookings   b  ON b.id  = rv.booking_id
    JOIN room_types rt ON rt.id = b.room_type_id
    GROUP BY rt.property_id
  )
  SELECT
    p.id   AS property_id,
    p.name AS property_name,
    p.city,
    p.address,
    rt.id   AS room_type_id,
    rt.name AS room_type_name,
    rt.capacity,
    rta.available_rooms,
    v_nights AS night_count,
    rta.min_stay_total,
    rta.avg_nightly_price,
    COALESCE(pr.avg_rating, 0.00) AS avg_rating,
    COALESCE(pr.review_count, 0)  AS review_count
  FROM rt_availability rta
  JOIN room_types rt ON rt.id = rta.room_type_id
  JOIN properties p  ON p.id  = rt.property_id
  LEFT JOIN prop_ratings pr ON pr.property_id = p.id
  WHERE p.status = 'ACTIVE'
    AND rt.capacity >= v_guests
    AND (p_city IS NULL OR TRIM(p_city) = '' OR p.city LIKE CONCAT('%', TRIM(p_city), '%'))
    AND (p_min_price IS NULL OR rta.avg_nightly_price >= p_min_price)
    AND (p_max_price IS NULL OR rta.avg_nightly_price <= p_max_price)
  ORDER BY
    CASE WHEN v_sort = 'price_asc'   THEN rta.avg_nightly_price END ASC,
    CASE WHEN v_sort = 'price_desc'  THEN rta.avg_nightly_price END DESC,
    CASE WHEN v_sort = 'rating_desc' THEN COALESCE(pr.avg_rating, 0) END DESC,
    CASE WHEN v_sort = 'name_asc'    THEN p.name END ASC,
    p.id ASC,
    rt.id ASC
  LIMIT v_limit OFFSET v_offset;
END$$

-- -----------------------------------------------------------------------------
-- sp_upsert_property (FR1, FR2)
--   Creates (p_property_id IS NULL) or updates a property with ownership check.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_upsert_property(
  IN  p_property_id     BIGINT UNSIGNED,
  IN  p_host_id         BIGINT UNSIGNED,
  IN  p_name            VARCHAR(200),
  IN  p_description     TEXT,
  IN  p_city            VARCHAR(100),
  IN  p_address         VARCHAR(255),
  IN  p_status          ENUM('ACTIVE', 'INACTIVE'),
  OUT p_out_property_id BIGINT UNSIGNED
)
BEGIN
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_owner_id   BIGINT UNSIGNED;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  IF v_actor_role IS NULL OR v_actor_role NOT IN ('HOST', 'ADMIN') THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only HOST or ADMIN users can manage properties.';
  END IF;

  SET @current_user_id = p_host_id;

  START TRANSACTION;

  IF p_property_id IS NULL THEN
    INSERT INTO properties (host_id, name, description, city, address, status)
    VALUES (
      p_host_id,
      TRIM(p_name),
      p_description,
      TRIM(p_city),
      TRIM(p_address),
      COALESCE(p_status, 'ACTIVE')
    );
    SET p_out_property_id = LAST_INSERT_ID();
  ELSE
    SELECT host_id INTO v_owner_id FROM properties WHERE id = p_property_id FOR UPDATE;
    IF v_owner_id IS NULL THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'PROPERTY_NOT_FOUND: Property does not exist.';
    END IF;
    IF v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only edit their own properties.';
    END IF;

    UPDATE properties
    SET name        = COALESCE(NULLIF(TRIM(p_name), ''), name),
        description = COALESCE(p_description, description),
        city        = COALESCE(NULLIF(TRIM(p_city), ''), city),
        address     = COALESCE(NULLIF(TRIM(p_address), ''), address),
        status      = COALESCE(p_status, status)
    WHERE id = p_property_id;

    SET p_out_property_id = p_property_id;
  END IF;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_delete_property (FR1, FR2)
--   Deletes a property if it has no booking history; otherwise marks INACTIVE.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_delete_property(
  IN p_property_id BIGINT UNSIGNED,
  IN p_actor_id    BIGINT UNSIGNED
)
BEGIN
  DECLARE v_actor_role    VARCHAR(20);
  DECLARE v_owner_id      BIGINT UNSIGNED;
  DECLARE v_booking_count BIGINT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_actor_id AND u.status = 'ACTIVE';

  SELECT host_id INTO v_owner_id
  FROM properties
  WHERE id = p_property_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'PROPERTY_NOT_FOUND: Property does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_actor_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only property owner or ADMIN can delete this property.';
  END IF;

  SET @current_user_id = p_actor_id;

  START TRANSACTION;

  SELECT COUNT(*) INTO v_booking_count
  FROM bookings b
  JOIN room_types rt ON rt.id = b.room_type_id
  WHERE rt.property_id = p_property_id;

  IF v_booking_count > 0 THEN
    UPDATE properties SET status = 'INACTIVE' WHERE id = p_property_id;
  ELSE
    DELETE FROM rooms      WHERE property_id = p_property_id;
    DELETE FROM properties WHERE id          = p_property_id;
  END IF;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_upsert_room_type (FR1, FR2, FR7)
--   Creates or updates a room type; price changes are audited automatically by
--   `trg_room_types_after_update`.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_upsert_room_type(
  IN  p_room_type_id     BIGINT UNSIGNED,
  IN  p_host_id          BIGINT UNSIGNED,
  IN  p_property_id      BIGINT UNSIGNED,
  IN  p_name             VARCHAR(150),
  IN  p_description      TEXT,
  IN  p_capacity         INT UNSIGNED,
  IN  p_base_price       DECIMAL(15, 2),
  OUT p_out_room_type_id BIGINT UNSIGNED
)
BEGIN
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_owner_id   BIGINT UNSIGNED;
  DECLARE v_prop_id    BIGINT UNSIGNED;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  IF v_actor_role IS NULL OR v_actor_role NOT IN ('HOST', 'ADMIN') THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only HOST or ADMIN users can manage room types.';
  END IF;

  SET @current_user_id = p_host_id;

  START TRANSACTION;

  IF p_room_type_id IS NULL THEN
    SELECT host_id INTO v_owner_id FROM properties WHERE id = p_property_id;
    IF v_owner_id IS NULL THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'PROPERTY_NOT_FOUND: Property does not exist.';
    END IF;
    IF v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only add room types to their own properties.';
    END IF;

    INSERT INTO room_types (property_id, name, description, capacity, base_price)
    VALUES (p_property_id, TRIM(p_name), p_description, p_capacity, p_base_price);

    SET p_out_room_type_id = LAST_INSERT_ID();
  ELSE
    SELECT rt.property_id, p.host_id
    INTO v_prop_id, v_owner_id
    FROM room_types rt
    JOIN properties p ON p.id = rt.property_id
    WHERE rt.id = p_room_type_id
    FOR UPDATE;

    IF v_prop_id IS NULL THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ROOM_TYPE_NOT_FOUND: Room type does not exist.';
    END IF;
    IF v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only edit room types in their own properties.';
    END IF;

    UPDATE room_types
    SET name        = COALESCE(NULLIF(TRIM(p_name), ''), name),
        description = COALESCE(p_description, description),
        capacity    = COALESCE(p_capacity, capacity),
        base_price  = COALESCE(p_base_price, base_price)
    WHERE id = p_room_type_id;

    SET p_out_room_type_id = p_room_type_id;
  END IF;

  COMMIT;
END$$

-- -----------------------------------------------------------------------------
-- sp_delete_room_type (FR2)
--   Deletes an unused room type. A type with rooms or bookings is protected by
--   the RESTRICT foreign keys, reported here as ROOM_TYPE_IN_USE.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_delete_room_type(
  IN p_room_type_id BIGINT UNSIGNED,
  IN p_host_id      BIGINT UNSIGNED
)
BEGIN
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_owner_id   BIGINT UNSIGNED;

  -- 1451 = the row is still referenced
  DECLARE EXIT HANDLER FOR 1451
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_TYPE_IN_USE: This room type still has rooms or bookings.';

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  SELECT p.host_id INTO v_owner_id
  FROM room_types rt
  JOIN properties p ON p.id = rt.property_id
  WHERE rt.id = p_room_type_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_TYPE_NOT_FOUND: Room type does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only delete room types in their own properties.';
  END IF;

  -- The audit trigger reads this. Without it the log would name whoever used
  -- this pooled connection before.
  SET @current_user_id = p_host_id;

  DELETE FROM room_types WHERE id = p_room_type_id;
END$$

-- -----------------------------------------------------------------------------
-- sp_update_room (FR2)
--   Changes the door number of a room.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_update_room(
  IN p_room_id     BIGINT UNSIGNED,
  IN p_host_id     BIGINT UNSIGNED,
  IN p_room_number VARCHAR(30)
)
BEGIN
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_owner_id   BIGINT UNSIGNED;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  SELECT p.host_id INTO v_owner_id
  FROM rooms r
  JOIN properties p ON p.id = r.property_id
  WHERE r.id = p_room_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_NOT_FOUND: Room does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only manage rooms in their own properties.';
  END IF;

  UPDATE rooms SET room_number = TRIM(p_room_number) WHERE id = p_room_id;
END$$

-- -----------------------------------------------------------------------------
-- sp_delete_room (FR2)
--   Deletes a room that was never booked, together with its inventory rows
--   (CASCADE). A room with booking history is protected (RESTRICT); close it
--   with sp_set_room_closed instead.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_delete_room(
  IN p_room_id BIGINT UNSIGNED,
  IN p_host_id BIGINT UNSIGNED
)
BEGIN
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_owner_id   BIGINT UNSIGNED;

  DECLARE EXIT HANDLER FOR 1451
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_IN_USE: This room has booking history. Close its dates instead.';

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  SELECT p.host_id INTO v_owner_id
  FROM rooms r
  JOIN properties p ON p.id = r.property_id
  WHERE r.id = p_room_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'ROOM_NOT_FOUND: Room does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only manage rooms in their own properties.';
  END IF;

  DELETE FROM rooms WHERE id = p_room_id;
END$$

-- -----------------------------------------------------------------------------
-- sp_upsert_amenity (FR2)
--   ADMIN creates (p_amenity_id IS NULL) or edits an amenity. The list is shared
--   by all properties, so hosts can only attach amenities, not change them.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_upsert_amenity(
  IN  p_amenity_id     BIGINT UNSIGNED,
  IN  p_admin_id       BIGINT UNSIGNED,
  IN  p_code           VARCHAR(50),
  IN  p_name           VARCHAR(100),
  IN  p_icon           VARCHAR(50),
  OUT p_out_amenity_id BIGINT UNSIGNED
)
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM users WHERE id = p_admin_id AND role = 'ADMIN' AND status = 'ACTIVE'
  ) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only an ADMIN can change the amenity list.';
  END IF;

  IF p_amenity_id IS NULL THEN
    INSERT INTO amenities (code, name, icon) VALUES (TRIM(p_code), TRIM(p_name), p_icon);
    SET p_out_amenity_id = LAST_INSERT_ID();
  ELSE
    IF NOT EXISTS (SELECT 1 FROM amenities WHERE id = p_amenity_id) THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'AMENITY_NOT_FOUND: Amenity does not exist.';
    END IF;
    UPDATE amenities
    SET code = COALESCE(NULLIF(TRIM(p_code), ''), code),
        name = COALESCE(NULLIF(TRIM(p_name), ''), name),
        icon = COALESCE(p_icon, icon)
    WHERE id = p_amenity_id;
    SET p_out_amenity_id = p_amenity_id;
  END IF;
END$$

-- -----------------------------------------------------------------------------
-- sp_delete_amenity (FR2)
--   ADMIN deletes an amenity that no property uses (RESTRICT otherwise).
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_delete_amenity(
  IN p_amenity_id BIGINT UNSIGNED,
  IN p_admin_id   BIGINT UNSIGNED
)
BEGIN
  DECLARE EXIT HANDLER FOR 1451
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'AMENITY_IN_USE: At least one property still uses this amenity.';

  IF NOT EXISTS (
    SELECT 1 FROM users WHERE id = p_admin_id AND role = 'ADMIN' AND status = 'ACTIVE'
  ) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only an ADMIN can change the amenity list.';
  END IF;

  DELETE FROM amenities WHERE id = p_amenity_id;

  IF ROW_COUNT() = 0 THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'AMENITY_NOT_FOUND: Amenity does not exist.';
  END IF;
END$$

-- -----------------------------------------------------------------------------
-- sp_set_property_amenity (FR2)
--   Attaches (p_attach = 1) or removes (p_attach = 0) an amenity on a property.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_set_property_amenity(
  IN p_host_id     BIGINT UNSIGNED,
  IN p_property_id BIGINT UNSIGNED,
  IN p_amenity_id  BIGINT UNSIGNED,
  IN p_attach      TINYINT(1)
)
BEGIN
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_owner_id   BIGINT UNSIGNED;

  SELECT u.role INTO v_actor_role
  FROM users u
  WHERE u.id = p_host_id AND u.status = 'ACTIVE';

  SELECT host_id INTO v_owner_id
  FROM properties
  WHERE id = p_property_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'PROPERTY_NOT_FOUND: Property does not exist.';
  END IF;

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND v_owner_id <> p_host_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Host can only edit amenities of their own properties.';
  END IF;

  IF p_attach = 1 THEN
    -- INSERT IGNORE skips a repeated link, but would also hide an unknown amenity
    IF NOT EXISTS (SELECT 1 FROM amenities WHERE id = p_amenity_id) THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'AMENITY_NOT_FOUND: Amenity does not exist.';
    END IF;

    INSERT IGNORE INTO property_amenities (property_id, amenity_id)
    VALUES (p_property_id, p_amenity_id);
  ELSE
    DELETE FROM property_amenities
    WHERE property_id = p_property_id
      AND amenity_id  = p_amenity_id;
  END IF;
END$$

-- -----------------------------------------------------------------------------
-- sp_submit_review (FR5)
--   Submits a guest review for their own completed booking (status eligibility
--   is also enforced at the table level by `trg_reviews_before_insert`).
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_submit_review(
  IN  p_user_id    BIGINT UNSIGNED,
  IN  p_booking_id BIGINT UNSIGNED,
  IN  p_rating     TINYINT UNSIGNED,
  IN  p_comment    TEXT,
  OUT p_review_id  BIGINT UNSIGNED
)
BEGIN
  DECLARE v_owner_id BIGINT UNSIGNED;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_review_id = NULL;

  SELECT b.user_id INTO v_owner_id
  FROM bookings b
  WHERE b.id = p_booking_id;

  IF v_owner_id IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'BOOKING_NOT_FOUND: Booking does not exist.';
  END IF;

  IF v_owner_id <> p_user_id THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED_REVIEW: Guest can only review their own stay.';
  END IF;

  IF p_rating IS NULL OR p_rating < 1 OR p_rating > 5 THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_RATING: Rating must be between 1 and 5.';
  END IF;

  SET @current_user_id = p_user_id;

  START TRANSACTION;

  INSERT INTO reviews (booking_id, rating, comment)
  VALUES (p_booking_id, p_rating, p_comment);

  SET p_review_id = LAST_INSERT_ID();

  COMMIT;
END$$


-- =============================================================================
-- SECTION 4: TRIGGERS (Status Machine, Audit Logs, Review Eligibility, Outbox)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Bookings triggers: version init, state-machine guard, audit log, outbox CDC
-- -----------------------------------------------------------------------------
CREATE TRIGGER trg_bookings_before_insert
BEFORE INSERT ON bookings
FOR EACH ROW
BEGIN
  IF NEW.event_version = 0 THEN
    SET NEW.event_version = 1;
  END IF;
END$$

CREATE TRIGGER trg_bookings_before_update
BEFORE UPDATE ON bookings
FOR EACH ROW
BEGIN
  IF OLD.status <> NEW.status THEN
    -- Validate allowed state transitions per Vinbnb booking state diagram
    IF OLD.status = 'PENDING_PAYMENT'
       AND NEW.status NOT IN ('CONFIRMED', 'EXPIRED', 'CANCELLED') THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ILLEGAL_STATUS_TRANSITION: Invalid transition from PENDING_PAYMENT.';
    ELSEIF OLD.status = 'CONFIRMED'
       AND NEW.status NOT IN ('CANCELLED', 'COMPLETED') THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ILLEGAL_STATUS_TRANSITION: Invalid transition from CONFIRMED.';
    ELSEIF OLD.status IN ('COMPLETED', 'CANCELLED', 'EXPIRED') THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'ILLEGAL_STATUS_TRANSITION: Terminal booking statuses cannot be changed.';
    END IF;

    -- Defense-in-depth: block cancelling CONFIRMED booking on or after check-in day
    IF OLD.status = 'CONFIRMED' AND NEW.status = 'CANCELLED' AND CURDATE() >= OLD.check_in THEN
      SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'CANCELLATION_DEADLINE_PASSED: Confirmed booking cannot be cancelled on or after check-in day.';
    END IF;

    SET NEW.event_version = OLD.event_version + 1;
  END IF;
END$$

CREATE TRIGGER trg_bookings_after_insert
AFTER INSERT ON bookings
FOR EACH ROW
BEGIN
  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'bookings',
    NEW.id,
    'INSERT',
    NULL,
    JSON_OBJECT(
      'booking_code',    NEW.booking_code,
      'user_id',         NEW.user_id,
      'room_type_id',    NEW.room_type_id,
      'check_in',        NEW.check_in,
      'check_out',       NEW.check_out,
      'status',          NEW.status,
      'total_amount',    NEW.total_amount,
      'hold_expires_at', NEW.hold_expires_at
    ),
    COALESCE(@current_user_id, NEW.user_id)
  );

  INSERT INTO outbox_events (event_id, aggregate_type, aggregate_id, aggregate_version, event_type, payload)
  VALUES (
    UUID(),
    'booking',
    NEW.id,
    NEW.event_version,
    'BookingCreated',
    JSON_OBJECT(
      'booking_id',      NEW.id,
      'booking_code',    NEW.booking_code,
      'user_id',         NEW.user_id,
      'room_type_id',    NEW.room_type_id,
      'check_in',        NEW.check_in,
      'check_out',       NEW.check_out,
      'status',          NEW.status,
      'total_amount',    NEW.total_amount,
      'hold_expires_at', NEW.hold_expires_at
    )
  );
END$$

CREATE TRIGGER trg_bookings_after_update
AFTER UPDATE ON bookings
FOR EACH ROW
BEGIN
  DECLARE v_event_type VARCHAR(100);

  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'bookings',
    NEW.id,
    'UPDATE',
    JSON_OBJECT(
      'status',              OLD.status,
      'total_amount',        OLD.total_amount,
      'hold_expires_at',     OLD.hold_expires_at,
      'confirmed_at',        OLD.confirmed_at,
      'cancelled_at',        OLD.cancelled_at,
      'cancellation_reason', OLD.cancellation_reason
    ),
    JSON_OBJECT(
      'status',              NEW.status,
      'total_amount',        NEW.total_amount,
      'hold_expires_at',     NEW.hold_expires_at,
      'confirmed_at',        NEW.confirmed_at,
      'cancelled_at',        NEW.cancelled_at,
      'cancellation_reason', NEW.cancellation_reason
    ),
    @current_user_id
  );

  IF OLD.status <> NEW.status THEN
    SET v_event_type = CASE NEW.status
      WHEN 'CONFIRMED' THEN 'BookingConfirmed'
      WHEN 'CANCELLED' THEN 'BookingCancelled'
      WHEN 'EXPIRED'   THEN 'BookingExpired'
      WHEN 'COMPLETED' THEN 'BookingCompleted'
      ELSE 'BookingUpdated'
    END;

    INSERT INTO outbox_events (event_id, aggregate_type, aggregate_id, aggregate_version, event_type, payload)
    VALUES (
      UUID(),
      'booking',
      NEW.id,
      NEW.event_version,
      v_event_type,
      JSON_OBJECT(
        'booking_id',          NEW.id,
        'booking_code',        NEW.booking_code,
        'user_id',             NEW.user_id,
        'previous_status',     OLD.status,
        'status',              NEW.status,
        'total_amount',        NEW.total_amount,
        'confirmed_at',        NEW.confirmed_at,
        'cancelled_at',        NEW.cancelled_at,
        'cancellation_reason', NEW.cancellation_reason
      )
    );
  END IF;
END$$

CREATE TRIGGER trg_bookings_after_delete
AFTER DELETE ON bookings
FOR EACH ROW
BEGIN
  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'bookings',
    OLD.id,
    'DELETE',
    JSON_OBJECT(
      'booking_code', OLD.booking_code,
      'user_id',      OLD.user_id,
      'room_type_id', OLD.room_type_id,
      'check_in',     OLD.check_in,
      'check_out',    OLD.check_out,
      'status',       OLD.status,
      'total_amount', OLD.total_amount
    ),
    NULL,
    @current_user_id
  );
END$$

-- -----------------------------------------------------------------------------
-- Payments triggers: version init, audit log, outbox CDC
-- -----------------------------------------------------------------------------
CREATE TRIGGER trg_payments_before_insert
BEFORE INSERT ON payments
FOR EACH ROW
BEGIN
  IF NEW.event_version = 0 THEN
    SET NEW.event_version = 1;
  END IF;
END$$

CREATE TRIGGER trg_payments_after_insert
AFTER INSERT ON payments
FOR EACH ROW
BEGIN
  DECLARE v_event_type VARCHAR(100);

  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'payments',
    NEW.id,
    'INSERT',
    NULL,
    JSON_OBJECT(
      'booking_id',      NEW.booking_id,
      'amount',          NEW.amount,
      'status',          NEW.status,
      'payment_method',  NEW.payment_method,
      'transaction_ref', NEW.transaction_ref,
      'paid_at',         NEW.paid_at
    ),
    @current_user_id
  );

  SET v_event_type = CASE NEW.status
    WHEN 'SUCCEEDED' THEN 'PaymentSucceeded'
    WHEN 'FAILED'    THEN 'PaymentFailed'
    WHEN 'REFUNDED'  THEN 'PaymentRefunded'
    ELSE 'PaymentCreated'
  END;

  INSERT INTO outbox_events (event_id, aggregate_type, aggregate_id, aggregate_version, event_type, payload)
  VALUES (
    UUID(),
    'payment',
    NEW.id,
    NEW.event_version,
    v_event_type,
    JSON_OBJECT(
      'payment_id',      NEW.id,
      'booking_id',      NEW.booking_id,
      'amount',          NEW.amount,
      'status',          NEW.status,
      'transaction_ref', NEW.transaction_ref,
      'paid_at',         NEW.paid_at
    )
  );
END$$

CREATE TRIGGER trg_payments_before_update
BEFORE UPDATE ON payments
FOR EACH ROW
BEGIN
  IF OLD.status <> NEW.status THEN
    SET NEW.event_version = OLD.event_version + 1;
  END IF;
END$$

CREATE TRIGGER trg_payments_after_update
AFTER UPDATE ON payments
FOR EACH ROW
BEGIN
  DECLARE v_event_type VARCHAR(100);

  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'payments',
    NEW.id,
    'UPDATE',
    JSON_OBJECT('status', OLD.status, 'amount', OLD.amount, 'paid_at', OLD.paid_at),
    JSON_OBJECT('status', NEW.status, 'amount', NEW.amount, 'paid_at', NEW.paid_at),
    @current_user_id
  );

  IF OLD.status <> NEW.status THEN
    SET v_event_type = CASE NEW.status
      WHEN 'SUCCEEDED' THEN 'PaymentSucceeded'
      WHEN 'FAILED'    THEN 'PaymentFailed'
      WHEN 'REFUNDED'  THEN 'PaymentRefunded'
      ELSE 'PaymentUpdated'
    END;

    INSERT INTO outbox_events (event_id, aggregate_type, aggregate_id, aggregate_version, event_type, payload)
    VALUES (
      UUID(),
      'payment',
      NEW.id,
      NEW.event_version,
      v_event_type,
      JSON_OBJECT(
        'payment_id',      NEW.id,
        'booking_id',      NEW.booking_id,
        'previous_status', OLD.status,
        'status',          NEW.status,
        'amount',          NEW.amount,
        'paid_at',         NEW.paid_at
      )
    );
  END IF;
END$$

CREATE TRIGGER trg_payments_after_delete
AFTER DELETE ON payments
FOR EACH ROW
BEGIN
  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'payments',
    OLD.id,
    'DELETE',
    JSON_OBJECT(
      'booking_id',      OLD.booking_id,
      'amount',          OLD.amount,
      'status',          OLD.status,
      'payment_method',  OLD.payment_method,
      'transaction_ref', OLD.transaction_ref,
      'paid_at',         OLD.paid_at
    ),
    NULL,
    @current_user_id
  );
END$$

-- -----------------------------------------------------------------------------
-- Room types audit trigger (FR7: log base_price & room category changes)
-- -----------------------------------------------------------------------------
CREATE TRIGGER trg_room_types_after_update
AFTER UPDATE ON room_types
FOR EACH ROW
BEGIN
  IF OLD.base_price <> NEW.base_price
     OR OLD.capacity <> NEW.capacity
     OR OLD.name <> NEW.name THEN
    INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
    VALUES (
      'room_types',
      NEW.id,
      'UPDATE',
      JSON_OBJECT(
        'name',       OLD.name,
        'capacity',   OLD.capacity,
        'base_price', OLD.base_price
      ),
      JSON_OBJECT(
        'name',       NEW.name,
        'capacity',   NEW.capacity,
        'base_price', NEW.base_price
      ),
      @current_user_id
    );
  END IF;
END$$

CREATE TRIGGER trg_room_types_after_delete
AFTER DELETE ON room_types
FOR EACH ROW
BEGIN
  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'room_types',
    OLD.id,
    'DELETE',
    JSON_OBJECT(
      'property_id', OLD.property_id,
      'name',        OLD.name,
      'capacity',    OLD.capacity,
      'base_price',  OLD.base_price
    ),
    NULL,
    @current_user_id
  );
END$$

-- -----------------------------------------------------------------------------
-- Users audit trigger (FR7: log role & account status changes; no secrets)
-- -----------------------------------------------------------------------------
CREATE TRIGGER trg_users_after_update
AFTER UPDATE ON users
FOR EACH ROW
BEGIN
  IF OLD.role <> NEW.role OR OLD.status <> NEW.status THEN
    INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
    VALUES (
      'users',
      NEW.id,
      'UPDATE',
      JSON_OBJECT('role', OLD.role, 'status', OLD.status),
      JSON_OBJECT('role', NEW.role, 'status', NEW.status),
      @current_user_id
    );
  END IF;
END$$

CREATE TRIGGER trg_users_after_delete
AFTER DELETE ON users
FOR EACH ROW
BEGIN
  INSERT INTO audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES (
    'users',
    OLD.id,
    'DELETE',
    JSON_OBJECT('email', OLD.email, 'role', OLD.role, 'status', OLD.status),
    NULL,
    @current_user_id
  );
END$$

-- -----------------------------------------------------------------------------
-- Review eligibility trigger (FR5, NFR4)
--   Blocks inserting a review unless the referenced booking is COMPLETED and
--   its check_out date has passed (<= CURDATE()).
-- -----------------------------------------------------------------------------
CREATE TRIGGER trg_reviews_before_insert
BEFORE INSERT ON reviews
FOR EACH ROW
BEGIN
  DECLARE v_booking_status VARCHAR(20);
  DECLARE v_check_out      DATE;

  SELECT b.status, b.check_out
  INTO v_booking_status, v_check_out
  FROM bookings b
  WHERE b.id = NEW.booking_id;

  IF v_booking_status IS NULL THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'BOOKING_NOT_FOUND: Cannot review a non-existent booking.';
  END IF;

  IF v_booking_status <> 'COMPLETED' OR v_check_out > CURDATE() THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'REVIEW_NOT_ELIGIBLE: A review can only be submitted after a COMPLETED stay.';
  END IF;
END$$

DELIMITER ;


-- =============================================================================
-- SECTION 5: OPERATIONAL & ANALYTICAL REPORTING VIEWS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. v_property_catalog — Public property directory (no join fan-out)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_property_catalog AS
SELECT
  p.id          AS property_id,
  p.name        AS property_name,
  p.description,
  p.city,
  p.address,
  p.status,
  p.host_id,
  u.full_name   AS host_name,
  COALESCE(rt_agg.room_type_count, 0) AS room_type_count,
  COALESCE(rm_agg.total_rooms, 0)     AS total_rooms,
  COALESCE(rt_agg.min_base_price, 0)  AS min_base_price,
  COALESCE(rt_agg.max_base_price, 0)  AS max_base_price,
  COALESCE(rv_agg.avg_rating, 0.00)   AS avg_rating,
  COALESCE(rv_agg.review_count, 0)    AS review_count,
  COALESCE(am_agg.amenities_list, '') AS amenities_list
FROM properties p
JOIN users u ON u.id = p.host_id
LEFT JOIN (
  SELECT
    property_id,
    COUNT(*)        AS room_type_count,
    MIN(base_price) AS min_base_price,
    MAX(base_price) AS max_base_price
  FROM room_types
  GROUP BY property_id
) rt_agg ON rt_agg.property_id = p.id
LEFT JOIN (
  SELECT property_id, COUNT(*) AS total_rooms
  FROM rooms
  GROUP BY property_id
) rm_agg ON rm_agg.property_id = p.id
LEFT JOIN (
  SELECT
    rt.property_id,
    ROUND(AVG(rv.rating), 2) AS avg_rating,
    COUNT(rv.id)             AS review_count
  FROM reviews rv
  JOIN bookings   b  ON b.id  = rv.booking_id
  JOIN room_types rt ON rt.id = b.room_type_id
  GROUP BY rt.property_id
) rv_agg ON rv_agg.property_id = p.id
LEFT JOIN (
  SELECT
    pa.property_id,
    GROUP_CONCAT(a.name ORDER BY a.name SEPARATOR ', ') AS amenities_list
  FROM property_amenities pa
  JOIN amenities a ON a.id = pa.amenity_id
  GROUP BY pa.property_id
) am_agg ON am_agg.property_id = p.id;

-- -----------------------------------------------------------------------------
-- 2. v_booking_detail — Complete booking summary for Guest / Host / Admin UI
--    Uses correlated indexed lookups so filtering by booking_id or guest_id
--    only evaluates subqueries for the returned rows (avoids full-table GROUP BY).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_booking_detail AS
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
  COALESCE((
    SELECT GROUP_CONCAT(DISTINCT r.room_number ORDER BY r.room_number SEPARATOR ', ')
    FROM booking_nights bn
    JOIN rooms r ON r.id = bn.room_id
    WHERE bn.booking_id = b.id
  ), '') AS room_numbers,
  b.check_in,
  b.check_out,
  b.night_count,
  b.guest_count,
  b.total_amount,
  b.hold_expires_at,
  b.confirmed_at,
  b.cancelled_at,
  b.cancellation_reason,
  COALESCE((
    SELECT p1.status
    FROM payments p1
    WHERE p1.booking_id = b.id
    ORDER BY p1.id DESC
    LIMIT 1
  ), 'UNPAID') AS payment_status,
  COALESCE((
    SELECT SUM(p1.amount)
    FROM payments p1
    WHERE p1.booking_id = b.id
      AND p1.status = 'SUCCEEDED'
  ), 0.00) AS total_paid,
  rv.rating         AS review_rating,
  b.created_at
FROM bookings b
JOIN users      u  ON u.id  = b.user_id
JOIN room_types rt ON rt.id = b.room_type_id
JOIN properties p  ON p.id  = rt.property_id
LEFT JOIN reviews rv ON rv.booking_id = b.id;

-- -----------------------------------------------------------------------------
-- 3. v_report_daily_revenue (FR6)
--    System-wide daily revenue, nights sold, ADR, occupancy rate, running total
--    (`SUM() OVER`), and 7-day moving average (`AVG() OVER`).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_report_daily_revenue AS
WITH daily_agg AS (
  SELECT
    dps.stat_date,
    SUM(dps.revenue)            AS daily_revenue,
    SUM(dps.nights_sold)        AS nights_sold,
    SUM(dps.total_rooms)        AS total_rooms,
    SUM(dps.cancelled_bookings) AS cancelled_bookings,
    CASE
      WHEN SUM(dps.nights_sold) > 0
        THEN ROUND(SUM(dps.revenue) / SUM(dps.nights_sold), 2)
      ELSE 0.00
    END AS adr,
    CASE
      WHEN SUM(dps.total_rooms) > 0
        THEN LEAST(100.00, ROUND((SUM(dps.nights_sold) / SUM(dps.total_rooms)) * 100, 2))
      ELSE 0.00
    END AS avg_occupancy_rate
  FROM daily_property_stats dps
  GROUP BY dps.stat_date
)
SELECT
  stat_date,
  daily_revenue,
  nights_sold,
  total_rooms,
  adr,
  avg_occupancy_rate,
  cancelled_bookings,
  SUM(daily_revenue) OVER (
    ORDER BY stat_date ASC
    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
  ) AS running_revenue_total,
  ROUND(
    AVG(daily_revenue) OVER (
      ORDER BY stat_date ASC
      ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
    ),
    2
  ) AS moving_avg_7d_revenue
FROM daily_agg;

-- -----------------------------------------------------------------------------
-- 4. v_report_daily_property_revenue (FR6)
--    Per-property daily revenue with partitioned running total & 7-day moving avg.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_report_daily_property_revenue AS
SELECT
  dps.property_id,
  p.name AS property_name,
  p.city,
  dps.stat_date,
  dps.revenue,
  dps.nights_sold,
  dps.total_rooms,
  CASE
    WHEN dps.nights_sold > 0 THEN ROUND(dps.revenue / dps.nights_sold, 2)
    ELSE 0.00
  END AS adr,
  dps.occupancy_rate,
  dps.cancelled_bookings,
  SUM(dps.revenue) OVER (
    PARTITION BY dps.property_id
    ORDER BY dps.stat_date ASC
    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
  ) AS running_revenue_total,
  ROUND(
    AVG(dps.revenue) OVER (
      PARTITION BY dps.property_id
      ORDER BY dps.stat_date ASC
      ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
    ),
    2
  ) AS moving_avg_7d_revenue
FROM daily_property_stats dps
JOIN properties p ON p.id = dps.property_id;

-- -----------------------------------------------------------------------------
-- 5. v_report_monthly_revenue (FR6)
--    Monthly revenue, nights sold, ADR, Month-over-Month growth (`LAG`), and
--    Year-to-Date running total (`SUM() OVER`).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_report_monthly_revenue AS
WITH monthly_agg AS (
  SELECT
    YEAR(bn.stay_date)                      AS rev_year,
    MONTH(bn.stay_date)                     AS rev_month,
    DATE_FORMAT(bn.stay_date, '%Y-%m')      AS year_month_label,
    COUNT(DISTINCT b.id)                    AS bookings_count,
    COUNT(*)                                AS nights_sold,
    SUM(bn.price)                           AS monthly_revenue,
    ROUND(SUM(bn.price) / COUNT(*), 2)      AS adr
  FROM booking_nights bn
  JOIN bookings b ON b.id = bn.booking_id
  WHERE b.status IN ('CONFIRMED', 'COMPLETED')
  GROUP BY YEAR(bn.stay_date), MONTH(bn.stay_date), DATE_FORMAT(bn.stay_date, '%Y-%m')
),
with_lag AS (
  SELECT
    rev_year,
    rev_month,
    year_month_label,
    bookings_count,
    nights_sold,
    monthly_revenue,
    adr,
    LAG(monthly_revenue) OVER (ORDER BY rev_year, rev_month) AS prev_month_revenue,
    SUM(monthly_revenue) OVER (
      PARTITION BY rev_year
      ORDER BY rev_month ASC
      ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS ytd_running_revenue
  FROM monthly_agg
)
SELECT
  rev_year,
  rev_month,
  year_month_label,
  bookings_count,
  nights_sold,
  monthly_revenue,
  adr,
  prev_month_revenue,
  CASE
    WHEN prev_month_revenue > 0
      THEN ROUND(((monthly_revenue - prev_month_revenue) / prev_month_revenue) * 100, 2)
    ELSE NULL
  END AS mom_growth_pct,
  ytd_running_revenue
FROM with_lag;

-- -----------------------------------------------------------------------------
-- 6. v_report_annual_revenue (FR6)
--    Annual revenue, bookings count, nights sold, ADR, and YoY growth (`LAG`).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_report_annual_revenue AS
WITH annual_agg AS (
  SELECT
    YEAR(bn.stay_date)                 AS rev_year,
    COUNT(DISTINCT b.id)               AS bookings_count,
    COUNT(*)                           AS nights_sold,
    SUM(bn.price)                      AS annual_revenue,
    ROUND(SUM(bn.price) / COUNT(*), 2) AS adr
  FROM booking_nights bn
  JOIN bookings b ON b.id = bn.booking_id
  WHERE b.status IN ('CONFIRMED', 'COMPLETED')
  GROUP BY YEAR(bn.stay_date)
)
SELECT
  rev_year,
  bookings_count,
  nights_sold,
  annual_revenue,
  adr,
  LAG(annual_revenue) OVER (ORDER BY rev_year) AS prev_year_revenue,
  CASE
    WHEN LAG(annual_revenue) OVER (ORDER BY rev_year) > 0
      THEN ROUND(
        ((annual_revenue - LAG(annual_revenue) OVER (ORDER BY rev_year))
          / LAG(annual_revenue) OVER (ORDER BY rev_year)) * 100,
        2
      )
    ELSE NULL
  END AS yoy_growth_pct
FROM annual_agg;

-- -----------------------------------------------------------------------------
-- 7. v_report_occupancy_adr (FR6)
--    Property-level Occupancy %, ADR (Average Daily Rate), and RevPAR over the
--    last 90 days through today.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_report_occupancy_adr AS
WITH inv_window AS (
  SELECT
    r.property_id,
    COUNT(*)                                                AS total_room_nights,
    SUM(CASE WHEN ra.status <> 'CLOSED' THEN 1 ELSE 0 END)  AS sellable_nights,
    SUM(CASE WHEN ra.status =  'BOOKED' THEN 1 ELSE 0 END)  AS booked_nights,
    SUM(CASE WHEN ra.status =  'CLOSED' THEN 1 ELSE 0 END)  AS closed_nights
  FROM room_availability ra
  JOIN rooms r ON r.id = ra.room_id
  WHERE ra.stay_date BETWEEN DATE_SUB(CURDATE(), INTERVAL 90 DAY) AND CURDATE()
  GROUP BY r.property_id
),
rev_window AS (
  SELECT
    r.property_id,
    SUM(bn.price) AS revenue_90d,
    COUNT(*)      AS sold_nights_90d
  FROM booking_nights bn
  JOIN bookings b ON b.id = bn.booking_id
  JOIN rooms    r ON r.id = bn.room_id
  WHERE b.status IN ('CONFIRMED', 'COMPLETED')
    AND bn.stay_date BETWEEN DATE_SUB(CURDATE(), INTERVAL 90 DAY) AND CURDATE()
  GROUP BY r.property_id
)
SELECT
  p.id   AS property_id,
  p.name AS property_name,
  p.city,
  COALESCE(iw.sellable_nights, 0) AS sellable_nights_90d,
  COALESCE(iw.booked_nights, 0)   AS booked_nights_90d,
  COALESCE(iw.closed_nights, 0)   AS closed_nights_90d,
  COALESCE(rw.revenue_90d, 0.00)  AS revenue_90d,
  CASE
    WHEN COALESCE(iw.sellable_nights, 0) > 0
      THEN ROUND((iw.booked_nights / iw.sellable_nights) * 100, 2)
    ELSE 0.00
  END AS occupancy_rate_pct,
  CASE
    WHEN COALESCE(rw.sold_nights_90d, 0) > 0
      THEN ROUND(rw.revenue_90d / rw.sold_nights_90d, 2)
    ELSE 0.00
  END AS adr,
  CASE
    WHEN COALESCE(iw.sellable_nights, 0) > 0
      THEN ROUND(COALESCE(rw.revenue_90d, 0.00) / iw.sellable_nights, 2)
    ELSE 0.00
  END AS revpar
FROM properties p
LEFT JOIN inv_window iw ON iw.property_id = p.id
LEFT JOIN rev_window rw ON rw.property_id = p.id;

-- -----------------------------------------------------------------------------
-- 8. v_report_cancellation_rate (FR6)
--    Property & monthly booking status breakdown and cancellation rate %.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_report_cancellation_rate AS
SELECT
  p.id                                                            AS property_id,
  p.name                                                          AS property_name,
  p.city,
  DATE_FORMAT(b.created_at, '%Y-%m')                              AS booking_month,
  COUNT(*)                                                        AS total_bookings,
  SUM(CASE WHEN b.status IN ('CONFIRMED', 'COMPLETED') THEN 1 ELSE 0 END) AS successful_bookings,
  SUM(CASE WHEN b.status = 'CANCELLED' THEN 1 ELSE 0 END)         AS cancelled_bookings,
  SUM(CASE WHEN b.status = 'EXPIRED'   THEN 1 ELSE 0 END)         AS expired_bookings,
  ROUND(
    (SUM(CASE WHEN b.status = 'CANCELLED' THEN 1 ELSE 0 END) / COUNT(*)) * 100,
    2
  ) AS cancellation_rate_pct
FROM bookings b
JOIN room_types rt ON rt.id = b.room_type_id
JOIN properties p  ON p.id  = rt.property_id
GROUP BY p.id, p.name, p.city, DATE_FORMAT(b.created_at, '%Y-%m');

-- -----------------------------------------------------------------------------
-- 9. v_report_top_properties (FR6)
--    Ranks properties by confirmed/completed revenue using `RANK()` and
--    `DENSE_RANK()`, with revenue share %, ADR, and average guest rating.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_report_top_properties AS
WITH prop_rev AS (
  SELECT
    p.id   AS property_id,
    p.name AS property_name,
    p.city,
    COUNT(DISTINCT b.id)        AS confirmed_bookings,
    COUNT(bn.stay_date)         AS nights_sold,
    COALESCE(SUM(bn.price), 0)  AS total_revenue,
    CASE
      WHEN COUNT(bn.stay_date) > 0
        THEN ROUND(SUM(bn.price) / COUNT(bn.stay_date), 2)
      ELSE 0.00
    END AS adr
  FROM properties p
  LEFT JOIN room_types rt ON rt.property_id = p.id
  LEFT JOIN bookings   b  ON b.room_type_id = rt.id AND b.status IN ('CONFIRMED', 'COMPLETED')
  LEFT JOIN booking_nights bn ON bn.booking_id = b.id
  GROUP BY p.id, p.name, p.city
),
prop_reviews AS (
  SELECT
    rt.property_id,
    ROUND(AVG(rv.rating), 2) AS avg_rating,
    COUNT(rv.id)             AS review_count
  FROM reviews rv
  JOIN bookings   b  ON b.id  = rv.booking_id
  JOIN room_types rt ON rt.id = b.room_type_id
  GROUP BY rt.property_id
)
SELECT
  RANK()       OVER (ORDER BY pr.total_revenue DESC) AS revenue_rank,
  DENSE_RANK() OVER (ORDER BY pr.total_revenue DESC) AS revenue_dense_rank,
  pr.property_id,
  pr.property_name,
  pr.city,
  pr.confirmed_bookings,
  pr.nights_sold,
  pr.total_revenue,
  CASE
    WHEN SUM(pr.total_revenue) OVER () > 0
      THEN ROUND((pr.total_revenue / SUM(pr.total_revenue) OVER ()) * 100, 2)
    ELSE 0.00
  END AS revenue_share_pct,
  pr.adr,
  COALESCE(rv.avg_rating, 0.00) AS avg_rating,
  COALESCE(rv.review_count, 0)  AS review_count
FROM prop_rev pr
LEFT JOIN prop_reviews rv ON rv.property_id = pr.property_id;

-- -----------------------------------------------------------------------------
-- 10. v_audit_summary (FR7)
--     Admin-friendly view of audit_logs joined with actor name and role.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_audit_summary AS
SELECT
  al.id         AS audit_id,
  al.table_name,
  al.record_id,
  al.action,
  al.changed_by AS actor_id,
  COALESCE(u.full_name, 'SYSTEM / DIRECT SQL') AS actor_name,
  COALESCE(u.role, 'SYSTEM')                   AS actor_role,
  al.old_data,
  al.new_data,
  al.changed_at
FROM audit_logs al
LEFT JOIN users u ON u.id = al.changed_by;


-- =============================================================================
-- SECTION 6: SCHEDULED EVENTS
-- =============================================================================

DELIMITER $$

-- Release expired 15-minute holds every minute
CREATE EVENT ev_expire_holds
ON SCHEDULE EVERY 1 MINUTE
DO
BEGIN
  DECLARE v_expired INT DEFAULT 0;
  CALL sp_expire_holds(v_expired);
END$$

-- Extend rolling 365-day room_availability window daily at 01:00
CREATE EVENT ev_extend_availability
ON SCHEDULE EVERY 1 DAY
STARTS (TIMESTAMP(CURRENT_DATE) + INTERVAL 1 DAY + INTERVAL 1 HOUR)
DO
BEGIN
  CALL sp_extend_availability(365);
END$$

-- Mark past checked-out CONFIRMED bookings as COMPLETED daily at 01:30
CREATE EVENT ev_complete_stays
ON SCHEDULE EVERY 1 DAY
STARTS (TIMESTAMP(CURRENT_DATE) + INTERVAL 1 DAY + INTERVAL 1 HOUR + INTERVAL 30 MINUTE)
DO
BEGIN
  DECLARE v_completed INT DEFAULT 0;
  CALL sp_complete_stays(v_completed);
END$$

-- Refresh pre-aggregated daily_property_stats every 5 minutes (last 7 days + next 30 days)
CREATE EVENT ev_refresh_daily_stats
ON SCHEDULE EVERY 5 MINUTE
DO
BEGIN
  CALL sp_refresh_daily_stats(
    DATE_SUB(CURDATE(), INTERVAL 7 DAY),
    DATE_ADD(CURDATE(), INTERVAL 30 DAY)
  );
END$$

DELIMITER ;

-- =============================================================================
-- Initial population of daily_property_stats from seeded historical/upcoming data
-- =============================================================================
CALL sp_refresh_daily_stats(
  DATE_SUB(CURDATE(), INTERVAL 90 DAY),
  DATE_ADD(CURDATE(), INTERVAL 35 DAY)
);
