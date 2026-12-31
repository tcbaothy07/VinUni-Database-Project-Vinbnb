// Hotel page: the hotel itself, its rooms for the chosen dates, and its reviews
import { api } from "/api.js";
import { copyTemplate, count, dateText, money, showMessage, showPhoto, showScore } from "/show.js";
import { checkStay, countNights, fillStay, setBusy } from "/stay-form.js";

const find = (selector) => document.querySelector(selector);
const form = find("#stay-form");
const propertyId = location.pathname.split("/")[2]; // /properties/2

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
  row.querySelector("button").disabled = !free; // step 3 adds what the button does
  find("#room-rows").append(row);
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
    showMessage(find("#room-message"), hotel.room_types.length ? "" : "This hotel has no rooms yet.");
  } catch (error) {
    showMessage(find("#room-message"), error.message, "error");
  } finally {
    setBusy(form, false);
  }
}

fillStay(form);
try {
  const { data: hotel } = await api(`/properties/${propertyId}`);
  showHotel(hotel);
  showReviews(hotel);
  showMessage(find("#message"), "");
  find("#hotel").hidden = false;
  if (location.hash === "#rooms") find("#rooms").scrollIntoView(); // after "Change search"
  await searchRooms(hotel);
} catch (error) {
  showMessage(find("#message"), error.message, "error");
}
