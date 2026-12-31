// FR2, FR3: hosts manage their own properties; an admin may manage all of them.
// The procedures check the owner again, because this app is not the only client.
const { Router } = require("express");
const { call, query } = require("../db/mysql");
const { invalidate } = require("../infra/cache");
const { requireUser, requireRole } = require("../middlewares/auth");
const { validate, Joi, id, date, money, paging } = require("../middlewares/validate");
const { AppError } = require("../shared/app-error");
const { page } = require("../shared/paging");

const router = Router();
router.use("/host", requireUser, requireRole("HOST", "ADMIN"));

// Drop cached pages after a change. Without Redis there is nothing to drop;
// if Redis fails right now, entries end by themselves (300 s catalog, 30 s search).
const refresh = () => invalidate("catalog", "search").catch(() => {});

async function assertOwner(propertyId, user) {
  const [row] = await query("SELECT host_id FROM v_property_catalog WHERE property_id = ?", [propertyId]);
  if (!row) throw new AppError(404, "PROPERTY_NOT_FOUND", "Property does not exist.");
  if (user.role !== "ADMIN" && row.host_id !== user.id)
    throw new AppError(403, "UNAUTHORIZED", "This property belongs to another host.");
}

const text = (max) => Joi.string().trim().min(1).max(max);
const propertyFields = {
  name: text(200), description: Joi.string().trim().max(5000).allow(null, ""), city: text(100), address: text(255),
  status: Joi.string().valid("ACTIVE", "INACTIVE"),
};
const roomTypeFields = {
  name: text(150), description: Joi.string().trim().max(5000).allow(null, ""),
  capacity: Joi.number().integer().min(1).max(50), basePrice: money,
};
const required = (fields, names) => Joi.object(fields).fork(names, (f) => f.required());

// ---- properties --------------------------------------------------------------
const contains = (text) => `%${text.replace(/[\\%_]/g, "\\$&")}%`;   // % and _ are wildcards in LIKE
const PROPERTY_SORT = {
  newest: "property_id DESC", name_asc: "property_name, property_id", city_asc: "city, property_name, property_id",
  price_asc: "min_base_price, property_id", rating_desc: "avg_rating DESC, property_id",
};
router.get("/host/properties",
  validate({ query: {
    q: Joi.string().trim().max(100).allow(""), city: Joi.string().trim().max(100).allow(""),
    status: propertyFields.status, sort: Joi.string().valid(...Object.keys(PROPERTY_SORT)).default("name_asc"), ...paging,
  } }),
  async (req, res) => {
    const { q, city, status, sort, ...paged } = req.query;
    const where = [];
    const params = [];
    if (req.user.role !== "ADMIN") { where.push("host_id = ?"); params.push(req.user.id); }
    if (q) { where.push("property_name LIKE ?"); params.push(contains(q)); }
    if (city) { where.push("city LIKE ?"); params.push(contains(city)); }
    if (status) { where.push("status = ?"); params.push(status); }
    res.json(await page({ select: "*", from: "v_property_catalog", where, params, orderBy: PROPERTY_SORT[sort], ...paged }));
  });

// Everything the "manage property" page needs, also for an INACTIVE property
router.get("/host/properties/:id", validate({ params: { id } }), async (req, res) => {
  const propertyId = req.params.id;
  await assertOwner(propertyId, req.user);
  const [[property], roomTypes, rooms, amenities] = await Promise.all([
    query("SELECT * FROM v_property_catalog WHERE property_id = ?", [propertyId]),
    query("SELECT id, name, description, capacity, base_price FROM room_types WHERE property_id = ? ORDER BY name", [propertyId]),
    query("SELECT id, room_type_id, room_number FROM rooms WHERE property_id = ? ORDER BY room_number", [propertyId]),
    query(`SELECT a.id, a.code, a.name, a.icon FROM property_amenities pa
           JOIN amenities a ON a.id = pa.amenity_id WHERE pa.property_id = ? ORDER BY a.name`, [propertyId]),
  ]);
  res.json({ data: { ...property, room_types: roomTypes, rooms, amenities } });
});

const saveProperty = (propertyId, userId, b) => call("sp_upsert_property",
  [propertyId, userId, b.name, b.description, b.city, b.address, b.status], ["id"]);

router.post("/host/properties",
  validate({ body: required(propertyFields, ["name", "city", "address"]) }),
  async (req, res) => {
    const saved = await saveProperty(null, req.user.id, req.body);
    await refresh();
    res.status(201).json({ data: saved });
  });

router.patch("/host/properties/:id",
  validate({ params: { id }, body: Joi.object(propertyFields).min(1) }),
  async (req, res) => {
    const saved = await saveProperty(req.params.id, req.user.id, req.body);
    await refresh();
    res.json({ data: saved });
  });

