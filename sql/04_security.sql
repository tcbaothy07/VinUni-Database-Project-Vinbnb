-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/04_security.sql
-- Author: Tran Cao Bao Thy
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Usage: run as root, after 01_schema.sql, 02_seed.sql and 03_objects.sql.
--   IMPORTANT: run this file again every time 03_objects.sql is re-run.
--   DROP PROCEDURE also deletes the EXECUTE grants on that procedure.
--
-- Contents:
--   1. Account procedures: register, log in, phone number, role and status
--   2. Five MySQL accounts, each with only the privileges it needs
--   3. SHOW GRANTS, to check the result
--
-- How it works:
--   Procedures and views run with the rights of the user who created them
--   (SQL SECURITY DEFINER, the MySQL default). So vinbnb_app can create a
--   booking by calling sp_create_booking, but cannot UPDATE bookings directly.
--
-- Known limits:
--   - Procedures trust the user id they receive. The web app must take that id
--     from the logged-in session, never from a form field or the URL.
--   - The passwords below are for DEVELOPMENT ONLY. Change them before any
--     real deployment, and do not commit the real ones to Git.
-- =============================================================================

USE vinbnb;

DROP PROCEDURE IF EXISTS sp_register_user;
DROP PROCEDURE IF EXISTS sp_get_login_user;
DROP PROCEDURE IF EXISTS sp_set_user_phone;
DROP PROCEDURE IF EXISTS sp_get_user_phone;
DROP PROCEDURE IF EXISTS sp_admin_update_user;

DELIMITER $$

-- =============================================================================
-- SECTION 1: ACCOUNT PROCEDURES
-- =============================================================================

-- -----------------------------------------------------------------------------
-- sp_register_user (FR1)
--   Creates an account. The role is always GUEST, so nobody can register
--   themselves as HOST or ADMIN. An admin changes the role afterwards.
--   p_password_hash must be a bcrypt hash made by Node.js, not a plain password.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_register_user(
  IN  p_full_name     VARCHAR(150),
  IN  p_email         VARCHAR(255),
  IN  p_password_hash VARCHAR(255),
  OUT p_user_id       BIGINT UNSIGNED
)
BEGIN
  -- 1062 = duplicate key, so the email is already registered
  DECLARE EXIT HANDLER FOR 1062
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'EMAIL_TAKEN: This email is already registered.';

  SET p_user_id = NULL;

  IF p_full_name IS NULL OR TRIM(p_full_name) = '' THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_NAME: full_name is required.';
  END IF;

  IF p_email IS NULL OR TRIM(p_email) NOT LIKE '_%@_%._%' THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_EMAIL: Email format is not valid.';
  END IF;

  -- A bcrypt hash has 60 characters and starts with $2a$, $2b$ or $2y$
  IF p_password_hash IS NULL
     OR CHAR_LENGTH(p_password_hash) <> 60
     OR LEFT(p_password_hash, 4) NOT IN ('$2a$', '$2b$', '$2y$') THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_PASSWORD_HASH: Expected a bcrypt hash.';
  END IF;

  INSERT INTO users (full_name, email, password_hash, role, status)
  VALUES (TRIM(p_full_name), LOWER(TRIM(p_email)), p_password_hash, 'GUEST', 'ACTIVE');

  SET p_user_id = LAST_INSERT_ID();
END$$

-- -----------------------------------------------------------------------------
-- sp_get_login_user (FR1)
--   Returns one ACTIVE account by exact email. Node.js then compares the typed
--   password with password_hash using bcrypt. This is the only way for
--   vinbnb_app to read a password hash: one account at a time.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_get_login_user(
  IN p_email VARCHAR(255)
)
READS SQL DATA
BEGIN
  SELECT id, full_name, email, password_hash, role
  FROM users
  WHERE email = LOWER(TRIM(p_email))
    AND status = 'ACTIVE';
END$$

