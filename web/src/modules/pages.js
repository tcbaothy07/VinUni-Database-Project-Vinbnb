// Web UI: one route for every page. The browser scripts in public/ get the data from the API.
const { Router } = require("express");

const router = Router();

// Everyone can open these pages
// The search form writes its fields into the address: with a check-in date it is a search
router.get("/", (req, res) => (req.query.checkIn
  ? res.render("results", { title: "Search results" })
  : res.render("home", { title: "Find your next stay in Vietnam" })));
router.get("/properties/:id", (_req, res) => res.render("hotel", { title: "Hotel" }));
router.get("/login", (_req, res) => res.render("login", { title: "Log in" }));
router.get("/register", (_req, res) => res.render("register", { title: "Register" }));

// Guest
router.get("/bookings", (_req, res) => res.render("soon", { title: "My bookings", needsLogin: true }));
router.get("/bookings/:id", (_req, res) => res.render("soon", { title: "Your booking", needsLogin: true }));

// Host and admin
router.get("/manage", (_req, res) => res.render("soon", { title: "Hotels", needsLogin: true }));
router.get("/manage/:id", (_req, res) => res.render("soon", { title: "Edit hotel", needsLogin: true }));
router.get("/calendar", (_req, res) => res.render("soon", { title: "Calendar", needsLogin: true }));

// Admin
router.get("/dashboard", (_req, res) => res.render("soon", { title: "Dashboard", needsLogin: true }));
router.get("/admin/users", (_req, res) => res.render("soon", { title: "Users", needsLogin: true }));
router.get("/admin/audit", (_req, res) => res.render("soon", { title: "Audit log", needsLogin: true }));

module.exports = router;
