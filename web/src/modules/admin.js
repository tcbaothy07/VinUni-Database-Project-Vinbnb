// FR1, FR7: users, amenity list and audit log
const { Router } = require("express");
const { call } = require("../db/mysql");
const { invalidate } = require("../infra/cache");
const { requireUser, requireRole } = require("../middlewares/auth");
const { validate, Joi, id, paging } = require("../middlewares/validate");
const { page } = require("../shared/paging");

const router = Router();
router.use("/admin", requireUser, requireRole("ADMIN"));

const role = Joi.string().valid("GUEST", "HOST", "ADMIN");
const status = Joi.string().valid("ACTIVE", "BLOCKED", "DELETED");

const contains = (text) => `%${text.replace(/[\\%_]/g, "\\$&")}%`;   // % and _ are wildcards in LIKE
const USER_SORT = { id: "id", name_asc: "full_name, id", newest: "created_at DESC, id DESC" };
router.get("/admin/users", validate({ query: {
  q: Joi.string().trim().max(100).allow(""), role, status,
  sort: Joi.string().valid(...Object.keys(USER_SORT)).default("id"), ...paging,
} }), async (req, res) => {
  const { q, role: byRole, status: byStatus, sort, ...paged } = req.query;
  const where = [];
  const params = [];
  if (q) { where.push("(full_name LIKE ? OR email LIKE ?)"); params.push(contains(q), contains(q)); }
  if (byRole) { where.push("role = ?"); params.push(byRole); }
  if (byStatus) { where.push("status = ?"); params.push(byStatus); }
  res.json(await page({
    select: "id, full_name, email, role, status, created_at", from: "users", where, params, orderBy: USER_SORT[sort], ...paged,
  }));
});

router.patch("/admin/users/:id",
  validate({ params: { id }, body: Joi.object({ role, status }).min(1) }),
  async (req, res) => {
    await call("sp_admin_update_user", [req.user.id, req.params.id, req.body.role, req.body.status]);
    res.status(204).end();
  });

const amenity = {
  code: Joi.string().trim().pattern(/^[A-Za-z0-9_]+$/).max(50), name: Joi.string().trim().min(1).max(100),
  icon: Joi.string().trim().max(50).allow(null),
};
const saveAmenity = (amenityId, userId, b) =>
  call("sp_upsert_amenity", [amenityId, userId, b.code, b.name, b.icon], ["id"]);
const refresh = () => invalidate("catalog").catch(() => {});

router.post("/admin/amenities",
  validate({ body: Joi.object(amenity).fork(["code", "name"], (f) => f.required()) }),
  async (req, res) => {
    const saved = await saveAmenity(null, req.user.id, req.body);
    await refresh();
    res.status(201).json({ data: saved });
  });

router.patch("/admin/amenities/:id",
  validate({ params: { id }, body: Joi.object(amenity).min(1) }),
  async (req, res) => {
    const saved = await saveAmenity(req.params.id, req.user.id, req.body);
    await refresh();
    res.json({ data: saved });
  });

router.delete("/admin/amenities/:id", validate({ params: { id } }), async (req, res) => {
  await call("sp_delete_amenity", [req.params.id, req.user.id]);
  await refresh();
  res.status(204).end();
});

router.get("/admin/audit",
  validate({ query: {
    table: Joi.string().valid("bookings", "payments", "room_types", "room_availability", "users"),
    recordId: id, ...paging,
  } }),
  async (req, res) => {
    const { table, recordId, ...paged } = req.query;
    const where = [];
    const params = [];
    if (table) { where.push("table_name = ?"); params.push(table); }
    if (recordId) { where.push("record_id = ?"); params.push(recordId); }
    res.json(await page({
      select: "*", from: "v_audit_summary", where, params, orderBy: "changed_at DESC, audit_id DESC", ...paged,
    }));
  });

module.exports = router;
