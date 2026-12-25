#!/usr/bin/env bash
# =============================================================================
# Vinbnb: Hotel Booking & Property Management System
# File: sql/06_tests_security.sh
# Author: Tran Cao Bao Thy
# Description:
#   Security tests for NFR2. Logs in as each MySQL account, runs one statement
#   and compares the MySQL error number with the expected one.
#
# Usage: from the project folder, while MySQL is running (Git Bash on Windows):
#     bash sql/06_tests_security.sh
#   Without Docker, set the client yourself, for example:
#     MYSQL_CMD="mysql -h127.0.0.1 -P3307" bash sql/06_tests_security.sh
#
# Expected results:
#   OK    the statement is allowed
#   1142  no privilege on this table          1143  no privilege on this column
#   1370  no EXECUTE on this procedure        1227  no server-wide privilege
#   1044  no access to this database          1045  log-in refused
#   1644  stopped by a rule inside a procedure (the text is checked as well)
#
# Safe to repeat: with correct grants no test changes data. Statements that must be denied use
# "WHERE id = 0", so they would change nothing even if a grant were wrong.
# =============================================================================

MYSQL_CMD="${MYSQL_CMD:-docker compose exec -T mysql mysql -h127.0.0.1}"
KEY="UNHEX(SHA2('vinbnb-dev-only-key', 256))"   # development key of 02_seed.sql
passed=0
failed=0

password_of() {
  case "$1" in
    admin)   echo 'Dev_Admin_2026!' ;;
    app)     echo 'Dev_App_2026!' ;;
    analyst) echo 'Dev_Analyst_2026!' ;;
    staff)   echo 'Dev_Staff_2026!' ;;
    cdc)     echo 'Dev_Cdc_2026!' ;;
  esac
}

# run ACCOUNT SQL [client options]: prints the output of the statement
run() {
  local account="$1" sql="$2"
  shift 2
  $MYSQL_CMD "-uvinbnb_$account" "-p$(password_of "$account")" "$@" vinbnb -N -e "$sql" 2>&1 </dev/null \
    | grep -v 'Using a password'
}

report() { # report RESULT ACCOUNT EXPECTED ACTUAL NAME
  printf '%-4s  %-8s expected %-5s got %-5s  %s\n' "$1" "$2" "$3" "$4" "$5"
  if [ "$1" = PASS ]; then passed=$((passed + 1)); else failed=$((failed + 1)); fi
}

# check ACCOUNT EXPECTED SQL [TEXT]: EXPECTED is OK or an error number.
# TEXT, if given, must appear in the output.
check() {
  local account="$1" expected="$2" sql="$3" text="${4:-}" output actual result=PASS
  output=$(run "$account" "$sql")
  actual=$(echo "$output" | sed -n 's/^ERROR \([0-9]*\).*/\1/p' | head -1)
  actual="${actual:-OK}"
  [ "$actual" = "$expected" ] || result=FAIL
  case "$output" in *"$text"*) ;; *) result=FAIL ;; esac
  report "$result" "$account" "$expected" "$actual" "$sql"
  [ "$result" = PASS ] || echo "      output: $(echo "$output" | head -2)"
}

# value ACCOUNT EXPECTED SQL NAME: compares the returned value
value() {
  local actual
  actual=$(run "$1" "$3" | tail -1)
  if [ "$actual" = "$2" ]; then report PASS "$1" "$2" "$actual" "$4"
  else report FAIL "$1" "$2" "$(echo "$actual" | cut -c1-60)" "$4"; fi
}

if ! run app 'SELECT 1' | grep -qx 1; then
  echo "Cannot log in as vinbnb_app. Is MySQL running, and was 04_security.sql loaded?"
  run app 'SELECT 1'
  exit 1
fi

echo "== 1. vinbnb_app: reads allowed views, changes data only through procedures"
check app OK   "SELECT COUNT(*) FROM v_property_catalog"
check app OK   "SELECT COUNT(*) FROM v_booking_detail"
check app OK   "SELECT id, email, role FROM users LIMIT 1"
check app 1644 "CALL sp_create_booking(0, 1, CURDATE(), CURDATE() + INTERVAL 1 DAY, 1, NULL, @a, @b, @c, @d)" USER_NOT_ACTIVE
check app 1142 "UPDATE bookings SET status = 'CONFIRMED' WHERE id = 0"
check app 1142 "UPDATE room_availability SET status = 'OPEN' WHERE room_id = 0"
check app 1142 "INSERT INTO payments (booking_id, amount) VALUES (0, 0)"
check app 1142 "UPDATE users SET role = 'ADMIN' WHERE id = 0"
check app 1142 "DELETE FROM audit_logs WHERE id = 0"
check app 1142 "SELECT * FROM audit_logs LIMIT 1"
check app 1143 "SELECT password_hash FROM users LIMIT 1"
check app 1143 "SELECT phone_encrypted FROM users LIMIT 1"
check app 1142 "DROP TABLE no_such_table"
check app 1370 "CALL sp_refresh_daily_stats(CURDATE(), CURDATE())"

