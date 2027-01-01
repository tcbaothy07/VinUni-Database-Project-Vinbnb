// Website tests: the pages open, every file they use exists, and a booking goes
// through the whole system. Numbers W1 to W9 are the ones in the report.
const fs = require("node:fs");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { api, day, ADMIN, HOST, OTHER_HOST, GUEST, LAST_ROOM_TYPE } = require("./helpers");

const SITE = (process.env.API_URL || "http://localhost:3000/api").replace(/\/api$/, "");
const PAGES = ["/", "/?checkIn=2027-02-01&checkOut=2027-02-03&guests=2", "/properties/1", "/login", "/register",
  "/bookings", "/bookings/1", "/manage", "/manage/1", "/calendar", "/dashboard", "/admin/users", "/admin/audit"];

const open = async (address) => {
  const response = await fetch(SITE + address);
  return { status: response.status, type: response.headers.get("content-type"), html: await response.text(), headers: response.headers };
};

describe("pages (NFR6)", () => {
  test("W1 every page opens and has a title and one main heading", async () => {
    for (const address of PAGES) {
      const page = await open(address);
      expect([address, page.status]).toEqual([address, 200]);
      expect(page.html).toMatch(/<title>[^<]+<\/title>/);
      expect([address, page.html.match(/<h1/g)?.length]).toEqual([address, 1]);
    }
  });

  test("W2 every picture, style and script of a page exists", async () => {
    const files = new Set();
    for (const address of PAGES) {
      const { html } = await open(address);
      for (const [, file] of html.matchAll(/(?:src|href)="(\/[^"]*\.(?:css|js|jpg|png|svg|woff2))"/g)) files.add(file);
    }
    expect(files.size).toBeGreaterThan(10);
    for (const file of files) expect([file, (await open(file)).status]).toEqual([file, 200]);
  });

  test("W3 a wrong address gives a page, and a wrong API address gives JSON", async () => {
    const page = await open("/no-such-page");
    expect(page.status).toBe(404);
    expect(page.type).toMatch("text/html");
    const answer = await api("GET", "/no-such-page");
    expect(answer.status).toBe(404);
    expect(answer.body.error.code).toBe("NOT_FOUND");
  });
});

describe("safety of the pages (NFR2)", () => {
  test("W4 text from users can never become HTML or a script", async () => {
    const folder = path.join(__dirname, "../public");
    for (const file of fs.readdirSync(folder).filter((name) => name.endsWith(".js"))) {
      const code = fs.readFileSync(path.join(folder, file), "utf8");
      expect([file, /innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\(/.test(code)]).toEqual([file, false]);
    }
    const { headers } = await open("/");
    expect(headers.get("content-security-policy")).toMatch(/script-src 'self'/);
  });

  test("W5 the data of the admin pages is refused to a guest, and without a log-in", async () => {
    for (const address of ["/reports/daily-revenue", "/admin/users", "/admin/audit", "/host/properties"]) {
      expect([address, (await api("GET", address, { as: GUEST })).status]).toEqual([address, 403]);
      expect([address, (await api("GET", address)).status]).toEqual([address, 401]);
    }
  });
});

describe("from the website to the database and back", () => {
  test("W6 the calendar follows a booking: free, waiting, booked, free again", async () => {
    const [checkIn, checkOut] = [day(150), day(152)];
    const { body: { data: hotels } } = await api("GET", "/host/properties?q=Pine Hill", { as: OTHER_HOST });
    const nights = async () => {
      const address = `/host/properties/${hotels[0].property_id}/calendar?from=${checkIn}&to=${day(151)}`;
      const { body: { data } } = await api("GET", address, { as: OTHER_HOST });
      return data.filter((night) => night.room_type_id === LAST_ROOM_TYPE).map((night) => night.status);
    };
    expect(await nights()).toEqual(["OPEN", "OPEN"]);

    const { body: { data: booking } } = await api("POST", "/bookings", {
      as: GUEST, headers: { "Idempotency-Key": randomUUID() },
      body: { roomTypeId: LAST_ROOM_TYPE, checkIn, checkOut, guestCount: 2 },
    });
    expect(await nights()).toEqual(["HELD", "HELD"]);
    await api("POST", `/bookings/${booking.booking_id}/payments`, { as: GUEST, body: { amount: booking.total_amount } });
    expect(await nights()).toEqual(["BOOKED", "BOOKED"]);
    await api("POST", `/bookings/${booking.booking_id}/cancel`, { as: GUEST, body: {} });
    expect(await nights()).toEqual(["OPEN", "OPEN"]);
  });

  test("W7 the revenue of every hotel is the same on the dashboard and in the CSV file", async () => {
    const { body: { data: hotels } } = await api("GET", "/reports/top-properties", { as: ADMIN });
    const { body: csv } = await api("GET", "/reports/top-properties?format=csv", { as: ADMIN });
    const [header, ...lines] = csv.replace(/^\uFEFF/, "").trim().split("\r\n").map((line) => line.split(","));
    const column = header.indexOf("total_revenue");
    expect(column).toBeGreaterThan(0);
    expect(lines.map((line) => Number(line[column]))).toEqual(hotels.map((hotel) => hotel.total_revenue));
  });

  test("W8 the hotel list can be searched, filtered and sorted", async () => {
    const list = async (query) => (await api("GET", `/host/properties?${query}`, { as: ADMIN })).body.data;
    for (const hotel of await list("q=hotel")) expect(hotel.property_name.toLowerCase()).toContain("hotel");
    for (const hotel of await list("status=INACTIVE")) expect(hotel.status).toBe("INACTIVE");
    const ratings = (await list("sort=rating_desc")).map((hotel) => hotel.avg_rating);
    expect(ratings).toEqual([...ratings].sort((a, b) => b - a));
    expect((await list("q=100%25"))).toEqual([]); // % is a normal character, not "everything"
  });

  test("W9 a host sees only the own hotels, an admin sees all", async () => {
    const all = (await api("GET", "/host/properties?limit=100", { as: ADMIN })).body.data;
    const own = (await api("GET", "/host/properties?limit=100", { as: HOST })).body.data;
    expect(own.length).toBeGreaterThan(0);
    expect(own.length).toBeLessThan(all.length);
    for (const hotel of own) expect(hotel.host_id).toBe(HOST);
  });
});
