// Search results: one card for each hotel, with its cheapest free room type
import { api } from "/api.js";
import { copyTemplate, count, money, showMessage, showPhoto, showScore } from "/show.js";
import { checkStay, fillCities, fillStay, setBusy, today } from "/stay-form.js";

const form = document.querySelector("#search-form");
const message = document.querySelector("#message");
const { checkIn, checkOut, guests, minPrice, maxPrice, sort } = form.elements;

// The API sends one row for each room type. We keep the cheapest row of every hotel.
// delete() moves the hotel to the end, so "Highest price" follows the price on the card.
function cheapestPerHotel(rows) {
  const hotels = new Map();
  for (const row of rows) {
    const best = hotels.get(row.property_id);
    if (best && best.min_stay_total <= row.min_stay_total) continue;
    hotels.delete(row.property_id);
    hotels.set(row.property_id, row);
  }
  return [...hotels.values()];
}

function showHotel(row) {
  const card = copyTemplate("#hotel-card", {
    name: row.property_name,
    address: `${row.address}, ${row.city}`,
    room: row.room_type_name,
    capacity: `Up to ${count(row.capacity, "guest")}`,
    stay: `${count(row.night_count, "night")}, ${count(Number(guests.value), "guest")}`,
    price: money(row.min_stay_total),
    night: `${money(Math.round(row.avg_nightly_price))} a night`, // the price filter uses this number
  });
  const stay = new URLSearchParams({ checkIn: checkIn.value, checkOut: checkOut.value, guests: guests.value });
  const address = `/properties/${row.property_id}?${stay}`;
  card.querySelector("h2 a").href = address;
  card.querySelector(".button").href = `${address}#rooms`; // "See rooms" opens the hotel page at its rooms
  card.querySelector("[data-text='night']").hidden = row.night_count === 1; // the same as the total
  card.querySelector(".good").hidden = checkIn.value <= today; // a paid stay that starts today cannot be cancelled
  card.querySelector(".last-room").hidden = row.available_rooms !== 1;
  showPhoto(card.querySelector("img"), row.property_id);
  showScore(card.querySelector(".score"), row);
  document.querySelector("#hotels").append(card);
}

async function search() {
  checkStay(form);
  const values = new URLSearchParams({ limit: 99 });
  for (const [name, value] of new FormData(form)) if (value) values.set(name, value); // no empty fields
  const { data: rows } = await api(`/search?${values}`);

  const hotels = cheapestPerHotel(rows);
  document.querySelector("#title").textContent = hotels.length ? `${count(hotels.length, "hotel")} found` : "No hotels found";
  hotels.forEach(showHotel);
  const nothing = minPrice.value || maxPrice.value
    ? "No hotel has a room in this price range on these nights. Try another price."
    : "No hotel is free on all of these nights. Try other dates or another city.";
  showMessage(message, hotels.length ? "" : nothing);
}

// The highest price cannot be below the lowest price
const limitMaxPrice = () => { maxPrice.min = minPrice.value || 0; };

fillStay(form);
limitMaxPrice();
minPrice.addEventListener("input", limitMaxPrice);
sort.addEventListener("change", () => form.requestSubmit());

setBusy(form, true);
try {
  const { data: allHotels } = await api("/properties?limit=100");
  fillCities(form, allHotels); // before the search, because the city is part of it
  await search();
} catch (error) {
  showMessage(message, error.message, "error");
} finally {
  setBusy(form, false);
}
