// Dashboard of the admin: findings, four numbers and five charts, read again every 60 seconds.
// `Chart` comes from /vendor/chart.umd.js, which the page loads before this script.
import { api } from "/api.js";
import { money, shortDate, showMessage } from "/show.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const periods = document.querySelectorAll("#periods button");
const color = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

const charts = {}; // the charts by the id of their canvas
let dailyRows = []; // the days until today
let hotelRows = []; // the same days, one row for each hotel and day
let hotelColors = new Map(); // every hotel has one colour, the same in all charts
let period = 30;

const sum = (rows, column) => rows.reduce((total, row) => total + row[column], 0);
const divide = (part, total) => (total ? part / total : 0); // without data 0, not "NaN"
const percent = (share) => `${(share * 100).toFixed(1)}%`;
const vietnamTime = (language, options) => new Intl.DateTimeFormat(language, { timeZone: "Asia/Ho_Chi_Minh", ...options })
  .format(new Date());
const monthName = (month) => shortDate(`${month}-01`).split(" ")[0]; // "2026-12" becomes "Dec"

// The charts keep the full amounts, the same as in the CSV file. Only the written numbers are short.
const MONEY = { short: (value) => (value / 1_000_000).toFixed(1), full: (value) => money(Math.round(value)) };
const PERCENT = { short: (value) => `${value.toFixed(1)}%`, full: (value) => `${value}%` };
const BOOKINGS = { short: String, full: String };

// ---- Charts ------------------------------------------------------------------

// A small Chart.js plugin: writes the value at the end of each bar
const barValues = {
  id: "barValues",
  afterDatasetsDraw(chart, _args, { unit, horizontal }) {
    const { ctx } = chart;
    ctx.save();
    ctx.font = "600 13px Manrope";
    ctx.fillStyle = color("--ink");
    ctx.textAlign = horizontal ? "left" : "center";
    ctx.textBaseline = horizontal ? "middle" : "bottom";
    chart.getDatasetMeta(0).data.forEach((bar, index) => {
      const text = unit.short(chart.data.datasets[0].data[index]);
      ctx.fillText(text, bar.x + (horizontal ? 6 : 0), bar.y - (horizontal ? 0 : 4));
    });
    ctx.restore();
  },
};

// colors = one colour, or a list with one colour for each bar
const bars = (label, data, colors) => ({ label, data, backgroundColor: colors, borderRadius: 3, borderSkipped: "start", borderColor: "#fff", borderWidth: 1, maxBarThickness: 44, order: 1 });

// The hotels with bookings get the colours --hotel-1 to --hotel-5 in the order of their number. All others are grey.
function giveColors(occupancy) {
  const hotels = occupancy.filter((row) => row.booked_nights_90d > 0).sort((a, b) => a.property_id - b.property_id);
  hotelColors = new Map(hotels.slice(0, 5).map((row, index) => [row.property_id, color(`--hotel-${index + 1}`)]));
}
const hotelColor = (row) => hotelColors.get(row.property_id) ?? color("--chart-expired");

// Makes the chart the first time. After that it only changes the data.
// options: horizontal = names on the left, stacked = datasets on top of each other, written = values at the bars
function showChart(id, labels, datasets, unit, { horizontal = false, stacked = false, written = false } = {}) {
  const box = find(id).parentElement;
  box.hidden = !labels.length;
  box.nextElementSibling.hidden = labels.length > 0; // the text for an empty report
  if (charts[id]) {
    charts[id].data = { labels, datasets };
    charts[id].update();
    return;
  }
  const names = { stacked, border: { display: false }, grid: { display: false }, ticks: { maxRotation: 0, autoSkip: !horizontal } };
  if (horizontal) names.afterFit = (scale) => { scale.width = 170; }; // or Chart.js cuts long hotel names
  const values = {
    stacked, display: !written, beginAtZero: true, grace: written ? "15%" : 0, border: { display: false },
    grid: { color: color("--line") }, ticks: { callback: (value) => (unit === MONEY ? value / 1_000_000 : value), maxTicksLimit: 4 },
  };
  charts[id] = new Chart(find(id), {
    type: "bar",
    data: { labels, datasets },
    plugins: written ? [barValues] : [],
    options: {
      indexAxis: horizontal ? "y" : "x",
      maintainAspectRatio: false,
      animation: false,
      interaction: { mode: "index", axis: horizontal ? "y" : "x", intersect: false },
      scales: horizontal ? { x: values, y: names } : { x: names, y: values },
      plugins: {
        barValues: { unit, horizontal },
        legend: { display: false }, // the text below the chart explains the colours
        tooltip: { callbacks: { label: ({ dataset, raw }) => `${dataset.label}: ${unit.full(raw)}` } },
      },
    },
  });
}

