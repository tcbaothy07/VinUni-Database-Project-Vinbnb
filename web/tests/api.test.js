const { randomUUID } = require("node:crypto");
const { toCsv } = require("../src/modules/reports");
const { pool } = require("../src/db/mysql");
const { api, day, ADMIN, HOST, OTHER_HOST, GUEST, BLOCKED } = require("./helpers");

afterAll(() => pool.end());

describe("accounts (FR1)", () => {
  test("register, log in with the cookie, save a phone, log out", async () => {
    const email = `t-${randomUUID()}@example.com`;
    const created = await api("POST", "/auth/register", { body: { fullName: "Lê Thử", email, password: "Vinbnb@123" } });
    expect(created.status).toBe(201);
    expect(created.body.data.user.role).toBe("GUEST");
    const twice = await api("POST", "/auth/register", { body: { fullName: "Lê Thử", email, password: "Vinbnb@123" } });
    expect(twice.body.error.code).toBe("EMAIL_TAKEN");

    const login = await api("POST", "/auth/login", { body: { email: email.toUpperCase(), password: "Vinbnb@123" } });
    expect(login.body.data.user).not.toHaveProperty("password_hash");
    const setCookie = login.headers.get("set-cookie");
    expect(setCookie).toMatch(/HttpOnly/);
    expect(setCookie).toMatch(/SameSite=Strict/);
    const headers = { cookie: setCookie.split(";")[0] };
    expect((await api("PUT", "/me/phone", { headers, body: { phone: "0912345678" } })).status).toBe(204);
    const me = await api("GET", "/me", { headers });
    expect(me.body.data).toMatchObject({ email, full_name: "Lê Thử", phone: "0912345678" });
    expect((await api("POST", "/auth/logout", { headers })).headers.get("set-cookie")).toMatch(/vinbnb_token=;/);
  });

  test("wrong password and unknown e-mail give the same answer", async () => {
    const a = await api("POST", "/auth/login", { body: { email: "guest7@example.com", password: "wrong" } });
    const b = await api("POST", "/auth/login", { body: { email: "nobody@example.com", password: "wrong" } });
    expect([a.status, b.status]).toEqual([401, 401]);
    expect(a.body).toEqual(b.body);
  });

  test("a blocked account is refused even with a valid token", async () => {
    expect((await api("GET", "/me", { as: BLOCKED })).status).toBe(401);
  });

  test("eleven wrong passwords: the last one is rate limited", async () => {
    const body = { email: `x-${randomUUID()}@example.com`, password: "wrong" };
    let last;
    for (let i = 0; i < 11; i += 1) last = await api("POST", "/auth/login", { body });
    expect(last.status).toBe(429);
  });
});

describe("roles", () => {
  test.each([
    ["GET", "/admin/users", undefined, 401],
    ["GET", "/admin/users", GUEST, 403],
    ["GET", "/admin/users", HOST, 403],
    ["GET", "/admin/audit", HOST, 403],
    ["GET", "/host/properties", GUEST, 403],
    ["GET", "/reports/monthly-revenue", HOST, 403],
    ["GET", "/reports/occupancy", GUEST, 403],
    ["GET", "/admin/users", ADMIN, 200],
    ["GET", "/reports/monthly-revenue", ADMIN, 200],
    ["GET", "/reports/occupancy", HOST, 200],
  ])("%s %s as user %s gives %i", async (method, path, as, status) => {
    expect((await api(method, path, { as })).status).toBe(status);
  });

  test("a host cannot touch another host's property", async () => {
    const as = OTHER_HOST; // property 1 belongs to HOST
    expect((await api("PATCH", "/host/properties/1", { as, body: { name: "Mine" } })).status).toBe(403);
    expect((await api("DELETE", "/host/properties/1", { as })).status).toBe(403);
    expect((await api("DELETE", "/host/rooms/1", { as })).status).toBe(403);
    expect((await api("DELETE", "/host/room-types/1", { as })).status).toBe(403);
    expect((await api("GET", "/host/properties/1/bookings", { as })).status).toBe(403);
    const report = await api("GET", "/reports/occupancy", { as });
    expect(report.body.data.map((row) => row.property_id)).toEqual([4, 6]);
  });

  test("an admin changes a role; it applies at once and is audited", async () => {
    const id = 11;
    expect((await api("PATCH", `/admin/users/${id}`, { as: ADMIN, body: { role: "HOST" } })).status).toBe(204);
    expect((await api("GET", "/host/properties", { as: id })).status).toBe(200);
    await api("PATCH", `/admin/users/${id}`, { as: ADMIN, body: { role: "GUEST" } });
    expect((await api("GET", "/host/properties", { as: id })).status).toBe(403);
    const audit = await api("GET", `/admin/audit?table=users&recordId=${id}`, { as: ADMIN });
    expect(audit.body.data[0]).toMatchObject({ actor_id: ADMIN, action: "UPDATE" });
  });
});

