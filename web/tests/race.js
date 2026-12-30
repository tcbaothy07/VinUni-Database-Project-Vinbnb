// Concurrency test at the database level:  npm run test:race
// It calls the stored procedures as vinbnb_app, without the web server in between.
// Every booking is cancelled at the end of its round, so the test can be repeated.
const mysql = require("mysql2/promise");

const ROUNDS = Number(process.env.RACE_ROUNDS || 20);
const PARALLEL = 50;
const GUESTS = [5, 6, 7, 8, 9, 10, 11]; // active guests in sql/02_seed.sql
const SINGLE_ROOM = 7; // room type with one room
const FOUR_ROOMS = 1; // room type with four rooms

const server = {
  host: process.env.DB_HOST || "127.0.0.1",
  port: Number(process.env.MYSQL_PORT || 3307),
  database: "vinbnb",
  dateStrings: true,
  ssl: { rejectUnauthorized: false }, // the development server has its own certificate
};
const app = mysql.createPool({
  ...server,
  user: "vinbnb_app",
  password: process.env.APP_DB_PASSWORD || "Dev_App_2026!",
  connectionLimit: PARALLEL,
});
// Root prepares the rounds and reads the results. The website never uses this account.
const root = mysql.createPool({
  ...server,
  user: "root",
  password: process.env.MYSQL_ROOT_PASSWORD || "Dev_Root_2026!",
  connectionLimit: 5,
});

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, Math.max(0, ms)));
const between = (low, high) => low + Math.random() * (high - low);
const one = async (sql, params) => (await root.query(sql, params))[0][0];
const stay = (offset) =>
  one("SELECT CURDATE() + INTERVAL ? DAY AS checkIn, CURDATE() + INTERVAL ? DAY AS checkOut", [offset, offset + 2]);

// "ROOM_UNAVAILABLE: ..." -> "ROOM_UNAVAILABLE"; a MySQL error keeps its own code
const reason = (error) => (error.errno === 1644 ? error.sqlMessage.split(":")[0] : error.code);

async function book(connection, guest, roomType, dates, key = null) {
  try {
    await connection.query("CALL sp_create_booking(?, ?, ?, ?, 2, ?, @id, @code, @total, @replayed)", [
      guest, roomType, dates.checkIn, dates.checkOut, key,
    ]);
    const [[row]] = await connection.query("SELECT @id AS id, @total AS total");
    return { result: "OK", guest, ...row };
  } catch (error) {
    return { result: reason(error), guest };
  }
}

const cancel = (booking) =>
  app.query("CALL sp_cancel_booking(?, ?, 'Concurrency test')", [booking.id, booking.guest]);

// Opens all connections first, so that the calls really start together.
async function together(count, task) {
  const connections = await Promise.all(Array.from({ length: count }, () => app.getConnection()));
  try {
    return await Promise.all(connections.map((connection, i) => task(connection, i)));
  } finally {
    connections.forEach((connection) => connection.release());
  }
}

// One booking on its own, to prepare a round.
const bookAlone = async (...args) => (await together(1, (connection) => book(connection, ...args)))[0];

// 50 guests book the same room type and dates. `overdue` rooms start with an expired hold.
async function lastRoom(name, roomType, firstDay, overdue = 0) {
  const booked = new Set();
  const summary = { situation: name, rounds: ROUNDS, booked: "", wrongRounds: 0, deadlocks: 0, otherErrors: 0, doubleBookings: 0 };
  for (let round = 0; round < ROUNDS; round += 1) {
    const dates = await stay(firstDay + 3 * round);
    for (let i = 0; i < overdue; i += 1) {
      const held = await bookAlone(GUESTS[i], roomType, dates);
      if (held.id) await root.query("UPDATE bookings SET hold_expires_at = NOW() - INTERVAL 5 MINUTE WHERE id = ?", [held.id]);
    }
    const { free } = await one(
      `SELECT COUNT(*) AS free FROM (
         SELECT ra.room_id
         FROM room_availability ra
         JOIN rooms r ON r.id = ra.room_id
         LEFT JOIN bookings b ON b.id = ra.booking_id
         WHERE r.room_type_id = ? AND ra.stay_date >= ? AND ra.stay_date < ?
           AND (ra.status = 'OPEN' OR (ra.status = 'HELD' AND b.hold_expires_at <= NOW()))
         GROUP BY ra.room_id HAVING COUNT(*) = 2) AS free_rooms`,
      [roomType, dates.checkIn, dates.checkOut],
    );
    const answers = await together(PARALLEL, (connection, i) => book(connection, GUESTS[i % GUESTS.length], roomType, dates));
    const successes = answers.filter((answer) => answer.result === "OK");
    booked.add(successes.length);
    if (successes.length !== free) summary.wrongRounds += 1;
    summary.deadlocks += answers.filter((answer) => answer.result === "ER_LOCK_DEADLOCK").length;
    summary.otherErrors += answers.filter((answer) => !["OK", "ROOM_UNAVAILABLE", "ER_LOCK_DEADLOCK"].includes(answer.result)).length;
    const { twice } = await one(
      `SELECT COUNT(*) AS twice FROM (
         SELECT bn.room_id, bn.stay_date
         FROM booking_nights bn JOIN bookings b ON b.id = bn.booking_id
         WHERE b.status IN ('PENDING_PAYMENT', 'CONFIRMED', 'COMPLETED')
         GROUP BY bn.room_id, bn.stay_date HAVING COUNT(*) > 1) AS sold_twice`,
    );
    summary.doubleBookings += twice;
    for (const booking of successes) await cancel(booking);
  }
  summary.booked = [...booked].sort().join(" or ");
  summary.passed = !(summary.wrongRounds || summary.deadlocks || summary.otherErrors || summary.doubleBookings);
  return summary;
}

