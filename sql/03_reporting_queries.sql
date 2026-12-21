-- =============================================================================
-- Vinbnb: Hotel Booking & Property Management System
-- File: sql/03_reporting_queries.sql
-- Author: Nguyen Tan Phuc (Part 2 — Analytics & Reporting Queries)
-- Target DBMS: MySQL 8.4 (InnoDB)
-- Description:
--   Ready-to-run analytical & reporting queries for FR6 (Dashboard, Charts,
--   CSV Export, and Demo). Covers:
--     Q1. Daily revenue + running total (SUM OVER) + 7-day moving average
--     Q2. Monthly revenue + ADR + Month-over-Month growth (LAG) + YTD total
--     Q3. Annual revenue + YoY growth
--     Q4. Property Occupancy Rate, ADR & RevPAR (last 90 days)
--     Q5. Cancellation & Expiry Rate by Property and Month
--     Q6. Top Properties Ranking (RANK, DENSE_RANK, Revenue Share %, Rating)
--     Q7. Room Type Revenue & Demand Breakdown (with ROLLUP)
--     Q8. City-level Performance Summary & Occupancy via fn_occupancy_rate()
--     Q9. Recent Audit Trail & CDC Outbox Inspection
-- =============================================================================

USE vinbnb;

-- -----------------------------------------------------------------------------
-- Q1. Daily revenue trend with cumulative running total & 7-day moving average
-- -----------------------------------------------------------------------------
SELECT
  stat_date,
  daily_revenue,
  nights_sold,
  adr,
  avg_occupancy_rate,
  cancelled_bookings,
  running_revenue_total,
  moving_avg_7d_revenue
FROM v_report_daily_revenue
WHERE stat_date BETWEEN DATE_SUB(CURDATE(), INTERVAL 60 DAY) AND CURDATE()
ORDER BY stat_date ASC;

-- -----------------------------------------------------------------------------
-- Q2. Monthly revenue, ADR, Month-over-Month (MoM) growth %, and YTD running total
-- -----------------------------------------------------------------------------
SELECT
  year_month_label,
  bookings_count,
  nights_sold,
  monthly_revenue,
  adr,
  prev_month_revenue,
  mom_growth_pct,
  ytd_running_revenue
FROM v_report_monthly_revenue
ORDER BY rev_year ASC, rev_month ASC;

-- -----------------------------------------------------------------------------
-- Q3. Annual revenue summary & Year-over-Year (YoY) growth %
-- -----------------------------------------------------------------------------
SELECT
  rev_year,
  bookings_count,
  nights_sold,
  annual_revenue,
  adr,
  prev_year_revenue,
  yoy_growth_pct
FROM v_report_annual_revenue
ORDER BY rev_year ASC;

-- -----------------------------------------------------------------------------
-- Q4. Property Occupancy Rate, ADR, and RevPAR (last 90 days)
-- -----------------------------------------------------------------------------
SELECT
  property_id,
  property_name,
  city,
  sellable_nights_90d,
  booked_nights_90d,
  closed_nights_90d,
  revenue_90d,
  occupancy_rate_pct,
  adr,
  revpar
FROM v_report_occupancy_adr
ORDER BY revenue_90d DESC;

-- -----------------------------------------------------------------------------
-- Q5. Cancellation & Expiry Rate by Property and Booking Month
-- -----------------------------------------------------------------------------
SELECT
  booking_month,
  property_name,
  city,
  total_bookings,
  successful_bookings,
  cancelled_bookings,
  expired_bookings,
  cancellation_rate_pct
FROM v_report_cancellation_rate
ORDER BY booking_month DESC, cancellation_rate_pct DESC;

-- -----------------------------------------------------------------------------
-- Q6. Top Properties Leaderboard (RANK, revenue share %, ADR, guest rating)
-- -----------------------------------------------------------------------------
SELECT
  revenue_rank,
  property_name,
  city,
  confirmed_bookings,
  nights_sold,
  total_revenue,
  revenue_share_pct,
  adr,
  avg_rating,
  review_count
FROM v_report_top_properties
ORDER BY revenue_rank ASC, property_id ASC;

-- -----------------------------------------------------------------------------
-- Q7. Room Type Revenue Breakdown by Property (GROUP BY WITH ROLLUP)
-- -----------------------------------------------------------------------------
SELECT
  COALESCE(p.name, 'ALL PROPERTIES (GRAND TOTAL)') AS property_name,
  CASE
    WHEN p.name IS NULL  THEN 'All Room Types'
    WHEN rt.name IS NULL THEN 'Property Subtotal'
    ELSE rt.name
  END                                              AS room_type_name,
  COUNT(DISTINCT b.id)                             AS confirmed_bookings,
  COUNT(bn.stay_date)                              AS nights_sold,
  COALESCE(SUM(bn.price), 0.00)                    AS total_revenue,
  CASE
    WHEN COUNT(bn.stay_date) > 0
      THEN ROUND(SUM(bn.price) / COUNT(bn.stay_date), 2)
    ELSE 0.00
  END                                              AS adr
FROM properties p
JOIN room_types rt ON rt.property_id = p.id
LEFT JOIN bookings b
  ON b.room_type_id = rt.id
 AND b.status IN ('CONFIRMED', 'COMPLETED')
LEFT JOIN booking_nights bn ON bn.booking_id = b.id
GROUP BY p.name, rt.name WITH ROLLUP;

-- -----------------------------------------------------------------------------
-- Q8. City-level Performance & Live 30-day Occupancy using fn_occupancy_rate()
-- -----------------------------------------------------------------------------
SELECT
  p.city,
  COUNT(DISTINCT p.id) AS properties_count,
  ROUND(AVG(fn_occupancy_rate(p.id, DATE_SUB(CURDATE(), INTERVAL 30 DAY), CURDATE())), 2) AS avg_30d_occupancy_pct,
  COALESCE(SUM(tp.total_revenue), 0.00) AS city_total_revenue,
  COALESCE(SUM(tp.nights_sold), 0)      AS city_nights_sold
FROM properties p
LEFT JOIN v_report_top_properties tp ON tp.property_id = p.id
GROUP BY p.city
ORDER BY city_total_revenue DESC;

-- -----------------------------------------------------------------------------
-- Q9. Admin Audit Trail & Transactional Outbox Verification
-- -----------------------------------------------------------------------------
SELECT
  audit_id,
  table_name,
  record_id,
  action,
  actor_name,
  actor_role,
  changed_at
FROM v_audit_summary
ORDER BY changed_at DESC, audit_id DESC
LIMIT 25;

SELECT
  event_id,
  aggregate_type,
  aggregate_id,
  aggregate_version,
  event_type,
  created_at
FROM outbox_events
ORDER BY created_at DESC
LIMIT 25;
