// End-to-end tests: opens the website in a real browser and clicks like a person.
//   npm run test:browser              all tests, the browser stays hidden
//   $env:SHOW=1; npm run test:browser  (PowerShell) watch the browser while it works
// The website must run first: docker compose up -d --build --wait
// Numbers E1 to E10 are the ones in the report.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const { chromium } = require("playwright-core"); // uses the Chrome or Edge of this computer
const { day } = require("./helpers");

const SITE = process.env.SITE_URL || "http://localhost:3000";
const PASSWORD = "Vinbnb@123"; // all demo accounts
const WAIT = 10_000; // the longest time a page may need
const MY_KHE = 2, PINE_HILL = 4; // hotels from sql/02_seed.sql. Pine Hill has a room type with one single room.
const number = Date.now() % 1_000_000; // new names in every run

let browser;

// ---- Small steps that several tests use ----------------------------------------

// Every person gets an own window, so two people can be logged in at the same time
async function newPerson(email) {
  const window = await browser.newContext({ viewport: { width: 1366, height: 768 } });
  const page = await window.newPage();
  page.setDefaultTimeout(WAIT);
  if (email) await logIn(page, email);
  return page;
}

const open = (page, address) => page.goto(SITE + address);
const button = (page, name) => page.getByRole("button", { name, exact: true });
const see = (page, text) => page.getByText(text).first().waitFor();
const menu = (page) => page.locator(".site-nav");

async function logIn(page, email, password = PASSWORD) {
  await open(page, "/login");
  await page.fill("[name=email]", email);
  await page.fill("[name=password]", password);
  await page.locator("main").getByRole("button", { name: "Log in" }).click();
  if (password === PASSWORD) await menu(page).getByText("Log out").waitFor();
}

async function register(page, name, email) {
  await open(page, "/register");
  await page.fill("[name=fullName]", name);
  await page.fill("[name=email]", email);
  await page.fill("[name=password]", PASSWORD);
  await page.locator("main form button").click();
  await menu(page).getByText("Log out").waitFor();
}

const openHotel = (page, hotel, from, to) => open(page, `/properties/${hotel}?checkIn=${day(from)}&checkOut=${day(to)}&guests=2`);

async function pay(page) {
  await page.click("#pay");
  await see(page, "Your booking is confirmed");
}

async function cancel(page) {
  await page.click("#cancel");
  await page.locator("#cancel-dialog").getByRole("button", { name: "Cancel booking" }).click();
  await see(page, "Your booking is cancelled");
}

async function countUpcoming(page) {
  await open(page, "/bookings");
  await page.locator("#message").waitFor({ state: "hidden" });
  return page.locator(".trip").count();
}

// ---- The tests -----------------------------------------------------------------