-- -----------------------------------------------------------------------------
-- sp_set_user_phone
--   Encrypts and saves a phone number with AES-256-CBC (NULL removes it).
--   Same format as 02_seed.sql: 16 bytes of random IV + ciphertext.
--   p_key is the 32-byte key. Node.js reads it from an environment variable;
--   it is never stored in the database.
--   The seed data uses the development key UNHEX(SHA2('vinbnb-dev-only-key', 256)).
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_set_user_phone(
  IN p_user_id BIGINT UNSIGNED,
  IN p_phone   VARCHAR(20),
  IN p_key     VARBINARY(32)
)
BEGIN
  DECLARE v_iv       VARBINARY(16) DEFAULT RANDOM_BYTES(16);
  DECLARE v_old_mode VARCHAR(20)   DEFAULT @@SESSION.block_encryption_mode;

  IF p_phone IS NOT NULL AND p_phone NOT REGEXP '^[+]?[0-9]{8,15}$' THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_PHONE: Use 8 to 15 digits, with an optional + in front.';
  END IF;

  IF p_phone IS NOT NULL AND (p_key IS NULL OR LENGTH(p_key) <> 32) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'INVALID_KEY: The encryption key must be 32 bytes.';
  END IF;

  -- The MySQL default mode (ECB) is weak, so switch to CBC, then switch back
  SET SESSION block_encryption_mode = 'aes-256-cbc';

  UPDATE users
  SET phone_encrypted = IF(p_phone IS NULL, NULL,
                           CONCAT(v_iv, AES_ENCRYPT(p_phone, p_key, v_iv)))
  WHERE id = p_user_id
    AND status = 'ACTIVE';

  SET SESSION block_encryption_mode = v_old_mode;
END$$

-- -----------------------------------------------------------------------------
-- sp_get_user_phone
--   Decrypts a phone number. Only the account owner or an ADMIN may read it.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_get_user_phone(
  IN  p_actor_id BIGINT UNSIGNED,
  IN  p_user_id  BIGINT UNSIGNED,
  IN  p_key      VARBINARY(32),
  OUT p_phone    VARCHAR(20)
)
READS SQL DATA
BEGIN
  DECLARE v_actor_role VARCHAR(20);
  DECLARE v_encrypted  VARBINARY(255);
  DECLARE v_old_mode   VARCHAR(20) DEFAULT @@SESSION.block_encryption_mode;

  SET p_phone = NULL;

  SELECT role INTO v_actor_role
  FROM users
  WHERE id = p_actor_id AND status = 'ACTIVE';

  IF v_actor_role IS NULL OR (v_actor_role <> 'ADMIN' AND p_actor_id <> p_user_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only the account owner or an ADMIN can read this phone.';
  END IF;

  SELECT phone_encrypted INTO v_encrypted
  FROM users
  WHERE id = p_user_id;

  -- Bytes 1-16 are the IV, the rest is the encrypted phone number
  SET SESSION block_encryption_mode = 'aes-256-cbc';
  SET p_phone = CONVERT(
    AES_DECRYPT(SUBSTRING(v_encrypted, 17), p_key, LEFT(v_encrypted, 16)) USING utf8mb4
  );
  SET SESSION block_encryption_mode = v_old_mode;
END$$

-- -----------------------------------------------------------------------------
-- sp_admin_update_user (FR1, FR7)
--   An ADMIN changes the role and/or status of another account (NULL = keep).
--   trg_users_after_update writes the change to audit_logs.
-- -----------------------------------------------------------------------------
CREATE PROCEDURE sp_admin_update_user(
  IN p_admin_id BIGINT UNSIGNED,
  IN p_user_id  BIGINT UNSIGNED,
  IN p_role     ENUM('GUEST', 'HOST', 'ADMIN'),
  IN p_status   ENUM('ACTIVE', 'BLOCKED', 'DELETED')
)
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM users
    WHERE id = p_admin_id AND role = 'ADMIN' AND status = 'ACTIVE'
  ) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'UNAUTHORIZED: Only an ADMIN can change roles or account status.';
  END IF;

  -- Prevents the last admin from locking themselves out by mistake
  IF p_admin_id = p_user_id THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'SELF_UPDATE_BLOCKED: Admins cannot change their own role or status.';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM users WHERE id = p_user_id) THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'USER_NOT_FOUND: User does not exist.';
  END IF;

  SET @current_user_id = p_admin_id;

  UPDATE users
  SET role   = COALESCE(p_role, role),
      status = COALESCE(p_status, status)
  WHERE id = p_user_id;
