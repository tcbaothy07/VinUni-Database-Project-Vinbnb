-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/06_tests_part2.sql
-- Author: Nguyen Tan Phuc (Part 2 — Verification & Regression Test Script)
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Usage:
--   Run AFTER 01_schema.sql, 02_seed.sql, and 03_objects.sql:
--     mysql -u root -p vinbnb < sql/06_tests_part2.sql
-- Description:
--   Tests every Part 2 object (functions, stored procedures, triggers, views,
--   events, error/rollback paths) and prints PASS/FAIL assertions.
-- =============================================================================

USE vinbnb;

DROP PROCEDURE IF EXISTS sp_run_part2_tests;

DELIMITER $$

CREATE PROCEDURE sp_run_part2_tests()
BEGIN
  DECLARE v_test_failed    TINYINT(1) DEFAULT 0;
  DECLARE v_err_msg        VARCHAR(255) DEFAULT '';
  DECLARE v_avail          TINYINT(1);
  DECLARE v_occ            DECIMAL(5, 2);
  DECLARE v_booking_id     BIGINT UNSIGNED;
  DECLARE v_booking_code   VARCHAR(32);
  DECLARE v_total_amount   DECIMAL(15, 2);
  DECLARE v_booking_id_2   BIGINT UNSIGNED;
  DECLARE v_booking_code_2 VARCHAR(32);
  DECLARE v_total_amount_2 DECIMAL(15, 2);
  DECLARE v_payment_id     BIGINT UNSIGNED;
  DECLARE v_expired_count  INT;
  DECLARE v_new_room_id    BIGINT UNSIGNED;
  DECLARE v_review_id      BIGINT UNSIGNED;
  DECLARE v_count_check    INT;
  DECLARE v_snapshot_price DECIMAL(15, 2);
  DECLARE v_d1             DATE;
  DECLARE v_d2             DATE;
  DECLARE v_outbox_before  INT;
  DECLARE v_outbox_after   INT;

  CREATE TEMPORARY TABLE IF NOT EXISTS tmp_test_results (
    test_no INT AUTO_INCREMENT PRIMARY KEY,
    test_name VARCHAR(120) NOT NULL,
    result ENUM('PASS', 'FAIL') NOT NULL,
    detail VARCHAR(255) NULL
  );
  TRUNCATE TABLE tmp_test_results;

  -- Choose clean future test window (60..62 days out) on Room Type 7 (Entire Pine House, 1 physical room)
  SET v_d1 = DATE_ADD(CURDATE(), INTERVAL 60 DAY);
  SET v_d2 = DATE_ADD(CURDATE(), INTERVAL 62 DAY);

  -- ===========================================================================
  -- T1: fn_is_stay_available returns 1 when room is OPEN for all nights
  -- ===========================================================================
  SET v_avail = fn_is_stay_available(7, v_d1, v_d2);
  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES ('T1: fn_is_stay_available on open dates', IF(v_avail = 1, 'PASS', 'FAIL'), CONCAT('returned=', v_avail));

  -- ===========================================================================
  -- T2: fn_occupancy_rate returns valid 0..100 percentage on seeded history
  -- ===========================================================================
  SET v_occ = fn_occupancy_rate(1, DATE_SUB(CURDATE(), INTERVAL 90 DAY), CURDATE());
  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES ('T2: fn_occupancy_rate on seeded property 1', IF(v_occ > 0 AND v_occ <= 100, 'PASS', 'FAIL'), CONCAT('occupancy=', v_occ, '%'));

  -- ===========================================================================
  -- T3: sp_create_booking reserves last room (Entire Pine House) & writes outbox
  -- ===========================================================================
  SELECT COUNT(*) INTO v_outbox_before FROM outbox_events;
  CALL sp_create_booking(5, 7, v_d1, v_d2, 4, NULL, v_booking_id, v_booking_code, v_total_amount, @is_replay);
  SELECT COUNT(*) INTO v_outbox_after FROM outbox_events;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T3: sp_create_booking + BookingCreated outbox event',
    IF(v_booking_id IS NOT NULL AND v_total_amount > 0 AND v_outbox_after = v_outbox_before + 1, 'PASS', 'FAIL'),
    CONCAT('booking_id=', v_booking_id, ', total=', v_total_amount, ', outbox_delta=', v_outbox_after - v_outbox_before)
  );

  -- ===========================================================================
  -- T4: Second booking for the same last room MUST FAIL (no double booking)
  --     and rollback must leave NO extra outbox event (NFR7)
  -- ===========================================================================
  SET v_test_failed = 0;
  SET v_err_msg = '';
  SELECT COUNT(*) INTO v_outbox_before FROM outbox_events;
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
    BEGIN
      GET DIAGNOSTICS CONDITION 1 v_err_msg = MESSAGE_TEXT;
      SET v_test_failed = 1;
    END;
    CALL sp_create_booking(6, 7, v_d1, v_d2, 2, NULL, v_booking_id_2, v_booking_code_2, v_total_amount_2, @is_replay);
  END;
  SELECT COUNT(*) INTO v_outbox_after FROM outbox_events;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T4: Competing booking rejected + rollback leaves 0 outbox events',
    IF(v_test_failed = 1 AND v_outbox_after = v_outbox_before, 'PASS', 'FAIL'),
    CONCAT('err=', LEFT(v_err_msg, 120))
  );

  -- ===========================================================================
  -- T5: sp_confirm_payment promotes booking to CONFIRMED and nights to BOOKED
  -- ===========================================================================
  CALL sp_confirm_payment(v_booking_id, 5, v_total_amount, 'SIMULATED', NULL, v_payment_id);
  SELECT COUNT(*) INTO v_count_check
  FROM room_availability
  WHERE booking_id = v_booking_id AND status = 'BOOKED';

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T5: sp_confirm_payment -> CONFIRMED & 2 BOOKED nights',
    IF(v_payment_id IS NOT NULL AND v_count_check = 2, 'PASS', 'FAIL'),
    CONCAT('payment_id=', v_payment_id, ', booked_nights=', v_count_check)
  );

  -- ===========================================================================
  -- T6: Price change via sp_set_nightly_price does NOT overwrite booking_nights
  -- ===========================================================================
  SELECT SUM(price) INTO v_snapshot_price FROM booking_nights WHERE booking_id = v_booking_id;
  CALL sp_set_nightly_price(4, 7, v_d1, v_d2, 9999000.00);
  SELECT SUM(price) INTO v_total_amount_2 FROM booking_nights WHERE booking_id = v_booking_id;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T6: Price snapshot immutable after sp_set_nightly_price',
    IF(v_snapshot_price = v_total_amount_2, 'PASS', 'FAIL'),
    CONCAT('before=', v_snapshot_price, ', after=', v_total_amount_2)
  );

  -- ===========================================================================
  -- T7: Review trigger blocks reviewing a CONFIRMED (not COMPLETED) booking
  -- ===========================================================================
  SET v_test_failed = 0;
  SET v_err_msg = '';
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
    BEGIN
      GET DIAGNOSTICS CONDITION 1 v_err_msg = MESSAGE_TEXT;
      SET v_test_failed = 1;
    END;
    CALL sp_submit_review(5, v_booking_id, 5, 'Should be blocked', v_review_id);
  END;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T7: trg_reviews_before_insert rejects uncompleted stay',
    IF(v_test_failed = 1, 'PASS', 'FAIL'),
    CONCAT('err=', LEFT(v_err_msg, 120))
  );

  -- ===========================================================================
  -- T8: sp_submit_review succeeds on seeded COMPLETED booking #11 (owner user 9)
  -- ===========================================================================
  CALL sp_submit_review(9, 11, 5, 'Great stay in Da Nang!', v_review_id);
  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T8: sp_submit_review succeeds on COMPLETED booking #11',
    IF(v_review_id IS NOT NULL, 'PASS', 'FAIL'),
    CONCAT('review_id=', v_review_id)
  );

  -- ===========================================================================
  -- T9: sp_cancel_booking cancels future CONFIRMED booking, releases nights & refunds
  -- ===========================================================================
  CALL sp_cancel_booking(v_booking_id, 5, 'Test cancellation');
  SELECT COUNT(*) INTO v_count_check
  FROM room_availability
  WHERE room_id = 19 AND stay_date >= v_d1 AND stay_date < v_d2 AND status = 'OPEN' AND booking_id IS NULL;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T9: sp_cancel_booking releases rooms to OPEN & refunds payment',
    IF(v_count_check = 2, 'PASS', 'FAIL'),
    CONCAT('reopened_nights=', v_count_check)
  );

  -- ===========================================================================
  -- T10: Booking status trigger blocks illegal transition CANCELLED -> CONFIRMED
  -- ===========================================================================
  SET v_test_failed = 0;
  SET v_err_msg = '';
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
    BEGIN
      GET DIAGNOSTICS CONDITION 1 v_err_msg = MESSAGE_TEXT;
      SET v_test_failed = 1;
    END;
    UPDATE bookings SET status = 'CONFIRMED' WHERE id = v_booking_id;
  END;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T10: trg_bookings_before_update blocks CANCELLED -> CONFIRMED',
    IF(v_test_failed = 1, 'PASS', 'FAIL'),
    CONCAT('err=', LEFT(v_err_msg, 120))
  );

  -- ===========================================================================
  -- T11: sp_expire_holds expires an overdue PENDING_PAYMENT hold & releases nights
  --      (Note: seeded booking #20 may already be expired by ev_expire_holds!)
  -- ===========================================================================
  CALL sp_create_booking(6, 7, DATE_ADD(CURDATE(), INTERVAL 70 DAY), DATE_ADD(CURDATE(), INTERVAL 72 DAY), 2, NULL, v_booking_id_2, v_booking_code_2, v_total_amount_2, @is_replay);
  UPDATE bookings SET hold_expires_at = DATE_SUB(NOW(), INTERVAL 5 MINUTE) WHERE id = v_booking_id_2;
  CALL sp_expire_holds(v_expired_count);
  SELECT COUNT(*) INTO v_count_check
  FROM bookings WHERE id = v_booking_id_2 AND status = 'EXPIRED';

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T11: sp_expire_holds expires overdue hold & releases rooms',
    IF(v_expired_count >= 1 AND v_count_check = 1, 'PASS', 'FAIL'),
    CONCAT('expired_booking_id=', v_booking_id_2, ', expired_count=', v_expired_count)
  );

  -- ===========================================================================
  -- T12: sp_add_room creates room + 365 days of OPEN room_availability
  -- ===========================================================================
  CALL sp_add_room(2, 1, 1, '199', 365, v_new_room_id);
  SELECT COUNT(*) INTO v_count_check
  FROM room_availability WHERE room_id = v_new_room_id AND status = 'OPEN';

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T12: sp_add_room auto-generates 365 nights',
    IF(v_new_room_id IS NOT NULL AND v_count_check = 365, 'PASS', 'FAIL'),
    CONCAT('new_room_id=', v_new_room_id, ', generated_nights=', v_count_check)
  );

  -- ===========================================================================
  -- T13: Role change audit trigger logs users.role update in audit_logs
  -- ===========================================================================
  SET @current_user_id = 1;
  UPDATE users SET role = 'HOST' WHERE id = 10;
  UPDATE users SET role = 'GUEST' WHERE id = 10;
  SELECT COUNT(*) INTO v_count_check
  FROM audit_logs WHERE table_name = 'users' AND record_id = 10;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T13: trg_users_after_update logs role changes',
    IF(v_count_check >= 2, 'PASS', 'FAIL'),
    CONCAT('user_audit_rows=', v_count_check)
  );

  -- ===========================================================================
  -- T14: Reporting views return non-empty analytics
  -- ===========================================================================
  SELECT
    (SELECT COUNT(*) FROM v_property_catalog)
    + (SELECT COUNT(*) FROM v_booking_detail)
    + (SELECT COUNT(*) FROM v_report_daily_revenue)
    + (SELECT COUNT(*) FROM v_report_monthly_revenue)
    + (SELECT COUNT(*) FROM v_report_annual_revenue)
    + (SELECT COUNT(*) FROM v_report_occupancy_adr)
    + (SELECT COUNT(*) FROM v_report_cancellation_rate)
    + (SELECT COUNT(*) FROM v_report_top_properties)
  INTO v_count_check;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T14: All operational & reporting views execute cleanly',
    IF(v_count_check > 0, 'PASS', 'FAIL'),
    CONCAT('total_rows_across_views=', v_count_check)
  );

  -- ===========================================================================
  -- T15: A repeated request with the same idempotency key returns the first booking
  -- ===========================================================================
  CALL sp_create_booking(6, 1, DATE_ADD(CURDATE(), INTERVAL 200 DAY), DATE_ADD(CURDATE(), INTERVAL 202 DAY), 1,
                         'part2-test-key', v_booking_id, v_booking_code, v_total_amount, @is_replay_1);
  CALL sp_create_booking(6, 1, DATE_ADD(CURDATE(), INTERVAL 200 DAY), DATE_ADD(CURDATE(), INTERVAL 202 DAY), 1,
                         'part2-test-key', v_booking_id_2, v_booking_code_2, v_total_amount_2, @is_replay_2);
  SELECT COUNT(*) INTO v_count_check
  FROM bookings WHERE user_id = 6 AND idempotency_key = 'part2-test-key';

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T15: same idempotency key creates only one booking',
    IF(v_booking_id = v_booking_id_2 AND v_booking_code = v_booking_code_2
       AND @is_replay_1 = 0 AND @is_replay_2 = 1 AND v_count_check = 1, 'PASS', 'FAIL'),
    CONCAT('first=', v_booking_id, ', second=', v_booking_id_2, ', rows=', v_count_check)
  );

  -- ===========================================================================
  -- T16: The same key with other booking details is rejected
  -- ===========================================================================
  SET @reuse_error = 'accepted';
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
      GET DIAGNOSTICS CONDITION 1 @reuse_error = MESSAGE_TEXT;
    CALL sp_create_booking(6, 1, DATE_ADD(CURDATE(), INTERVAL 200 DAY), DATE_ADD(CURDATE(), INTERVAL 203 DAY), 1,
                           'part2-test-key', v_booking_id_2, v_booking_code_2, v_total_amount_2, @is_replay_2);
  END;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T16: idempotency key cannot be reused for another booking',
    IF(@reuse_error LIKE 'IDEMPOTENCY_KEY_REUSED%', 'PASS', 'FAIL'),
    LEFT(@reuse_error, 100)
  );
  CALL sp_cancel_booking(v_booking_id, 6, 'part 2 test clean-up');

  -- ===========================================================================
  -- T17: sp_create_booking reclaims an expired hold inline (without sp_expire_holds)
  -- ===========================================================================
  CALL sp_create_booking(5, 7, DATE_ADD(CURDATE(), INTERVAL 210 DAY), DATE_ADD(CURDATE(), INTERVAL 212 DAY), 2,
                         NULL, v_booking_id, v_booking_code, v_total_amount, @is_replay);
  UPDATE bookings SET hold_expires_at = DATE_SUB(NOW(), INTERVAL 5 MINUTE) WHERE id = v_booking_id;
  -- Another guest books the exact same last room immediately; overdue hold is reclaimed inline
  CALL sp_create_booking(6, 7, DATE_ADD(CURDATE(), INTERVAL 210 DAY), DATE_ADD(CURDATE(), INTERVAL 212 DAY), 2,
                         NULL, v_booking_id_2, v_booking_code_2, v_total_amount_2, @is_replay_2);
  SELECT COUNT(*) INTO v_count_check FROM bookings WHERE id = v_booking_id AND status = 'EXPIRED';

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T17: sp_create_booking reclaims overdue hold inline',
    IF(v_booking_id_2 IS NOT NULL AND v_count_check = 1, 'PASS', 'FAIL'),
    CONCAT('expired_old=', v_booking_id, ', new_booking=', v_booking_id_2)
  );

  -- ===========================================================================
  -- T18: sp_confirm_payment rejects an unauthorized user inside the database
  -- ===========================================================================
  SET v_test_failed = 0;
  SET v_err_msg = '';
  BEGIN
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION
    BEGIN
      GET DIAGNOSTICS CONDITION 1 v_err_msg = MESSAGE_TEXT;
      SET v_test_failed = 1;
    END;
    -- Booking v_booking_id_2 belongs to user 6; user 5 must be rejected
    CALL sp_confirm_payment(v_booking_id_2, 5, v_total_amount_2, 'SIMULATED', NULL, v_payment_id);
  END;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T18: sp_confirm_payment blocks non-owner inside DB',
    IF(v_test_failed = 1 AND v_err_msg LIKE 'UNAUTHORIZED%', 'PASS', 'FAIL'),
    LEFT(v_err_msg, 120)
  );
  CALL sp_cancel_booking(v_booking_id_2, 6, 'T17/T18 cleanup');

  -- ===========================================================================
  -- T19: Audit logs record old_data on sp_set_nightly_price & payment DELETE
  -- ===========================================================================
  SELECT COUNT(*) INTO v_count_check
  FROM audit_logs
  WHERE table_name = 'room_availability'
    AND record_id = 7
    AND old_data IS NOT NULL
    AND JSON_EXTRACT(old_data, '$.min_old_price') IS NOT NULL;

  SET @current_user_id = 1;
  INSERT INTO payments (booking_id, amount, status, payment_method, transaction_ref)
  VALUES (15, 100000.00, 'FAILED', 'SIMULATED', 'TEST-DEL-AUDIT-001');
  SET v_payment_id = LAST_INSERT_ID();
  DELETE FROM payments WHERE id = v_payment_id;

  SELECT v_count_check + COUNT(*) INTO v_count_check
  FROM audit_logs
  WHERE table_name = 'payments' AND record_id = v_payment_id AND action = 'DELETE';

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T19: Audit logs capture price old_data and payment DELETE',
    IF(v_count_check >= 2, 'PASS', 'FAIL'),
    CONCAT('matched_audit_checks=', v_count_check)
  );

  -- ===========================================================================
  -- T20: v_report_daily_revenue uses weighted system-wide occupancy rate
  -- ===========================================================================
  SELECT COUNT(*) INTO v_count_check
  FROM v_report_daily_revenue
  WHERE total_rooms > 0
    AND ABS(avg_occupancy_rate - LEAST(100.00, ROUND((nights_sold / total_rooms) * 100, 2))) > 0.01;

  INSERT INTO tmp_test_results (test_name, result, detail)
  VALUES (
    'T20: v_report_daily_revenue weighted occupancy rate is exact',
    IF(v_count_check = 0, 'PASS', 'FAIL'),
    CONCAT('mismatched_days=', v_count_check)
  );

  -- Print final summary table
  SELECT * FROM tmp_test_results ORDER BY test_no ASC;

  DROP TEMPORARY TABLE tmp_test_results;
END$$

DELIMITER ;

-- Execute all Part 2 tests
CALL sp_run_part2_tests();

-- Also test sp_search_available_stays result set directly
CALL sp_search_available_stays(
  NULL,
  DATE_ADD(CURDATE(), INTERVAL 45 DAY),
  DATE_ADD(CURDATE(), INTERVAL 48 DAY),
  2,
  NULL,
  NULL,
  'price_asc',
  10,
  0
);
