const { randomUUID } = require("node:crypto");
const { api, day, GUEST, OTHER_GUEST, LAST_ROOM_TYPE } = require("./helpers");
const { call, pool } = require("../src/db/mysql");

const stay = (start, nights = 2) => ({
  roomTypeId: LAST_ROOM_TYPE, checkIn: day(start), checkOut: day(start + nights), guestCount: 2,
});
const book = (as, body, key = randomUUID()) =>
  api("POST", "/bookings", { as, body, headers: { "Idempotency-Key": key } });
const cancel = (as, id) => api("POST", `/bookings/${id}/cancel`, { as, body: {} });

afterAll(() => pool.end());

describe("idempotency key", () => {
  test("is required", async () => {
    const res = await api("POST", "/bookings", { as: GUEST, body: stay(100) });
    expect(res.status).toBe(400);
    expect(res.body.error.code).toBe("IDEMPOTENCY_KEY_REQUIRED");
  });

  test("ten clicks at the same moment create one booking, even for the last room", async () => {
    const key = randomUUID();
    const results = await Promise.all(Array.from({ length: 10 }, () => book(GUEST, stay(100), key)));
    expect(results.filter((r) => r.status === 201)).toHaveLength(1);
    expect(results.filter((r) => r.status === 200)).toHaveLength(9);
    expect(new Set(results.map((r) => r.body.data.booking_id)).size).toBe(1);

    const other = await book(GUEST, stay(100, 3), key);
    expect(other.status).toBe(409);
    expect(other.body.error.code).toBe("IDEMPOTENCY_KEY_REUSED");
    await cancel(GUEST, results[0].body.data.booking_id);
  });

  test("two guests may use the same key", async () => {
    const key = randomUUID();
    const a = await book(GUEST, stay(105), key);
    const b = await book(OTHER_GUEST, stay(110), key);
    expect([a.status, b.status]).toEqual([201, 201]);
    await cancel(GUEST, a.body.data.booking_id);
    await cancel(OTHER_GUEST, b.body.data.booking_id);
  });
});

describe("last room (NFR1)", () => {
  test("50 guests at the same moment: exactly one gets it", async () => {
    const run = randomUUID().slice(0, 8);
    const guests = [];
    for (let i = 0; i < 50; i += 1) {
      const { id } = await call("sp_register_user",
        [`Load Test ${i}`, `load-${run}-${i}@example.com`, `$2b$10$${"x".repeat(53)}`], ["id"]);
      guests.push(id);
    }
    const results = await Promise.all(guests.map((id) => book(id, stay(120))));
    const codes = results.map((r) => (r.status === 201 ? "OK" : r.body.error.code));
    expect(codes.filter((c) => c === "OK")).toHaveLength(1);
    expect(codes.filter((c) => c === "ROOM_UNAVAILABLE")).toHaveLength(49);
    const winner = results.findIndex((r) => r.status === 201);
    await cancel(guests[winner], results[winner].body.data.booking_id);
  }, 60_000);
});

describe("booking life cycle (FR4)", () => {
  test("hold, wrong amount, pay, pay again, cancel with refund", async () => {
    const { body: { data: booking }, status } = await book(GUEST, stay(130));
    expect(status).toBe(201);
    expect(booking.booking_status).toBe("PENDING_PAYMENT");
    expect(booking.night_count).toBe(2);
    const pay = (amount) => api("POST", `/bookings/${booking.booking_id}/payments`, { as: GUEST, body: { amount } });

    expect((await pay(1)).body.error.code).toBe("PAYMENT_AMOUNT_MISMATCH");
    const paid = await pay(booking.total_amount);
    expect(paid.status).toBe(201);
    expect(paid.body.data.booking_status).toBe("CONFIRMED");
    expect((await pay(booking.total_amount)).status).toBe(409);

    const cancelled = await cancel(GUEST, booking.booking_id);
    expect(cancelled.body.data.booking_status).toBe("CANCELLED");
    const again = await book(OTHER_GUEST, stay(130)); // the nights are open again
    expect(again.status).toBe(201);
    await cancel(OTHER_GUEST, again.body.data.booking_id);
  });

  test("another guest cannot see, pay, cancel or review it", async () => {
    const { body: { data: { booking_id: id, total_amount: amount } } } = await book(GUEST, stay(140));
    const as = OTHER_GUEST;
    expect((await api("GET", `/bookings/${id}`, { as })).status).toBe(404);
    expect((await api("POST", `/bookings/${id}/payments`, { as, body: { amount } })).status).toBe(404);
    expect((await api("POST", `/bookings/${id}/cancel`, { as, body: {} })).status).toBe(404);
    expect((await api("POST", `/bookings/${id}/review`, { as, body: { rating: 5 } })).status).toBe(404);
    await cancel(GUEST, id);
  });

  test("bad dates and too many guests are rejected", async () => {
    expect((await book(GUEST, { ...stay(10), checkOut: day(10) })).body.error.code).toBe("INVALID_DATES");
    expect((await book(GUEST, { ...stay(10), checkIn: "2027-02-30" })).status).toBe(422);
    expect((await book(GUEST, stay(-3))).body.error.code).toBe("INVALID_DATES");
    expect((await book(GUEST, { ...stay(10), guestCount: 50 })).body.error.code).toBe("CAPACITY_EXCEEDED");
  });
});