END$$

DELIMITER ;


-- =============================================================================
-- SECTION 2: MYSQL ACCOUNTS AND GRANTS
--   '%' lets the accounts connect from other Docker containers.
--   The three accounts used by people are locked for 1 day after 5 wrong
--   passwords, and their password expires after 90 days. The app and CDC
--   accounts are not, because a lock there would take the whole website or
--   event pipeline down.
--   REQUIRE SSL: MySQL refuses unencrypted connections. vinbnb_cdc does not have
--   it yet, because the Debezium connector file does not set database.ssl.mode.
-- =============================================================================

DROP USER IF EXISTS
  'vinbnb_admin'@'%', 'vinbnb_app'@'%', 'vinbnb_analyst'@'%',
  'vinbnb_staff'@'%', 'vinbnb_cdc'@'%';

CREATE USER 'vinbnb_admin'@'%'   IDENTIFIED BY 'Dev_Admin_2026!'
  REQUIRE SSL
  PASSWORD EXPIRE INTERVAL 90 DAY FAILED_LOGIN_ATTEMPTS 5 PASSWORD_LOCK_TIME 1;
CREATE USER 'vinbnb_analyst'@'%' IDENTIFIED BY 'Dev_Analyst_2026!'
  REQUIRE SSL
  PASSWORD EXPIRE INTERVAL 90 DAY FAILED_LOGIN_ATTEMPTS 5 PASSWORD_LOCK_TIME 1;
CREATE USER 'vinbnb_staff'@'%'   IDENTIFIED BY 'Dev_Staff_2026!'
  REQUIRE SSL
  PASSWORD EXPIRE INTERVAL 90 DAY FAILED_LOGIN_ATTEMPTS 5 PASSWORD_LOCK_TIME 1;
CREATE USER 'vinbnb_app'@'%'     IDENTIFIED BY 'Dev_App_2026!'
  REQUIRE SSL;
CREATE USER 'vinbnb_cdc'@'%'     IDENTIFIED BY 'Dev_Cdc_2026!';

-- -----------------------------------------------------------------------------
-- 1. vinbnb_admin: everything inside the vinbnb schema, nothing outside it
-- -----------------------------------------------------------------------------
GRANT ALL PRIVILEGES ON vinbnb.* TO 'vinbnb_admin'@'%';

-- -----------------------------------------------------------------------------
-- 2. vinbnb_app: the Node.js web app and event consumer
--    All changes to bookings, payments and inventory go through procedures.
-- -----------------------------------------------------------------------------
-- Accounts
GRANT EXECUTE ON PROCEDURE vinbnb.sp_register_user          TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_get_login_user         TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_set_user_phone         TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_get_user_phone         TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_admin_update_user      TO 'vinbnb_app'@'%';
-- Guest actions
GRANT EXECUTE ON PROCEDURE vinbnb.sp_search_available_stays TO 'vinbnb_app'@'%';
GRANT EXECUTE ON FUNCTION  vinbnb.fn_is_stay_available      TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_create_booking         TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_confirm_payment        TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_cancel_booking         TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_submit_review          TO 'vinbnb_app'@'%';
-- Host actions
GRANT EXECUTE ON PROCEDURE vinbnb.sp_upsert_property        TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_delete_property        TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_upsert_room_type       TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_set_property_amenity   TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_add_room               TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_set_nightly_price      TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_set_room_closed        TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_delete_room_type       TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_update_room            TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_delete_room            TO 'vinbnb_app'@'%';
-- Admin actions on the shared amenity list
GRANT EXECUTE ON PROCEDURE vinbnb.sp_upsert_amenity         TO 'vinbnb_app'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_delete_amenity         TO 'vinbnb_app'@'%';
-- Read-only: catalog, booking pages, host calendar
GRANT SELECT ON vinbnb.v_property_catalog TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_booking_detail   TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.room_types         TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.rooms              TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.amenities          TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.property_amenities TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.reviews            TO 'vinbnb_app'@'%';
GRANT SELECT (room_id, stay_date, price, status)
  ON vinbnb.room_availability TO 'vinbnb_app'@'%';
