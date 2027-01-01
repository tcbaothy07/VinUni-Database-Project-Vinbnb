// Hotel page: the hotel itself, the booking box with its rooms for the chosen dates, and the reviews
import { api } from "/api.js";
import { copyTemplate, count, dateText, money, showMessage, showPhoto, showScore } from "/show.js";
import { addDays, checkStay, countNights, fillStay, setBusy, today } from "/stay-form.js";

const find = (selector) => document.querySelector(selector);
const form = find("#stay-form");
const { checkIn, checkOut, guests } = form.elements;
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
  document.querySelectorAll(".main-photo, .photos img").forEach((image, index) => showPhoto(image, hotel.property_id, index + 1));

  for (const { name, icon } of hotel.amenities) {
    const item = copyTemplate("#facility", { name });
    const image = item.querySelector("img");
    image.addEventListener("error", () => image.remove()); // a new facility without a picture
    image.src = `/icons/${icon}.svg`;
    find("#facilities").append(item);
  }
  if (!hotel.amenities.length) find("#facilities").replaceWith("No facilities listed.");
}

function showReviews(hotel) {
  const { reviews, review_count: total } = hotel;
  showScore(find("#review-score"), hotel);
  for (const review of reviews) {
    const item = copyTemplate("#review", {
      comment: review.comment,
      from: `${review.guest}, ${review.rating} out of 5, ${dateText(review.created_at.slice(0, 10))}`,
    });
    if (!review.comment) item.firstElementChild.remove(); // a comment is optional
    find("#reviews").append(item);
  }
  if (!total) return;
  // One bar for each number of stars
  for (const stars of [5, 4, 3, 2, 1]) {
    const number = reviews.filter((review) => review.rating === stars).length;
    const bar = copyTemplate("#bar", { stars: count(stars, "star"), number });
    bar.style.setProperty("--share", `${(number / reviews.length) * 100}%`);
    find("#bars").append(bar);
  }
  // The API sends the 20 newest reviews, so the bars and the list show only these
  if (total > reviews.length) find("#review-note").textContent = `The newest ${reviews.length} of ${total} reviews`;
}

// ---- Booking box ---------------------------------------------------------------

const chosenRoom = () => find("#room-rows :checked");

// `free` is the row of this room type in /search. It is missing if the room type is not free or too small.
function showRoomType(roomType, free) {
  const tooSmall = roomType.capacity < Number(guests.value);
  const room = copyTemplate("#room", {
    name: roomType.name,
    description: roomType.description,
    capacity: `For ${count(roomType.capacity, "guest")}`,
    price: free ? money(free.min_stay_total) : "",
    rooms: free ? `${count(free.available_rooms, "room")} left`
      : tooSmall ? "too small for your group" : "sold out for these dates",
  });
  if (free?.available_rooms === 1) {
    const rooms = room.querySelector("[data-text='rooms']");
    rooms.textContent = "Only 1 room left";
    rooms.className = "last-room";
  }
  const choice = room.querySelector("input");
  choice.value = roomType.id;
  choice.disabled = !free;
  room.classList.toggle("off", !free);
  if (free) {
    choice.checked = !chosenRoom(); // the first free room is chosen
    choice.dataset.price = money(free.min_stay_total);
    // One key for each room. Every click sends the same key, so the API makes only one booking.
    // "Change search" and the back button load the page again, and that makes new keys.
    choice.dataset.key = crypto.randomUUID();
  }
  find("#room-rows").append(room);
}

// Shows the price of the chosen room. "Reserve" is off without a free room, while a request runs, and for old prices.
function updateBox() {
  const room = chosenRoom();
  find("#total").textContent = room?.dataset.price ?? "";
  find("#reserve").disabled = !room || isReserving || hasOldPrices;
  find("#room-rows").disabled = isReserving; // no other room while a request runs
  if (!hasOldPrices) return;
  find("#free-until").hidden = true; // this date is old too
  showMessage(roomMessage, 'Press "Change search" to see the new price.');
}

async function reserve() {
  const { value: roomTypeId, dataset: { key } } = chosenRoom();
  isReserving = true;
  updateBox();
  showMessage(roomMessage, "Reserving your room...");
  try {
    const { data: booking } = await api("/bookings", {
      method: "POST",
      headers: { "Idempotency-Key": key },
      body: { roomTypeId, checkIn: checkIn.value, checkOut: checkOut.value, guestCount: guests.value },
    });
    location.href = `/bookings/${booking.booking_id}`; // the button stays off until the new page opens
  } catch (error) {
    showMessage(roomMessage, error.message, "error");
    isReserving = false;
    updateBox();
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
    const isFree = freeTypes.length > 0;
    find("#room-rows").hidden = !hotel.room_types.length;
    find("#total-row").hidden = !isFree;
    find("#stay").textContent = `${count(countNights(form), "night")}, ${count(Number(guests.value), "guest")}`;
    // Free until the day before check-in, so not for a stay that starts today
    find("#free-until").hidden = !isFree || checkIn.value <= today;
    find("#free-until").textContent = `Free cancellation until ${dateText(addDays(checkIn.value, -1))}`;
    showMessage(roomMessage, isFree ? "" : hotel.room_types.length
      ? "No room is free for these dates and guests. Please try other dates or fewer guests." : "This hotel has no rooms yet.");
    updateBox();
  } catch (error) {
    showMessage(roomMessage, error.message, "error");
  } finally {
    setBusy(form, false);
  }
}

fillStay(form);
form.addEventListener("input", () => {
  hasOldPrices = true;
  updateBox();
});
form.addEventListener("submit", (event) => {
  // With the same dates and guests the browser would only scroll to #rooms, so we load the page again
  if (location.search !== `?${new URLSearchParams(new FormData(form))}`) return;
  event.preventDefault();
  location.reload();
});
find("#room-rows").addEventListener("change", updateBox);
find("#reserve").addEventListener("click", reserve);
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
