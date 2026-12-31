// Audit log: who changed what. The database saves the fields of a record before and after a change,
// and this page shows only the fields that differ.
import { api } from "/api.js";
import { copyTemplate, dateTime, money, ROLE_WORDS, shortDate, showMessage, showPages, STATUS_WORDS, stayDates } from "/show.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const filters = find("#filters");

// For room_availability, record_id is the room type that got the new prices
const RECORD_WORDS = {
  bookings: "Booking", payments: "Payment", room_types: "Room type",
  room_availability: "Prices of room type", users: "User",
};
const ACTION_WORDS = { INSERT: "Created", UPDATE: "Changed", DELETE: "Deleted" };

let lastRequest = 0;

// "hold_expires_at" becomes "Hold expires at"
const fieldName = (field) => (field[0].toUpperCase() + field.slice(1)).replaceAll("_", " ");

function valueText(field, value) {
  if (value === undefined || value === null) return "";
  if (field === "status") return STATUS_WORDS[value] ?? value;
  if (field === "role") return ROLE_WORDS[value] ?? value;
  if (typeof value === "number" && /amount|price/.test(field)) return money(value);
  if (/^\d{4}-\d{2}-\d{2}$/.test(value)) return shortDate(value);
  if (/^\d{4}-\d{2}-\d{2} \d{2}:/.test(value)) return dateTime(value);
  return String(value);
}

// A new record has no old data, and a deleted record has no new data
function compare(oldData, newData) {
  const before = oldData ?? {};
  const after = newData ?? {};
  const fields = Object.keys({ ...before, ...after });
  return fields
    .map((field) => ({ label: fieldName(field), before: valueText(field, before[field]), after: valueText(field, after[field]) }))
    .filter((change) => change.before !== change.after);
}

// A price change has other field names before (min_old_price, max_old_price) than after (new_price)
function comparePrices(oldData, newData) {
  if (!oldData.matching_rows) return []; // all nights were booked, so no price changed
  const { min_old_price: lowest, max_old_price: highest } = oldData;
  const { start_date: start, end_date: end, new_price: price } = newData;
  return [
    { label: `Nights ${start === end ? shortDate(start) : stayDates({ check_in: start, check_out: end })}`, before: "", after: "" },
    { label: "Price", before: lowest === highest ? money(lowest) : `${money(lowest)} to ${money(highest)}`, after: money(price) },
  ];
}

function showRow(entry) {
  const isSystem = entry.actor_role === "SYSTEM"; // no person: for example a booking that expired
  const row = copyTemplate("#row", {
    time: dateTime(entry.changed_at),
    who: isSystem ? "System" : entry.actor_name,
    role: isSystem ? "" : ROLE_WORDS[entry.actor_role],
    record: `${RECORD_WORDS[entry.table_name]} ${entry.record_id}`,
    action: ACTION_WORDS[entry.action],
  });
  const changes = (entry.table_name === "room_availability" ? comparePrices : compare)(entry.old_data, entry.new_data);
  const cell = row.querySelector(".changes");
  for (const change of changes) cell.append(copyTemplate("#change", change));
  if (!changes.length) cell.textContent = "No change in the saved fields";
  find("#rows").append(row);
}

async function load(number) {
  const request = ++lastRequest;
  const values = new URLSearchParams({ page: number, limit: 20 });
  if (filters.elements.table.value) values.set("table", filters.elements.table.value);
  try {
    const { data: entries, meta } = await api(`/admin/audit?${values}`);
    if (request !== lastRequest) return; // an old answer that comes too late
    find("#rows").replaceChildren();
    entries.forEach(showRow);
    find("#table").hidden = !entries.length;
    find("#empty").hidden = entries.length > 0;
    showPages(find("#pages"), meta, load);
    showMessage(message, "");
    find("#audit").hidden = false;
  } catch (error) {
    if (request === lastRequest) showMessage(message, error.message, "error");
  }
}

filters.addEventListener("submit", (event) => event.preventDefault());
filters.addEventListener("change", () => load(1));

load(1);
