// Dashboard of the admin: four numbers and four charts, read again every 60 seconds.
// `Chart` comes from /vendor/chart.umd.js, which the page loads before this script.
import { api } from "/api.js";
import { money, shortDate, showMessage } from "/show.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const periods = document.querySelectorAll("#periods button");
const color = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

const charts = {}; // the four charts by the id of their canvas
let dailyRows = []; // the days until today
let period = 30;

const sum = (rows, column) => rows.reduce((total, row) => total + row[column], 0);
const divide = (part, total) => (total ? part / total : 0); // without data 0, not "NaN"
const percent = (share) => `${(share * 100).toFixed(1)}%`;
const vietnamTime = (language, options) => new Intl.DateTimeFormat(language, { timeZone: "Asia/Ho_Chi_Minh", ...options })
  .format(new Date());

// The charts keep the full amounts, the same as in the CSV file. Only the axis is in million ₫.
const MONEY = { onAxis: (value) => value / 1_000_000, inTooltip: (value) => money(Math.round(value)) };
const PERCENT = { onAxis: (value) => value, inTooltip: (value) => `${value}%` };

const bars = (label, data) => ({ label, data, backgroundColor: color("--brand"), maxBarThickness: 44, order: 1 });
const line = (label, data) => ({ type: "line", label, data, borderColor: color("--amber"), backgroundColor: color("--amber"), pointRadius: 0, order: 0 });

// Makes the chart the first time. After that it only changes the data.
function showChart(id, labels, datasets, unit, horizontal = false) {
  const box = find(id).parentElement;
  box.hidden = !labels.length;
  box.nextElementSibling.hidden = labels.length > 0; // the text for an empty report
  if (charts[id]) {
    charts[id].data.labels = labels;
    datasets.forEach((dataset, index) => { charts[id].data.datasets[index].data = dataset.data; });
    charts[id].update();
    return;
  }
  const names = { grid: { display: false }, ticks: { maxRotation: 0, autoSkip: !horizontal } };
  if (horizontal) names.afterFit = (scale) => { scale.width = 160; }; // or Chart.js cuts long hotel names in a small window
  const values = { beginAtZero: true, border: { display: false }, grid: { color: color("--line") }, ticks: { callback: unit.onAxis, maxTicksLimit: 6 } };
  charts[id] = new Chart(find(id), {
    type: "bar",
    data: { labels, datasets },
    options: {
      indexAxis: horizontal ? "y" : "x",
      maintainAspectRatio: false,
      animation: false,
      interaction: { mode: "index", axis: horizontal ? "y" : "x", intersect: false },
      scales: horizontal ? { x: values, y: names } : { x: names, y: values },
      plugins: {
        legend: { display: false }, // the text below the chart explains the colours
        tooltip: { callbacks: { label: ({ dataset, raw }) => `${dataset.label}: ${unit.inTooltip(raw)}` } },
      },
    },
  });
}

function showDailyChart() {
  const rows = dailyRows.slice(-period);
  showChart("#daily-chart", rows.map((row) => shortDate(row.stat_date).split(",")[0]), [
    bars("Revenue", rows.map((row) => row.daily_revenue)),
    line("7-day average", rows.map((row) => row.moving_avg_7d_revenue)),
  ], MONEY);
}

function showNumbers(occupancy, cancellation) {
  const bookedNights = sum(occupancy, "booked_nights_90d");
  find("#revenue").textContent = money(sum(dailyRows.slice(-30), "daily_revenue"));
  find("#occupancy").textContent = percent(divide(bookedNights, sum(occupancy, "sellable_nights_90d")));
  find("#price").textContent = money(Math.round(divide(sum(occupancy, "revenue_90d"), bookedNights)));
  find("#cancelled").textContent = percent(divide(sum(cancellation, "cancelled_bookings"), sum(cancellation, "total_bookings")));
}

async function readReport(name) {
  const { data } = await api(`/reports/${name}`);
  return data;
}

async function update() {
  try {
    const [daily, monthly, hotels, occupancy, cancellation] = await Promise.all(
      ["daily-revenue", "monthly-revenue", "top-properties", "occupancy", "cancellation"].map(readReport));
    const today = vietnamTime("en-CA");
    dailyRows = daily.filter((row) => row.stat_date <= today); // the report also has future days
    occupancy.sort((a, b) => b.occupancy_rate_pct - a.occupancy_rate_pct);

    find("#dashboard").hidden = false; // before the charts, because they need the size of their box
    showNumbers(occupancy, cancellation);
    showDailyChart();
    showChart("#monthly-chart", monthly.map((row) => shortDate(`${row.year_month_label}-01`).split(" ")[0]),
      [bars("Revenue", monthly.map((row) => row.monthly_revenue))], MONEY);
    showChart("#hotel-chart", hotels.map((row) => row.property_name),
      [bars("Revenue", hotels.map((row) => row.total_revenue))], MONEY, true);
    showChart("#occupancy-chart", occupancy.map((row) => row.property_name),
      [bars("Occupancy", occupancy.map((row) => row.occupancy_rate_pct))], PERCENT, true);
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

Chart.defaults.font.family = "Archivo";
Chart.defaults.color = color("--ink");
await document.fonts.load("1rem Archivo").catch(() => {}); // a canvas does not wait for the font

const timer = setInterval(update, 60_000);
update();