-- Read-only: admin page (user list without password or phone, audit log)
GRANT SELECT (id, full_name, email, role, status, created_at)
  ON vinbnb.users TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_audit_summary    TO 'vinbnb_app'@'%';
-- Read-only: dashboard
GRANT SELECT ON vinbnb.v_report_daily_revenue          TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_report_daily_property_revenue TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_report_monthly_revenue        TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_report_annual_revenue         TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_report_occupancy_adr          TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_report_cancellation_rate      TO 'vinbnb_app'@'%';
GRANT SELECT ON vinbnb.v_report_top_properties         TO 'vinbnb_app'@'%';
-- Kafka consumer: remembers which events were already processed
GRANT SELECT, INSERT ON vinbnb.consumer_inbox TO 'vinbnb_app'@'%';

-- -----------------------------------------------------------------------------
-- 3. vinbnb_analyst: reporting views only (no names, emails or raw bookings)
-- -----------------------------------------------------------------------------
GRANT SELECT ON vinbnb.v_report_daily_revenue          TO 'vinbnb_analyst'@'%';
GRANT SELECT ON vinbnb.v_report_daily_property_revenue TO 'vinbnb_analyst'@'%';
GRANT SELECT ON vinbnb.v_report_monthly_revenue        TO 'vinbnb_analyst'@'%';
GRANT SELECT ON vinbnb.v_report_annual_revenue         TO 'vinbnb_analyst'@'%';
GRANT SELECT ON vinbnb.v_report_occupancy_adr          TO 'vinbnb_analyst'@'%';
GRANT SELECT ON vinbnb.v_report_cancellation_rate      TO 'vinbnb_analyst'@'%';
GRANT SELECT ON vinbnb.v_report_top_properties         TO 'vinbnb_analyst'@'%';

-- -----------------------------------------------------------------------------
-- 4. vinbnb_staff: users without password or phone, catalog through procedures
--    The procedures check that the given host owns the property. MySQL cannot
--    check which person is using this shared account, so give it only to
--    trusted staff.
-- -----------------------------------------------------------------------------
GRANT SELECT (id, full_name, email, role, status, created_at)
  ON vinbnb.users TO 'vinbnb_staff'@'%';
GRANT SELECT ON vinbnb.v_property_catalog TO 'vinbnb_staff'@'%';
GRANT SELECT ON vinbnb.room_types         TO 'vinbnb_staff'@'%';
GRANT SELECT ON vinbnb.rooms              TO 'vinbnb_staff'@'%';
GRANT SELECT ON vinbnb.amenities          TO 'vinbnb_staff'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_upsert_property      TO 'vinbnb_staff'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_upsert_room_type     TO 'vinbnb_staff'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_set_property_amenity TO 'vinbnb_staff'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_add_room             TO 'vinbnb_staff'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_set_nightly_price    TO 'vinbnb_staff'@'%';
GRANT EXECUTE ON PROCEDURE vinbnb.sp_set_room_closed      TO 'vinbnb_staff'@'%';

-- -----------------------------------------------------------------------------
-- 5. vinbnb_cdc: Debezium only
--    These four privileges are server-wide in MySQL, so they need ON *.*
--    The binary log contains changes from every table, not only the outbox,
--    so this password must be protected as carefully as the admin one.
-- -----------------------------------------------------------------------------
GRANT REPLICATION SLAVE, REPLICATION CLIENT, RELOAD, SHOW DATABASES
  ON *.* TO 'vinbnb_cdc'@'%';
GRANT SELECT ON vinbnb.outbox_events TO 'vinbnb_cdc'@'%';


-- =============================================================================
-- SECTION 3: CHECK THE RESULT
-- =============================================================================
SHOW GRANTS FOR 'vinbnb_admin'@'%';
SHOW GRANTS FOR 'vinbnb_app'@'%';
SHOW GRANTS FOR 'vinbnb_analyst'@'%';
SHOW GRANTS FOR 'vinbnb_staff'@'%';
SHOW GRANTS FOR 'vinbnb_cdc'@'%';