// 10 identical requests with one idempotency key create one booking.
async function repeatedRequest() {
  const dates = await stay(300);
  const key = `race-${Date.now()}`;
  const answers = await together(10, (connection) => book(connection, GUESTS[0], SINGLE_ROOM, dates, key));
  const first = answers.find((answer) => answer.id);
  if (first) await cancel(first);
  const ids = new Set(answers.map((answer) => answer.id));
  const { created } = await one("SELECT COUNT(*) AS created FROM bookings WHERE user_id = ? AND idempotency_key = ?", [GUESTS[0], key]);
  const same = ids.size === 1 && answers.every((answer) => answer.result === "OK");
  return { situation: "Same request 10 times", answers: [...new Set(answers.map((answer) => answer.result))].join(), sameBooking: same, created, passed: same && created === 1 };
}

// 5 payments and 3 expiry runs meet at the moment the hold ends. Only one side may win.
async function latePayment(rounds = 2 * ROUNDS) {
  const summary = { situation: "Payment when the hold ends", rounds, paid: 0, expired: 0, mixed: 0 };
  for (let round = 0; round < rounds; round += 1) {
    const booking = await bookAlone(GUESTS[round % GUESTS.length], SINGLE_ROOM, await stay(200 + (round % 30) * 3));
    if (!booking.id) throw new Error(`Could not prepare a booking: ${booking.result}`);
    await root.query("UPDATE bookings SET hold_expires_at = NOW() + INTERVAL 2 SECOND WHERE id = ?", [booking.id]);
    const { seconds } = await one("SELECT UNIX_TIMESTAMP(hold_expires_at) - UNIX_TIMESTAMP(NOW(6)) AS seconds FROM bookings WHERE id = ?", [booking.id]);
    const end = Date.now() + Number(seconds) * 1000;
    const pay = async () => {
      await sleep(end - Date.now() + between(-30, 90));
      return app.query("CALL sp_confirm_payment(?, ?, ?, NULL, NULL, @payment)", [booking.id, booking.guest, booking.total])
        .then(() => "OK", reason);
    };
    const expire = async () => {
      await sleep(end - Date.now() + between(-30, 50));
      for (let i = 0; i < 4; i += 1) {
        await root.query("CALL sp_expire_holds(@expired)");
        await sleep(30);
      }
    };
    const answers = await Promise.all([pay(), pay(), pay(), pay(), pay(), expire(), expire(), expire()]);
    const paid = answers.filter((answer) => answer === "OK").length;
    const row = await one(
      `SELECT b.status,
         (SELECT COUNT(*) FROM payments p WHERE p.booking_id = b.id AND p.status = 'SUCCEEDED') AS payments,
         (SELECT COUNT(*) FROM room_availability ra WHERE ra.booking_id = b.id) AS nights,
         (SELECT COUNT(*) FROM room_availability ra WHERE ra.booking_id = b.id AND ra.status = 'BOOKED') AS bookedNights
       FROM bookings b WHERE b.id = ?`,
      [booking.id],
    );
    const state = [row.status, paid, row.payments, row.nights, row.bookedNights].join();
    if (state === "CONFIRMED,1,1,2,2") summary.paid += 1;
    else if (state === "EXPIRED,0,0,0,0") summary.expired += 1;
    else summary.mixed += 1;
    if (row.status !== "EXPIRED") await cancel(booking);
  }
  summary.passed = summary.mixed === 0;
  return summary;
}

async function main() {
  const { version } = await one("SELECT VERSION() AS version");
  console.log(`MySQL ${version}, ${PARALLEL} parallel requests per round`);
  const rooms = [
    await lastRoom("1 free room", SINGLE_ROOM, 20),
    await lastRoom("Up to 4 free rooms", FOUR_ROOMS, 20),
    await lastRoom("1 room, overdue hold", SINGLE_ROOM, 120, 1),
    await lastRoom("4 rooms, overdue holds", FOUR_ROOMS, 120, 4),
  ];
  console.table(rooms);
  const repeated = await repeatedRequest();
  console.table([repeated]);
  const late = await latePayment();
  console.table([late]);
  const passed = [...rooms, repeated, late].every((result) => result.passed);
  console.log(passed ? "All concurrency tests passed." : "A concurrency test FAILED.");
  process.exitCode = passed ? 0 : 1;
}

main()
  .catch((error) => {
    console.error(error);
    process.exitCode = 1;
  })
  .finally(() => Promise.all([app.end(), root.end()]));
