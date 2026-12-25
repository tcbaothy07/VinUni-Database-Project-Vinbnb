-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/07_demo_injection.sql
-- Author: Tran Cao Bao Thy
-- Description:
--   SQL injection shown side by side: the same input in an unsafe query and in
--   a safe one. Demo only: the unsafe way is not used anywhere in Vinbnb.
--   It only reads data.
--
-- Usage:
--     docker compose exec -T mysql mysql -uroot -p'Dev_Root_2026!' -t vinbnb < sql/07_demo_injection.sql
-- =============================================================================

USE vinbnb;

-- What an attacker types into the e-mail box of the log-in form
SET @input = "' OR 1=1 -- ";

-- -----------------------------------------------------------------------------
-- UNSAFE: the input is glued into the SQL text
-- -----------------------------------------------------------------------------
SET @unsafe = CONCAT("SELECT id, email, role FROM users WHERE email = '", @input, "'");

-- The quote closes the text early, OR 1=1 is true for every row, and -- hides the rest
SELECT @unsafe AS unsafe_sql_text;

PREPARE stmt FROM @unsafe;
EXECUTE stmt;                  -- returns EVERY user
DEALLOCATE PREPARE stmt;

-- -----------------------------------------------------------------------------
-- SAFE: a placeholder. MySQL reads the SQL first and gets the input separately,
-- so the input can only be a value. Vinbnb does this in web/src/db/mysql.js.
-- -----------------------------------------------------------------------------
PREPARE stmt FROM 'SELECT COUNT(*) AS users_found_with_placeholder FROM users WHERE email = ?';
EXECUTE stmt USING @input;     -- 0: no user has this strange e-mail
DEALLOCATE PREPARE stmt;

-- -----------------------------------------------------------------------------
-- SAFE: the stored procedure used by the log-in page. Returns no row.
-- -----------------------------------------------------------------------------
CALL sp_get_login_user(@input);
