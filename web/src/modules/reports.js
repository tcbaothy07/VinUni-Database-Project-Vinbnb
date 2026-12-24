// FR6: JSON for the dashboard, ?format=csv for the export
const { Router } = require("express");
const { query } = require("../db/mysql");
const { requireUser, requireRole } = require("../middlewares/auth");
const { validate, Joi } = require("../middlewares/validate");
const { AppError } = require("../shared/app-error");

// `perProperty` reports are open to hosts, but only show their own properties
const REPORTS = {
  "daily-revenue": { view: "v_report_daily_revenue", orderBy: "stat_date" },
  "monthly-revenue": { view: "v_report_monthly_revenue", orderBy: "rev_year, rev_month" },
  "annual-revenue": { view: "v_report_annual_revenue", orderBy: "rev_year" },
  "property-revenue": { view: "v_report_daily_property_revenue", orderBy: "property_id, stat_date", perProperty: true },
  "occupancy": { view: "v_report_occupancy_adr", orderBy: "property_id", perProperty: true },
  "cancellation": { view: "v_report_cancellation_rate", orderBy: "property_id, booking_month", perProperty: true },
  "top-properties": { view: "v_report_top_properties", orderBy: "revenue_rank, property_id", perProperty: true },
};

function toCsv(rows) {
  if (!rows.length) return "";
  const cell = (value) => {
    let text = value === null ? "" : String(value);
    // Excel would run text that starts with these characters as a formula
    if (typeof value === "string" && /^[=+\-@\t\r]/.test(text)) text = `'${text}`;
    return /[",\r\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
  };
  const columns = Object.keys(rows[0]);
  const lines = [columns, ...rows.map((row) => columns.map((column) => row[column]))];
  return `\uFEFF${lines.map((line) => line.map(cell).join(",")).join("\r\n")}\r\n`; // BOM: Vietnamese text in Excel
}

const router = Router();

router.get("/reports/:name", requireUser, requireRole("HOST", "ADMIN"),
  validate({ params: { name: Joi.string().valid(...Object.keys(REPORTS)).required() },
    query: { format: Joi.string().valid("json", "csv").default("json") } }),
  async (req, res) => {
    const { view, orderBy, perProperty } = REPORTS[req.params.name];
    const isHost = req.user.role === "HOST";
    if (isHost && !perProperty) throw new AppError(403, "FORBIDDEN", "Only an ADMIN can see system-wide reports.");
    const rows = await query(
      `SELECT * FROM ${view}${isHost ? " WHERE property_id IN (SELECT property_id FROM v_property_catalog WHERE host_id = ?)" : ""}
       ORDER BY ${orderBy}`, isHost ? [req.user.id] : []);
    if (req.query.format === "json") return res.json({ data: rows });
    res.type("text/csv").attachment(`${req.params.name}.csv`).send(toCsv(rows));
  });

module.exports = { router, toCsv };