// One bar for each day, made of one piece for each hotel
function showDailyChart() {
  const days = dailyRows.slice(-period);
  const hotels = Object.values(Object.groupBy(hotelRows, (row) => row.property_id)).filter((rows) => sum(rows, "revenue") > 0);
  const datasets = hotels.map((rows) => {
    const revenueOf = new Map(rows.map((row) => [row.stat_date, row.revenue]));
    return bars(rows[0].property_name, days.map((day) => revenueOf.get(day.stat_date) ?? 0), hotelColor(rows[0]));
  });
  const average = { type: "line", stack: "average", label: "7-day average", data: days.map((day) => day.moving_avg_7d_revenue),
    borderColor: color("--chart-line"), backgroundColor: color("--chart-line"), borderWidth: 2.5, pointRadius: 0, order: 0 };
  showChart("#daily-chart", days.map((day) => shortDate(day.stat_date).split(",")[0]), [...datasets, average], MONEY, { stacked: true });
  find("#hotel-keys").replaceChildren(...datasets.map((dataset) => makeKey(dataset.label, dataset.backgroundColor)));
}

// The small coloured square with a name, below a chart
function makeKey(text, background) {
  const key = document.createElement("span");
  key.className = "key";
  key.style.setProperty("--key", background);
  key.textContent = text;
  return key;
}

// The report starts in the middle of a month, and the current month is still running
function showMonthlyChart(rows, today) {
  const isComplete = (row, index) => index > 0 && row.year_month_label < today.slice(0, 7);
  const dataset = bars("Revenue", rows.map((row) => row.monthly_revenue), color("--chart-month"));
  dataset.backgroundColor = rows.map((row, index) => color("--chart-month") + (isComplete(row, index) ? "" : "73")); // 73 = 45% strong
  showChart("#monthly-chart", rows.map((row) => monthName(row.year_month_label)), [dataset], MONEY, { written: true });
}

// The report has one row for each hotel and month. We add the hotels of a month together.
function showBookingChart(rows, today) {
  const months = [...new Set(rows.map((row) => row.booking_month))].filter((month) => month <= today.slice(0, 7)).sort();
  const perMonth = (column) => months.map((month) => sum(rows.filter((row) => row.booking_month === month), column));
  showChart("#booking-chart", months.map(monthName), [
    bars("Successful", perMonth("successful_bookings"), color("--chart-success")),
    bars("Cancelled", perMonth("cancelled_bookings"), color("--chart-cancelled")),
    bars("Not paid in time", perMonth("expired_bookings"), color("--chart-expired")),
  ], BOOKINGS, { stacked: true });
}

// ---- Numbers and findings ----------------------------------------------------

function summary(rows) {
  const revenue = sum(rows, "daily_revenue");
  const nights = sum(rows, "nights_sold");
  return { revenue, occupancy: divide(nights, sum(rows, "total_rooms")), price: divide(revenue, nights) };
}

// "▲ 8.9% vs the 30 days before"
function showChange(id, difference, unit) {
  const isUp = difference >= 0;
  const value = document.createElement("span");
  value.className = isUp ? "up" : "down";
  value.textContent = `${isUp ? "▲" : "▼"} ${Math.abs(difference * 100).toFixed(1)}${unit}`;
  find(id).replaceChildren(value, " vs the 30 days before");
}

