// Calendar: the rooms of one hotel against 14 nights. It reads the data again every 5 seconds,
// so a booking from another window appears by itself.
import { api } from "/api.js";
import { copyTemplate, showMessage, stayDates } from "/show.js";
import { addDays, today } from "/stay-form.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const hotelList = find("#hotel");
const controls = [hotelList, find("#earlier"), find("#later")];

const NIGHTS = 14;
const WORDS = { OPEN: "Free", HELD: "Waiting", BOOKED: "Booked", CLOSED: "Closed" }; // short, for a small cell

let hotels = [];
let from = today; // the first night in the table
let lastRequest = 0;
let timer;

function roomHeading(text, scope) {
  const heading = document.createElement("th");
  heading.scope = scope;
  heading.textContent = text;
  return heading;
}

function showNight(night) {
  const date = new Date(`${night}T00:00:00Z`);
  find("#nights").append(copyTemplate("#night", {
    weekday: date.toLocaleDateString("en-US", { weekday: "short", timeZone: "UTC" }),
    day: date.getUTCDate(),
  }));
}

// `cells` holds the cells of this room from the API. A new room has no cells for past nights.
function showRoom(nights, cells) {
  const row = document.createElement("tr");
  row.append(roomHeading(cells[0].room_number, "row"));
  for (const night of nights) {
    const status = cells.find((cell) => cell.stay_date === night)?.status;
    const cell = copyTemplate("#cell", { word: status ? WORDS[status] : "No data" });
    // A free night is an empty white cell, so its word is only for screen readers
    if (!status || status === "OPEN") cell.querySelector("span").className = "visually-hidden";
    if (status) cell.dataset.status = status;
    else cell.append("–"); // an empty cell would mean "Free"
    row.append(cell);
  }
  find("#rooms").append(row);
}

function showCalendar(cells) {
  const nights = Array.from({ length: NIGHTS }, (_, index) => addDays(from, index));
  find("#dates").textContent = stayDates({ check_in: nights[0], check_out: nights.at(-1) });
  find("#nights").replaceChildren(roomHeading("Room", "col"));
  nights.forEach(showNight);

  // The API sends one row for each room and night. We put the rows of one room together.
  const rooms = Map.groupBy(cells, (cell) => cell.room_id);
  find("#rooms").replaceChildren();
  for (const roomCells of rooms.values()) showRoom(nights, roomCells);

  const hotel = hotels.find(({ property_id: id }) => id === Number(hotelList.value));
  find("#table").hidden = !rooms.size;
  find("#empty").hidden = rooms.size > 0;
  find("#empty").textContent = hotel.total_rooms ? "There are no nights for these dates." : "This hotel has no rooms yet.";
  find("#calendar").hidden = false;
}

// Reads the 14 nights, and 5 seconds after the answer it reads them again
async function load() {
  clearTimeout(timer);
  const request = ++lastRequest;
  try {
    const { data } = await api(`/host/properties/${hotelList.value}/calendar?from=${from}&to=${addDays(from, NIGHTS - 1)}`);
    if (request !== lastRequest) return; // an old answer: the hotel or the dates have changed
    showCalendar(data);
    showMessage(message, "");
  } catch (error) {
    if (request !== lastRequest) return;
    showMessage(message, error.message, "error"); // the last table stays
  }
  timer = setTimeout(load, 5000);
}

// After a click. The buttons are off only here, not while the page reads again by itself.
async function change(control, days = 0) {
  from = addDays(from, days);
  for (const element of controls) element.disabled = true;
  await load();
  for (const element of controls) element.disabled = false;
  if (document.activeElement === document.body) control.focus(); // a disabled button loses the keyboard focus
}

hotelList.addEventListener("change", () => change(hotelList));
find("#earlier").addEventListener("click", (event) => change(event.currentTarget, -7));
find("#later").addEventListener("click", (event) => change(event.currentTarget, 7));

try {
  // An admin gets all hotels, a host only their own
  ({ data: hotels } = await api("/host/properties?limit=100"));
  if (hotels.length) {
    hotelList.replaceChildren(...hotels.map((hotel) => new Option(hotel.property_name, hotel.property_id)));
    await load();
    find("#controls").hidden = false;
  } else {
    showMessage(message, "There are no hotels yet.");
  }
} catch (error) {
  showMessage(message, error.message, "error");
}