// A property with bookings is not deleted but becomes INACTIVE
router.delete("/host/properties/:id", validate({ params: { id } }), async (req, res) => {
  await call("sp_delete_property", [req.params.id, req.user.id]);
  await refresh();
  res.status(204).end();
});

const amenityParams = validate({ params: { id, amenityId: id } });
const setAmenity = (attach) => async (req, res) => {
  await call("sp_set_property_amenity", [req.user.id, req.params.id, req.params.amenityId, attach]);
  await refresh();
  res.status(204).end();
};
router.put("/host/properties/:id/amenities/:amenityId", amenityParams, setAmenity(1));
router.delete("/host/properties/:id/amenities/:amenityId", amenityParams, setAmenity(0));

// ---- room types --------------------------------------------------------------
const saveRoomType = (typeId, userId, propertyId, b) => call("sp_upsert_room_type",
  [typeId, userId, propertyId, b.name, b.description, b.capacity, b.basePrice], ["id"]);

router.post("/host/properties/:id/room-types",
  validate({ params: { id }, body: required(roomTypeFields, ["name", "capacity", "basePrice"]) }),
  async (req, res) => {
    const saved = await saveRoomType(null, req.user.id, req.params.id, req.body);
    await refresh();
    res.status(201).json({ data: saved });
  });

router.patch("/host/room-types/:id",
  validate({ params: { id }, body: Joi.object(roomTypeFields).min(1) }),
  async (req, res) => {
    const saved = await saveRoomType(req.params.id, req.user.id, null, req.body);
    await refresh();
    res.json({ data: saved });
  });

router.delete("/host/room-types/:id", validate({ params: { id } }), async (req, res) => {
  await call("sp_delete_room_type", [req.params.id, req.user.id]);
  await refresh();
  res.status(204).end();
});

// Changes the price of nights that are still OPEN. Both dates are included.
router.put("/host/room-types/:id/prices",
  validate({ params: { id }, body: { startDate: date.required(), endDate: date.required(), price: money.required() } }),
  async (req, res) => {
    const { startDate, endDate, price } = req.body;
    await call("sp_set_nightly_price", [req.user.id, req.params.id, startDate, endDate, price]);
    await refresh();
    res.status(204).end();
  });

// ---- rooms and calendar ------------------------------------------------------
router.post("/host/properties/:id/rooms",
  validate({ params: { id }, body: { roomTypeId: id.required(), roomNumber: text(30).required() } }),
  async (req, res) => {
    const saved = await call("sp_add_room",
      [req.user.id, req.body.roomTypeId, req.params.id, req.body.roomNumber, 365], ["id"]);
    await refresh();
    res.status(201).json({ data: saved });
  });

router.patch("/host/rooms/:id",
  validate({ params: { id }, body: { roomNumber: text(30).required() } }),
  async (req, res) => {
    await call("sp_update_room", [req.params.id, req.user.id, req.body.roomNumber]);
    res.status(204).end();
  });

router.delete("/host/rooms/:id", validate({ params: { id } }), async (req, res) => {
  await call("sp_delete_room", [req.params.id, req.user.id]);
  await refresh();
  res.status(204).end();
});

// Closes (or opens again) a room for maintenance. Both dates are included.
router.put("/host/rooms/:id/closed",
  validate({ params: { id }, body: { startDate: date.required(), endDate: date.required(), closed: Joi.boolean().required() } }),
  async (req, res) => {
    const { startDate, endDate, closed } = req.body;
    await call("sp_set_room_closed", [req.user.id, req.params.id, startDate, endDate, closed ? 1 : 0]);
    await refresh();
    res.status(204).end();
  });

router.get("/host/properties/:id/calendar",
  validate({ params: { id }, query: { from: date.required(), to: date.required() } }),
  async (req, res) => {
    const { from, to } = req.query;
    if (to < from || (Date.parse(to) - Date.parse(from)) / 86_400_000 > 62)
      throw new AppError(422, "INVALID_DATE_RANGE", "Choose between 1 and 63 days.");
    await assertOwner(req.params.id, req.user);
    res.json({ data: await query(
      `SELECT r.id AS room_id, r.room_number, r.room_type_id, ra.stay_date, ra.price, ra.status
       FROM rooms r JOIN room_availability ra ON ra.room_id = r.id
       WHERE r.property_id = ? AND ra.stay_date BETWEEN ? AND ?
       ORDER BY r.room_number, ra.stay_date`, [req.params.id, from, to]) });
  });

router.get("/host/properties/:id/bookings",
  validate({ params: { id }, query: paging }),
  async (req, res) => {
    await assertOwner(req.params.id, req.user);
    res.json(await page({
      select: `booking_id, booking_code, booking_status, guest_name, room_type_name, room_numbers, check_in,
               check_out, night_count, guest_count, total_amount, payment_status, created_at`,
      from: "v_booking_detail", where: ["property_id = ?"], params: [req.params.id],
      orderBy: "check_in DESC, booking_id DESC", ...req.query,
    }));
  });

module.exports = router;
