// Hotels: the list with filters, sort and pages, and the form for a new hotel.
// The API gives an admin all hotels and a host only their own.
import { api } from "/api.js";
import { clearForm, onSubmit } from "/form.js";
import { copyTemplate, count, money, showMessage, showPages, showStatus } from "/show.js";
import { fillCities } from "/stay-form.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const filters = find("#filters");
const addForm = find("#add-form");
const addDialog = find("#add-dialog");

let page = 1;
let lastRequest = 0;
let timer; // waits until you stop typing

function showHotel(hotel) {
  const row = copyTemplate("#row", {
    name: hotel.property_name,
    city: hotel.city,
    types: hotel.room_type_count,
    rooms: hotel.total_rooms,
    price: hotel.room_type_count ? money(hotel.min_base_price) : "No price yet",
    rating: hotel.review_count ? `${hotel.avg_rating.toFixed(1)} (${count(hotel.review_count, "review")})` : "No reviews yet",
  });
  showStatus(row.querySelector(".status"), hotel.status);
  const link = row.querySelector("a");
  link.href = `/manage/${hotel.property_id}`;
  link.ariaLabel = `Edit ${hotel.property_name}`;
  find("#rows").append(row);
}

// Reads one page of the list. successText is the message after a change.
async function load(number, successText = "") {
  clearTimeout(timer);
  const request = ++lastRequest;
  const values = new URLSearchParams({ page: number, limit: 10 });
  for (const [name, value] of new FormData(filters)) if (value) values.set(name, value); // no empty fields
  try {
    const { data: hotels, meta } = await api(`/host/properties?${values}`);
    if (request !== lastRequest) return; // an old answer that comes too late
    if (!hotels.length && number > 1) return await load(1, successText); // the last hotel of this page is gone
    page = number;
    find("#rows").replaceChildren();
    hotels.forEach(showHotel);
    find("#table").hidden = !hotels.length;
    find("#empty").hidden = hotels.length > 0;
    const { q, city, status } = filters.elements;
    find("#empty").textContent = q.value || city.value || status.value ? "No hotel matches these filters." : "There are no hotels yet.";
    showPages(find("#pages"), meta, load);
    showMessage(message, successText, "success");
    find("#hotels").hidden = false;
    find("#add").hidden = false;
  } catch (error) {
    if (request === lastRequest) showMessage(message, error.message, "error");
  }
}

// The API has no list of cities, so we take them from the hotels
async function start(successText) {
  try {
    const { data } = await api("/host/properties?limit=100");
    filters.elements.city.length = 1; // keeps only "All"
    fillCities(filters, data);
    await load(1, successText);
  } catch (error) {
    showMessage(message, error.message, "error");
  }
}

filters.addEventListener("submit", (event) => event.preventDefault()); // the Enter key
filters.addEventListener("input", () => {
  clearTimeout(timer);
  timer = setTimeout(() => load(1), 300);
});

find("#add").addEventListener("click", () => {
  clearForm(addForm);
  addDialog.showModal();
});
find("#add-close").addEventListener("click", () => addDialog.close());
onSubmit(addForm, async (values) => {
  await api("/host/properties", { method: "POST", body: values });
  addDialog.close();
  filters.reset(); // "Newest" shows the new hotel in the first row
  await start(`${values.name} was added.`);
});

// The back button can show the old list, for example before a hotel was changed
addEventListener("pageshow", (event) => { if (event.persisted) load(page); });

start();