const tests = {
  "E1 register, log out, wrong password, log in": async () => {
    const page = await newPerson();
    const email = `e1-${number}@example.com`;
    await register(page, "Test Guest", email);
    await menu(page).getByText("Log out").click();
    await menu(page).getByText("Log in").waitFor();
    await logIn(page, email, "wrong-password");
    await see(page, "The e-mail or password is wrong.");
    await logIn(page, email);
  },

  "E2 search, reserve and pay": async () => {
    const page = await newPerson("guest5@example.com");
    await open(page, "/");
    await page.fill("[name=checkIn]", day(100));
    await page.fill("[name=checkOut]", day(102));
    await button(page, "Search").click();
    await page.locator(`main a[href*="/properties/${MY_KHE}"]`).first().click();
    await button(page, "Reserve").click();
    await see(page, "We keep this room for you for");
    assert.match(await page.textContent("#countdown"), /^1[45]:\d\d$/);
    await pay(page);
    await cancel(page); // so the test can run again
  },

  "E3 a double click on Reserve makes one booking": async () => {
    const page = await newPerson("guest6@example.com");
    const before = await countUpcoming(page);
    await openHotel(page, MY_KHE, 104, 105);
    await button(page, "Reserve").dblclick();
    await page.waitForURL("**/bookings/*");
    const booking = page.url();
    assert.equal(await countUpcoming(page), before + 1);
    await page.goto(booking);
    await cancel(page);
  },

  "E4 a cancelled booking is paid back": async () => {
    const page = await newPerson("guest10@example.com");
    await openHotel(page, MY_KHE, 106, 107);
    await button(page, "Reserve").click();
    await page.waitForURL("**/bookings/*");
    const address = new URL(page.url()).pathname;
    await pay(page);
    await cancel(page);
    await see(page, "was paid back to you");
    await open(page, "/bookings");
    await page.click("#cancelled");
    await page.locator(`.trip a[href="${address}"]`).waitFor(); // it is in the list "Cancelled"
  },

  "E5 a finished stay can be reviewed once": async () => {
    for (const guest of [9, 5, 6, 10, 7, 8, 11]) { // the first one with a stay without a review
      const page = await newPerson(`guest${guest}@example.com`);
      await countUpcoming(page);
      await page.click("#past");
      const write = page.getByRole("button", { name: "Write a review" });
      await page.locator(".trip, .empty").first().waitFor();
      const before = await write.count();
      if (!before) continue;
      await write.first().click();
      await page.selectOption("#rating", "5");
      await page.fill("#comment", "Clean room and friendly staff.");
      await button(page, "Send review").click();
      await see(page, "Your review was sent.");
      assert.equal(await write.count(), before - 1); // the button of this stay is gone
      return;
    }
    throw new Error("No stay without a review is left. Load a new database: docker compose down -v");
  },

  "E6 admin adds, changes and deletes a room type": async () => {
    const admin = await newPerson("admin@example.com");
    const guest = await newPerson();
    const [name, room] = [`Garden Twin ${number}`, `T${number}`];
    await open(admin, `/manage/${MY_KHE}`);
    await button(admin, "Add room type").click();
    await admin.fill("#type-name", name);
    await admin.fill("#capacity", "2");
    await admin.fill("#basePrice", "900000");
    await admin.click("#type-save");
    await see(admin, `${name} was added.`);
    await button(admin, `Edit ${name}`).click();
    await admin.fill("#basePrice", "950000");
    await admin.click("#type-save");
    await see(admin, `${name} was saved.`);
    await button(admin, "Add room").click();
    await admin.selectOption("#roomTypeId", { label: name });
    await admin.fill("#roomNumber", room);
    await admin.click("#room-save");
    await see(admin, `Room ${room} was added.`);

    // A guest sees the new room type with the new price
    await openHotel(guest, MY_KHE, 108, 109);
    await see(guest, name);
    await see(guest, "950.000");

    await button(admin, `Delete room ${room}`).click();
    await admin.click("#delete-button");
    await see(admin, `Room ${room} was deleted.`);
    await button(admin, `Delete ${name}`).click();
    await admin.click("#delete-button");
    await see(admin, `${name} was deleted.`);
    await guest.reload();
    await button(guest, "Reserve").waitFor();
    assert.equal(await guest.getByText(name).count(), 0);
  },

  "E7 guests and hosts cannot open pages of others": async () => {
    const guest = await newPerson("guest5@example.com");
    for (const address of ["/dashboard", "/admin/users", "/admin/audit", "/manage"]) {
      await open(guest, address);
      await see(guest, "You have no access to this page");
    }
    const host = await newPerson("host.hai@example.com");
    await open(host, `/manage/${PINE_HILL}`); // the hotel of another host
    await host.waitForFunction(() => !document.querySelector("#message").textContent.startsWith("Loading"));
    assert.equal(await host.locator("#hotel").isVisible(), false);
  },

  "E8 a new role works at once and is in the audit log": async () => {
    const user = await newPerson();
    const admin = await newPerson("admin@example.com");
    const email = `e8-${number}@example.com`;
    await register(user, `New Host ${number}`, email);
    await open(admin, "/admin/users");
    await admin.fill("#q", email);
    await button(admin, `Change role of New Host ${number}`).click();
    await admin.selectOption("#role", "HOST");
    await admin.locator("#role-form").getByRole("button", { name: "Change role" }).click();
    await see(admin, `The role of New Host ${number} is Host now.`);
    await user.reload();
    await menu(user).getByText("Hotels").waitFor(); // without a new log-in
    await open(admin, "/admin/audit");
    const entry = admin.locator("tbody tr").first();
    await entry.waitFor();
    assert.match(await entry.innerText(), /Admin[\s\S]*User[\s\S]*Role[\s\S]*Guest[\s\S]*Host/);
  },

  "E9 the dashboard shows the numbers of the CSV file": async () => {
    const page = await newPerson("admin@example.com");
    await open(page, "/dashboard");
    const shown = page.locator("#cancelled-count");
    await shown.getByText("bookings").waitFor();
    const [download] = await Promise.all([page.waitForEvent("download"), page.click('a[href*="cancellation?format=csv"]')]);
    const [header, ...rows] = fs.readFileSync(await download.path(), "utf8").replace(/^\uFEFF/, "").trim().split(/\r?\n/)
      .map((line) => line.split(","));
    const sum = (column) => rows.reduce((total, row) => total + Number(row[header.indexOf(column)]), 0);
    assert.equal(await shown.textContent(), `${sum("cancelled_bookings")} of ${sum("total_bookings")} bookings`);
  },

  "E10 two guests want the last room": async () => {
    const [first, second] = [await newPerson("guest5@example.com"), await newPerson("guest6@example.com")];
    const chooseLastRoom = async (page) => {
      await openHotel(page, PINE_HILL, 110, 112);
      await button(page, "Reserve").waitFor();
      await page.locator("label, .room").filter({ hasText: "Only 1 room left" }).first().click();
    };
    await chooseLastRoom(first);
    await chooseLastRoom(second); // both see the same free room
    await button(first, "Reserve").click();
    await first.waitForURL("**/bookings/*");
    await button(second, "Reserve").click();
    await see(second, "This room has just been taken for these dates.");
    assert.match(second.url(), /properties/); // no booking for the second guest
    await cancel(first);
  },
};

// ---- Start ---------------------------------------------------------------------

async function openBrowser() {
  const options = { headless: !process.env.SHOW, slowMo: process.env.SHOW ? 400 : 0 };
  try {
    return await chromium.launch({ ...options, channel: "chrome" });
  } catch {
    return chromium.launch({ ...options, channel: "msedge" }); // every Windows computer has Edge
  }
}

async function main() {
  const isRunning = await fetch(SITE).then((response) => response.ok, () => false);
  if (!isRunning) throw new Error(`The website does not run on ${SITE}. Start it first: docker compose up -d --build --wait`);
  browser = await openBrowser();
  let passed = 0;
  for (const [name, run] of Object.entries(tests)) {
    try {
      await run();
      passed++;
      console.log("PASS", name);
    } catch (error) {
      console.log("FAIL", name, "\n    ", error.message.split("\n").slice(0, 4).join("\n      "));
    }
    for (const window of browser.contexts()) await window.close();
  }
  await browser.close();
  const all = Object.keys(tests).length;
  console.log(`\n${passed} of ${all} browser tests passed`);
  process.exitCode = passed === all ? 0 : 1;
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
