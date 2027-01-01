// Web UI: one route for every page. The browser scripts in public/ get the data from the API.
const path = require("node:path");
const express = require("express");

const router = express.Router();

// Chart.js for the dashboard, from our own server
router.use("/vendor", express.static(path.join(__dirname, "../../node_modules/chart.js/dist")));

// Everyone can open these pages
// The search form writes its fields into the address: with a check-in date it is a search
router.get("/", (req, res) => (req.query.checkIn
  ? res.render("results", { title: "Search results" })
  : res.render("home", { title: "Find your next stay in Vietnam" })));
router.get("/properties/:id", (_req, res) => res.render("hotel", { title: "Hotel" }));
router.get("/login", (_req, res) => res.render("login", { title: "Log in" }));
router.get("/register", (_req, res) => res.render("register", { title: "Register" }));

// Guest
router.get("/bookings", (_req, res) => res.render("bookings", { title: "My bookings" }));
router.get("/bookings/:id", (_req, res) => res.render("booking", { title: "Your booking" }));

// Host and admin
router.get("/manage", (_req, res) => res.render("manage", { title: "Hotels" }));
router.get("/manage/:id", (_req, res) => res.render("manage-hotel", { title: "Edit hotel" }));
router.get("/calendar", (_req, res) => res.render("calendar", { title: "Calendar" }));

// Admin
router.get("/dashboard", (_req, res) => res.render("dashboard", { title: "Dashboard" }));
router.get("/admin/users", (_req, res) => res.render("users", { title: "Users" }));
router.get("/admin/audit", (_req, res) => res.render("audit", { title: "Audit log" }));

// Every other address. app.js answers wrong addresses under /api before this, with JSON.
router.use((_req, res) => res.status(404).render("not-found", { title: "Page not found" }));

module.exports = router;
