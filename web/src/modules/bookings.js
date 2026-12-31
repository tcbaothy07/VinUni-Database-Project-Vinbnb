// FR4, FR5: the guest's own bookings
const { Router } = require("express");
const { call, query } = require("../db/mysql");
const { withLock } = require("../infra/lock");
const { invalidate } = require("../infra/cache");
const { requireUser } = require("../middlewares/auth");
const { rateLimit } = require("../middlewares/rate-limit");
const { validate, Joi, id, date, money, paging } = require("../middlewares/validate");
const { AppError } = require("../shared/app-error");
const { page } = require("../shared/paging");

const router = Router();
router.use("/bookings", requireUser);
const limited = rateLimit("booking", 60, 60, (req) => req.user.id);

const FIELDS = `booking_id, booking_code, booking_status, property_id, property_name, city, room_type_id,
  room_type_name, room_numbers, check_in, check_out, night_count, guest_count, total_amount, hold_expires_at,
  confirmed_at, cancelled_at, cancellation_reason, payment_status, total_paid, review_rating, created_at`;

// Another guest's booking answers 404, so ids cannot be probed
async function ownBooking(bookingId, userId) {
  const [booking] = await query(
    `SELECT ${FIELDS} FROM v_booking_detail WHERE booking_id = ? AND guest_id = ?`, [bookingId, userId]);
  if (!booking) throw new AppError(404, "BOOKING_NOT_FOUND", "Booking does not exist.");
  return booking;
}

router.post("/bookings", limited,
  validate({ body: {
    roomTypeId: id.required(), checkIn: date.required(), checkOut: date.required(),
    guestCount: Joi.number().integer().min(1).max(50).required(),
  } }),
  async (req, res) => {
    const key = req.get("Idempotency-Key") || "";
    if (!/^[A-Za-z0-9_-]{8,64}$/.test(key)) {
      throw new AppError(400, "IDEMPOTENCY_KEY_REQUIRED",
        "Send an Idempotency-Key header: 8 to 64 letters, digits, - or _. A UUID is a good choice.");
    }
    const { roomTypeId, checkIn, checkOut, guestCount } = req.body;
    const result = await withLock(`room-type:${roomTypeId}`, () => call("sp_create_booking",
      [req.user.id, roomTypeId, checkIn, checkOut, guestCount, key],
      ["booking_id", "booking_code", "total_amount", "is_replay"]));

    const replay = Boolean(result.is_replay);
    res.status(replay ? 200 : 201).set("Idempotent-Replay", String(replay))
      .json({ data: await ownBooking(result.booking_id, req.user.id) });
  });

router.get("/bookings",
  validate({ query: {
    status: Joi.string().valid("PENDING_PAYMENT", "CONFIRMED", "CANCELLED", "EXPIRED", "COMPLETED"), ...paging,
  } }),
  async (req, res) => {
    const { status, ...paged } = req.query;
    const where = ["guest_id = ?"];
    const params = [req.user.id];
    if (status) { where.push("booking_status = ?"); params.push(status); }
    res.json(await page({
      select: FIELDS, from: "v_booking_detail", where, params, orderBy: "created_at DESC, booking_id DESC", ...paged,
    }));
  });

router.get("/bookings/:id", validate({ params: { id } }), async (req, res) => {
  res.json({ data: await ownBooking(req.params.id, req.user.id) });
});

router.post("/bookings/:id/payments", limited,
  validate({ params: { id }, body: {
    amount: money.required(), method: Joi.string().trim().max(50).default("SIMULATED"),
  } }),
  async (req, res) => {
    await ownBooking(req.params.id, req.user.id);
    await call("sp_confirm_payment", [req.params.id, req.user.id, req.body.amount, req.body.method, null], ["payment_id"]);
    res.status(201).json({ data: await ownBooking(req.params.id, req.user.id) });
  });

router.post("/bookings/:id/cancel", limited,
  validate({ params: { id }, body: { reason: Joi.string().trim().max(255).allow("", null) } }),
  async (req, res) => {
    await ownBooking(req.params.id, req.user.id);
    await call("sp_cancel_booking", [req.params.id, req.user.id, req.body.reason || null]);
    res.json({ data: await ownBooking(req.params.id, req.user.id) });
  });

router.post("/bookings/:id/review", limited,
  validate({ params: { id }, body: {
    rating: Joi.number().integer().min(1).max(5).required(), comment: Joi.string().trim().max(2000).allow("", null),
  } }),
  async (req, res) => {
    await ownBooking(req.params.id, req.user.id);
    const { review_id: reviewId } = await call("sp_submit_review",
      [req.user.id, req.params.id, req.body.rating, req.body.comment || null], ["review_id"]);
    await invalidate("catalog").catch(() => {});   // show the new review at once
    res.status(201).json({ data: { review_id: reviewId } });
  });

module.exports = router;
