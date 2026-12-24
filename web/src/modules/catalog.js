// FR2, FR4: public pages. Everything here is cached in Redis for a short time.
const { Router } = require("express");
const { call, query } = require("../db/mysql");
const { remember } = require("../infra/cache");
const { rateLimit } = require("../middlewares/rate-limit");
const { validate, Joi, id, date, money, paging } = require("../middlewares/validate");
const { AppError } = require("../shared/app-error");
const { page } = require("../shared/paging");

const router = Router();
const limited = rateLimit("search", 300, 60);

function send(res, { value, hit }) {
  res.set("X-Cache", hit ? "HIT" : "MISS").json(value);
}

const SORT = {
  name_asc: "property_name, property_id",
  price_asc: "min_base_price, property_id",
  price_desc: "min_base_price DESC, property_id",
  rating_desc: "avg_rating DESC, property_id",
};
// LIKE treats % and _ as wildcards, so user text must be escaped
const contains = (text) => `%${text.replace(/[\\%_]/g, "\\$&")}%`;

router.get("/properties", limited,
  validate({ query: {
    q: Joi.string().trim().max(100).allow(""), city: Joi.string().trim().max(100).allow(""),
    sort: Joi.string().valid(...Object.keys(SORT)).default("name_asc"), ...paging,
  } }),
  async (req, res) => {
    const { q, city, sort, ...paged } = req.query;
    const where = ["status = 'ACTIVE'"];
    const params = [];
    if (q) { where.push("property_name LIKE ?"); params.push(contains(q)); }
    if (city) { where.push("city LIKE ?"); params.push(contains(city)); }
    send(res, await remember("catalog", ["list", req.query], 300, () => page({
      select: `property_id, property_name, description, city, address, min_base_price, max_base_price,
               room_type_count, avg_rating, review_count, amenities_list`,
      from: "v_property_catalog", where, params, orderBy: SORT[sort], ...paged,
    })));
  });

router.get("/properties/:id", limited, validate({ params: { id } }), async (req, res) => {
  const propertyId = req.params.id;
  send(res, await remember("catalog", ["property", propertyId], 300, async () => {
    const [property] = await query(
      `SELECT property_id, property_name, description, city, address, host_name, avg_rating, review_count
       FROM v_property_catalog WHERE property_id = ? AND status = 'ACTIVE'`, [propertyId]);
    if (!property) throw new AppError(404, "PROPERTY_NOT_FOUND", "Property does not exist.");
    const [roomTypes, amenities, reviews] = await Promise.all([
      query("SELECT id, name, description, capacity, base_price FROM room_types WHERE property_id = ? ORDER BY base_price", [propertyId]),
      query(`SELECT a.id, a.code, a.name, a.icon FROM property_amenities pa
             JOIN amenities a ON a.id = pa.amenity_id WHERE pa.property_id = ? ORDER BY a.name`, [propertyId]),
      query(`SELECT r.rating, r.comment, r.created_at, SUBSTRING_INDEX(b.guest_name, ' ', -1) AS guest
             FROM reviews r JOIN v_booking_detail b ON b.booking_id = r.booking_id
             WHERE b.property_id = ? ORDER BY r.created_at DESC LIMIT 20`, [propertyId]),
    ]);
    return { data: { ...property, room_types: roomTypes, amenities, reviews } };
  }));
});

router.get("/amenities", async (_req, res) => {
  send(res, await remember("catalog", ["amenities"], 300, async () => ({
    data: await query("SELECT id, code, name, icon FROM amenities ORDER BY name"),
  })));
});

// The result is a hint, not a promise: another guest may book in the next
// second. sp_create_booking checks again under row locks.
router.get("/search", limited,
  validate({ query: Joi.object({
    city: Joi.string().trim().max(100).allow(""), checkIn: date.required(), checkOut: date.required(),
    guests: Joi.number().integer().min(1).max(50).default(1), minPrice: money, maxPrice: money,
    sort: Joi.string().valid("price_asc", "price_desc", "rating_desc", "name_asc").default("price_asc"), ...paging,
  }) }),
  async (req, res) => {
    const s = req.query;
    send(res, await remember("search", s, 30, async () => {
      // One extra row tells whether there is a next page
      const rows = await call("sp_search_available_stays", [
        s.city || null, s.checkIn, s.checkOut, s.guests, s.minPrice, s.maxPrice, s.sort,
        Math.min(s.limit, 99) + 1, (s.page - 1) * Math.min(s.limit, 99),
      ]);
      const limit = Math.min(s.limit, 99);
      return { data: rows.slice(0, limit), meta: { page: s.page, limit, hasMore: rows.length > limit } };
    }));
  });

module.exports = router;