describe("catalog and inventory (FR2, FR3)", () => {
  test("a host creates, prices, closes and deletes a property; public pages follow", async () => {
    const as = HOST;
    const name = `Test House ${randomUUID().slice(0, 8)}`;
    const city = `City ${randomUUID().slice(0, 8)}`;
    const { body: { data: { id } } } = await api("POST", "/host/properties", { as, body: { name, city, address: "1 Test" } });
    const type = await api("POST", `/host/properties/${id}/room-types`, { as, body: { name: "Std", capacity: 2, basePrice: 500000 } });
    const typeId = type.body.data.id;
    const room = await api("POST", `/host/properties/${id}/rooms`, { as, body: { roomTypeId: typeId, roomNumber: "101" } });
    const roomId = room.body.data.id;
    expect((await api("POST", `/host/properties/${id}/rooms`, { as, body: { roomTypeId: typeId, roomNumber: "101" } })).status).toBe(409);
    expect((await api("PUT", `/host/properties/${id}/amenities/1`, { as })).status).toBe(204);

    const search = () => api("GET", `/search?city=${encodeURIComponent(city)}&checkIn=${day(10)}&checkOut=${day(12)}`);
    expect((await search()).body.data[0]).toMatchObject({ property_id: id, min_stay_total: 1000000 });
    expect((await search()).headers.get("x-cache")).toMatch(/HIT|MISS/);

    const range = { startDate: day(10), endDate: day(10) };
    await api("PUT", `/host/room-types/${typeId}/prices`, { as, body: { ...range, price: 700000 } });
    expect((await search()).body.data[0].min_stay_total).toBe(1200000); // not the cached page
    await api("PUT", `/host/rooms/${roomId}/closed`, { as, body: { ...range, closed: true } });
    expect((await search()).body.data).toEqual([]);
    const calendar = await api("GET", `/host/properties/${id}/calendar?from=${day(10)}&to=${day(11)}`, { as });
    expect(calendar.body.data.map((n) => n.status)).toEqual(["CLOSED", "OPEN"]);

    expect((await api("DELETE", `/host/room-types/${typeId}`, { as })).body.error.code).toBe("ROOM_TYPE_IN_USE");
    expect((await api("PATCH", `/host/rooms/${roomId}`, { as, body: { roomNumber: "102" } })).status).toBe(204);
    expect((await api("DELETE", `/host/rooms/${roomId}`, { as })).status).toBe(204);
    expect((await api("DELETE", `/host/room-types/${typeId}`, { as })).status).toBe(204);
    expect((await api("DELETE", `/host/properties/${id}`, { as })).status).toBe(204);
    expect((await api("GET", `/properties/${id}`)).status).toBe(404);
  });

  test("a host sees the rooms of an inactive property, another host does not", async () => {
    const own = await api("GET", "/host/properties/6", { as: OTHER_HOST });
    expect(own.body.data).toMatchObject({ status: "INACTIVE", rooms: [{ id: 27, room_number: "OLD1" }] });
    expect(own.body.data.room_types).toHaveLength(1);
    expect((await api("GET", "/host/properties/6", { as: HOST })).status).toBe(403);
  });

  test("a room with history cannot be deleted, an amenity in use neither", async () => {
    expect((await api("DELETE", "/host/rooms/1", { as: HOST })).body.error.code).toBe("ROOM_IN_USE");
    expect((await api("DELETE", "/admin/amenities/1", { as: ADMIN })).body.error.code).toBe("AMENITY_IN_USE");
  });

  test("an admin manages the amenity list", async () => {
    const code = `T_${randomUUID().slice(0, 8)}`;
    const created = await api("POST", "/admin/amenities", { as: ADMIN, body: { code, name: code } });
    expect(created.status).toBe(201);
    const path = `/admin/amenities/${created.body.data.id}`;
    expect((await api("PATCH", path, { as: ADMIN, body: { name: `${code} new` } })).status).toBe(200);
    expect((await api("DELETE", path, { as: ADMIN })).status).toBe(204);
  });

  test("paging, sorting and hidden properties", async () => {
    const first = await api("GET", "/properties?limit=2&sort=price_desc");
    expect(first.body.data).toHaveLength(2);
    expect(first.body.data[0].min_base_price).toBeGreaterThanOrEqual(first.body.data[1].min_base_price);
    expect((await api("GET", "/properties/6")).status).toBe(404); // INACTIVE
    const one = await api("GET", "/properties/1");
    expect(one.body.data.reviews.length).toBeGreaterThan(0);
  });
});

describe("hostile input (NFR2)", () => {
  test.each(["' OR 1=1 -- ", "'; DROP TABLE users; -- ", "%", "_", "\\"])("search text %j is only text", async (q) => {
    const res = await api("GET", `/properties?q=${encodeURIComponent(q)}`);
    expect(res.status).toBe(200);
    expect(res.body.data).toEqual([]);
  });

  test("injection in the log-in form fails", async () => {
    const res = await api("POST", "/auth/login", { body: { email: "admin@example.com' OR '1'='1", password: "x" } });
    expect(res.status).toBe(422);
  });

  test("broken JSON gives 400, not 500", async () => {
    const res = await fetch("http://localhost:3000/api/auth/login", {
      method: "POST", headers: { "content-type": "application/json" }, body: "{" });
    expect(res.status).toBe(400);
  });
});

describe("reports (FR6)", () => {
  test.each(["daily-revenue", "monthly-revenue", "annual-revenue", "property-revenue", "occupancy", "cancellation", "top-properties"])(
    "%s has JSON rows and a CSV file", async (name) => {
      const json = await api("GET", `/reports/${name}`, { as: ADMIN });
      expect(json.body.data.length).toBeGreaterThan(0);
      const csv = await api("GET", `/reports/${name}?format=csv`, { as: ADMIN });
      expect(csv.headers.get("content-disposition")).toContain(`${name}.csv`);
      expect(csv.body.trim().split("\r\n")).toHaveLength(json.body.data.length + 1);
    });

  test("CSV cells cannot start a formula", () => {
    expect(toCsv([{ a: "=1+1", b: 'say "hi", ok', c: -5, d: null }]))
      .toBe('\uFEFFa,b,c,d\r\n\'=1+1,"say ""hi"", ok",-5,\r\n');
  });
});