echo "== 2. vinbnb_analyst: reporting views only"
check analyst OK   "SELECT COUNT(*) FROM v_report_monthly_revenue"
check analyst OK   "SELECT COUNT(*) FROM v_report_top_properties"
check analyst 1142 "SELECT * FROM users LIMIT 1"
check analyst 1142 "SELECT * FROM bookings LIMIT 1"
check analyst 1142 "SELECT * FROM v_booking_detail LIMIT 1"
check analyst 1142 "UPDATE daily_property_stats SET revenue = 0 WHERE property_id = 0"
check analyst 1370 "CALL sp_cancel_booking(0, 0, NULL)"

echo "== 3. vinbnb_staff: users without secrets, catalog through procedures"
check staff OK   "SELECT id, full_name, email FROM users LIMIT 1"
check staff 1143 "SELECT password_hash FROM users LIMIT 1"
check staff 1143 "SELECT phone_encrypted FROM users LIMIT 1"
check staff 1142 "SELECT * FROM payments LIMIT 1"
check staff 1142 "UPDATE room_types SET base_price = 1 WHERE id = 0"
check staff 1370 "CALL sp_confirm_payment(0, 0, 0, NULL, NULL, @p)"
check staff 1644 "CALL sp_set_nightly_price(2, 7, CURDATE(), CURDATE(), 1)" UNAUTHORIZED

echo "== 4. vinbnb_cdc: the outbox only"
check cdc OK   "SELECT COUNT(*) FROM outbox_events"
check cdc 1142 "SELECT * FROM users LIMIT 1"
check cdc 1142 "SELECT * FROM bookings LIMIT 1"
check cdc 1142 "DELETE FROM outbox_events WHERE event_id = ''"
check cdc 1142 "INSERT INTO consumer_inbox (consumer_name, event_id) VALUES ('', '')"

echo "== 5. vinbnb_admin: everything in vinbnb, nothing outside it"
check admin OK   "SELECT COUNT(*) FROM bookings"
check admin 1142 "SELECT COUNT(*) FROM mysql.user"
check admin 1227 "DROP USER 'no_such_user'@'%'"

echo "== 6. RBAC: rules inside the procedures (user 1 = ADMIN, 2 = HOST, 5 to 8 = GUEST)"
check app 1644 "CALL sp_admin_update_user(5, 6, 'ADMIN', NULL)" UNAUTHORIZED
check app 1644 "CALL sp_admin_update_user(2, 6, 'ADMIN', NULL)" UNAUTHORIZED
check app 1644 "CALL sp_get_user_phone(5, 8, $KEY, @p)" UNAUTHORIZED
check app 1644 "CALL sp_cancel_booking(15, 6, NULL)" UNAUTHORIZED
check app 1644 "CALL sp_confirm_payment(20, 5, 1, NULL, NULL, @p)" UNAUTHORIZED
check app 1644 "CALL sp_add_room(2, 7, 4, 'X', 1, @r)" UNAUTHORIZED
check app 1644 "CALL sp_submit_review(5, 11, 5, NULL, @r)" UNAUTHORIZED_REVIEW

echo "== 7. Stored secrets"
value admin 0 "SELECT COUNT(*) FROM users WHERE password_hash NOT LIKE '\$2_\$10\$%' OR LENGTH(password_hash) <> 60" \
  "passwords that are not a bcrypt hash"
value admin 0 "SELECT COUNT(phone_encrypted) - COUNT(DISTINCT LEFT(phone_encrypted, 16)) FROM users" \
  "phone numbers that share an IV"
value app 0900000008 "CALL sp_get_user_phone(8, 8, $KEY, @p); SELECT @p" "the right key reads the phone number"
value app 0 "CALL sp_get_user_phone(8, 8, UNHEX(SHA2('wrong key', 256)), @p); SELECT COALESCE(@p = '0900000008', 0)" \
  "a wrong key reads the phone number (0 = no)"
check app 1644 "CALL sp_register_user('Test', 'plain@example.com', 'Vinbnb@123', @u)" INVALID_PASSWORD_HASH

echo "== 8. SQL injection: the text is treated as data, not as SQL"
value app "" "CALL sp_get_login_user('\\' OR 1=1 -- ')" "log-in with ' OR 1=1 -- returns no account"
value app "" "CALL sp_search_available_stays('\\' OR 1=1 -- ', CURDATE() + INTERVAL 30 DAY, CURDATE() + INTERVAL 31 DAY, 1, NULL, NULL, 'price_asc', 10, 0)" \
  "search for city ' OR 1=1 -- returns no room"

echo "== 9. Encrypted connections"
value app 1 "SELECT VARIABLE_VALUE <> '' FROM performance_schema.session_status WHERE VARIABLE_NAME = 'Ssl_cipher'" \
  "the connection of vinbnb_app is encrypted (1 = yes)"
for account in admin app analyst staff; do
  if run "$account" 'SELECT 1' --ssl-mode=DISABLED | grep -q '^ERROR 1045'; then
    report PASS "$account" 1045 1045 "log-in without encryption"
  else
    report FAIL "$account" 1045 other "log-in without encryption"
  fi
done

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