function showNumbers(cancellation) {
  const now = summary(dailyRows.slice(-30));
  const before = summary(dailyRows.slice(-60, -30));
  find("#revenue").textContent = money(now.revenue);
  find("#occupancy").textContent = percent(now.occupancy);
  find("#price").textContent = money(Math.round(now.price));
  showChange("#revenue-change", divide(now.revenue - before.revenue, before.revenue), "%");
  showChange("#occupancy-change", now.occupancy - before.occupancy, " points");
  showChange("#price-change", divide(now.price - before.price, before.price), "%");

  const cancelled = sum(cancellation, "cancelled_bookings");
  const all = sum(cancellation, "total_bookings");
  find("#cancelled").textContent = percent(divide(cancelled, all));
  find("#cancelled-count").textContent = `${cancelled} of ${all} bookings`;
}

// Three lines, calculated from the same reports as the charts
function showFindings(hotels, occupancy) {
  const texts = [];
  const best = hotels[0];
  if (best?.total_revenue) texts.push(`Top hotel by revenue: ${best.property_name} (${best.revenue_share_pct.toFixed(0)}%)`);

  const emptiest = occupancy.filter((row) => row.booked_nights_90d > 0).at(-1); // without closed hotels
  if (emptiest) texts.push(`Lowest occupancy: ${emptiest.property_name} (${emptiest.occupancy_rate_pct.toFixed(1)}%, last 90 days)`);

  const isWeekend = (row) => [5, 6].includes(new Date(`${row.stat_date}T00:00:00Z`).getUTCDay()); // Friday and Saturday night
  const average = (rows) => divide(sum(rows, "daily_revenue"), rows.length);
  const other = average(dailyRows.filter((row) => !isWeekend(row)));
  const difference = divide(average(dailyRows.filter(isWeekend)) - other, other) * 100;
  if (other) texts.push(`Friday and Saturday revenue: ${Math.abs(difference).toFixed(0)}% ${difference >= 0 ? "higher" : "lower"} than other days`);

  find("#findings").replaceChildren(...texts.map((text) => {
    const item = document.createElement("li");
    item.textContent = text;
    return item;
  }));
}

// ---- Reading -----------------------------------------------------------------

async function readReport(name) {
  const { data } = await api(`/reports/${name}`);
  return data;
}

async function update() {
  try {
    const [daily, dailyPerHotel, monthly, hotels, occupancy, cancellation] = await Promise.all(
      ["daily-revenue", "property-revenue", "monthly-revenue", "top-properties", "occupancy", "cancellation"].map(readReport));
    const today = vietnamTime("en-CA");
    dailyRows = daily.filter((row) => row.stat_date <= today); // the report also has future days
    hotelRows = dailyPerHotel.filter((row) => row.stat_date <= today);
    giveColors(occupancy);
    occupancy.sort((a, b) => b.occupancy_rate_pct - a.occupancy_rate_pct);

    find("#dashboard").hidden = false; // before the charts, because they need the size of their box
    showFindings(hotels, occupancy);
    showNumbers(cancellation);
    showDailyChart();
    showMonthlyChart(monthly, today);
    showBookingChart(cancellation, today);
    showChart("#hotel-chart", hotels.map((row) => row.property_name),
      [bars("Revenue", hotels.map((row) => row.total_revenue), hotels.map(hotelColor))], MONEY, { horizontal: true, written: true });
    showChart("#occupancy-chart", occupancy.map((row) => row.property_name),
      [bars("Occupancy", occupancy.map((row) => row.occupancy_rate_pct), occupancy.map(hotelColor))], PERCENT, { horizontal: true, written: true });
    find("#updated").textContent = `Updated at ${vietnamTime("en-GB", { hour: "2-digit", minute: "2-digit" })}`;
    showMessage(message, "");
  } catch (error) {
    // The old numbers stay on the page, and the next reading tries again
    showMessage(message, error.message, "error");
    if (error.code !== "FORBIDDEN") return;
    showMessage(message, "You have no access to this page", "error");
    find("#dashboard").hidden = true;
    find("#updated").textContent = "";
    clearInterval(timer);
  }
}

for (const button of periods) {
  button.addEventListener("click", () => {
    period = Number(button.value);
    for (const other of periods) other.ariaPressed = String(other === button);
    showDailyChart();
  });
}

Chart.defaults.font.family = "Manrope";
Chart.defaults.color = color("--ink");
await document.fonts.load("600 1rem Manrope").catch(() => {}); // a canvas does not wait for the font

const timer = setInterval(update, 60_000);
update();
