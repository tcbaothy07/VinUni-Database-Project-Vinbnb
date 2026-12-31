// Hotel page: the hotel itself, its rooms for the chosen dates, and its reviews
import { api } from "/api.js";
import { copyTemplate, count, dateText, money, showMessage, showPhoto, showScore } from "/show.js";
import { checkStay, countNights, fillStay, setBusy } from "/stay-form.js";

const find = (selector) => document.querySelector(selector);
const form = find("#stay-form");
const roomMessage = find("#room-message");
const propertyId = location.pathname.split("/")[2]; // /properties/2
let isReserving = false;
let hasOldPrices = false; // true when the guest changed a field after the search

function showHotel(hotel) {
  document.title = `${hotel.property_name} | Vinbnb`;
  find("#name").textContent = hotel.property_name;
  find("#address").textContent = `${hotel.address}, ${hotel.city}`;
  find("#description").textContent = hotel.description;
  showScore(find("#score"), hotel);
  document.querySelectorAll(".photos img").forEach((image, index) => showPhoto(image, hotel.property_id, index + 1));

  for (const { name } of hotel.amenities) {
    const item = document.createElement("li");
    item.textContent = name;
    find("#facilities").append(item);
  }
  if (!hotel.amenities.length) find("#facilities").replaceWith("No facilities listed.");
}

function showReviews({ reviews, review_count: total }) {
  for (const review of reviews) {
    find("#reviews").append(copyTemplate("#review", {
      rating: `${review.rating} out of 5`,
      date: dateText(review.created_at.slice(0, 10)),
      comment: review.comment,
    }));
  }
  // The API sends the 20 newest reviews
  if (total > reviews.length) find("#review-note").textContent = `The newest ${reviews.length} of ${total} reviews`;
  if (!total) find("#review-note").textContent = "No reviews yet";
}

// `free` is the row of this room type in /search. It is missing if the room type is not free or too small.
function showRoomType(roomType, free) {
  const tooSmall = roomType.capacity < Number(form.elements.guests.value);
  const row = copyTemplate("#room-row", {
    name: roomType.name,
    description: roomType.description,
    capacity: count(roomType.capacity, "guest"),
    price: free ? money(free.min_stay_total) : "",
    rooms: free ? `${count(free.available_rooms, "room")} left`
      : tooSmall ? "Too small for your group" : "Sold out for these dates",
  });
  if (free?.available_rooms === 1) {
    const rooms = row.querySelector("[data-text='rooms']");
    rooms.textContent = "Only 1 room left";
    rooms.className = "small last-room";
  }
  row.querySelector(".good").hidden = !free;
  // One key for each row. Every click sends the same key, so the API makes only one booking.
  // "Change search" and the back button load the page again, and that makes new keys.
  const button = row.querySelector("button");
  if (free) button.dataset.key = crypto.randomUUID();
  button.addEventListener("click", () => reserve(roomType.id, button.dataset.key));
  find("#room-rows").append(row);
}

// "Reserve" is off for a room type that is not free (it has no key), while a request runs, and for old prices
function updateReserve() {
  for (const button of document.querySelectorAll("#room-rows button")) {
    button.disabled = !button.dataset.key || isReserving || hasOldPrices;
  }
  if (hasOldPrices) showMessage(roomMessage, 'Press "Change search" to see the new price.');
}

async function reserve(roomTypeId, key) {
  const { checkIn, checkOut, guests } = form.elements;
  isReserving = true;
  updateReserve();
  showMessage(roomMessage, "Reserving your room...");
  try {
    const { data: booking } = await api("/bookings", {
      method: "POST",
      headers: { "Idempotency-Key": key },
      body: { roomTypeId, checkIn: checkIn.value, checkOut: checkOut.value, guestCount: guests.value },
    });
    location.href = `/bookings/${booking.booking_id}`; // the buttons stay off until the new page opens
  } catch (error) {
    showMessage(roomMessage, error.message, "error");
    isReserving = false;
    updateReserve();
  }
}

async function searchRooms(hotel) {
  setBusy(form, true);
  try {
    checkStay(form);
    const values = new URLSearchParams(new FormData(form));
    values.set("city", hotel.city);
    values.set("limit", 99);
    const { data } = await api(`/search?${values}`);
    // The API searches a whole city, so we keep only the rows of this hotel
    const freeTypes = data.filter((row) => row.property_id === hotel.property_id);
    for (const roomType of hotel.room_types) {
      showRoomType(roomType, freeTypes.find((row) => row.room_type_id === roomType.id));
    }
    find("#price-title").textContent = `Price for ${count(countNights(form), "night")}`;
    find("#room-table").hidden = !hotel.room_types.length;
    showMessage(roomMessage, hotel.room_types.length ? "" : "This hotel has no rooms yet.");
    updateReserve();
  } catch (error) {
    showMessage(roomMessage, error.message, "error");
  } finally {
    setBusy(form, false);
  }
}

fillStay(form);
form.addEventListener("input", () => {
  hasOldPrices = true;
  updateReserve();
});
try {
  const { data: hotel } = await api(`/properties/${propertyId}`);
  showHotel(hotel);
  showReviews(hotel);
  showMessage(find("#message"), "");
  find("#hotel").hidden = false;
  if (location.hash === "#rooms") find("#rooms").scrollIntoView(); // after "Change search"
  await searchRooms(hotel);
} catch (error) {
  // VALIDATION_ERROR: the address has no number, like /properties/abc
  const isMissing = ["VALIDATION_ERROR", "PROPERTY_NOT_FOUND"].includes(error.code);
  showMessage(find("#message"), isMissing ? "This hotel does not exist." : error.message, "error");
}
