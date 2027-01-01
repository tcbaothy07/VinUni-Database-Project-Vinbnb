// Edit page of one hotel: its details, amenities, room types, rooms and bookings
import { api } from "/api.js";
import { clearForm, onSubmit } from "/form.js";
import { copyTemplate, count, money, showMessage, showPages, showStatus, stayDates } from "/show.js";

const find = (selector) => document.querySelector(selector);
const address = `/host/properties/${location.pathname.split("/")[2]}`; // /manage/2
const hotelForm = find("#hotel-form");
const typeForm = find("#type-form");
const roomForm = find("#room-form");
const deleteForm = find("#delete-form");

let hotel; // with its room types, rooms and amenities
let bookingCount;
let openType; // the room type in the dialog, or null for a new one
let openRoom; // the room in the dialog, or null for a new one
let sendDelete; // what happens after a yes in the delete dialog

async function readHotel() {
  const { data } = await api(address);
  hotel = data;
}

// ---- Details -----------------------------------------------------------------

function showDetails() {
  find("#title").textContent = `Edit ${hotel.property_name}`;
  document.title = `Edit ${hotel.property_name} | Vinbnb`;
  const { name, city, address: street, status, description } = hotelForm.elements;
  name.value = hotel.property_name;
  city.value = hotel.city;
  street.value = hotel.address;
  status.value = hotel.status;
  description.value = hotel.description ?? "";
}

// An empty description goes to the API as "". The database would ignore null and keep the old text.
onSubmit(hotelForm, async (values) => {
  await api(address, { method: "PATCH", body: values });
  await readHotel();
  showDetails();
  return `${hotel.property_name} was saved.`;
});

find("#delete-hotel").addEventListener("click", () => {
  const text = bookingCount
    ? `This hotel has ${count(bookingCount, "booking")}, so it is not deleted. It becomes inactive, and guests cannot find it any more.`
    : "Its room types and rooms are deleted too. A hotel with bookings is not deleted but becomes inactive.";
  askDelete(`Delete ${hotel.property_name}?`, text, "Delete hotel", deleteHotel);
});

// The API gives the same answer for "deleted" and "inactive", so we read the hotel again
async function deleteHotel() {
  await api(address, { method: "DELETE" });
  try {
    await readHotel();
    showDetails();
    showMessage(hotelForm.querySelector(".notice"), `${hotel.property_name} has bookings, so it is inactive now.`, "success");
  } catch (error) {
    if (error.code !== "PROPERTY_NOT_FOUND") throw error;
    find("#hotel").hidden = true;
    find("#title").textContent = "Hotel deleted";
    document.title = "Hotel deleted | Vinbnb";
    showMessage(find("#message"), `${hotel.property_name} was deleted.`, "success");
  }
}

// ---- Amenities ---------------------------------------------------------------

function showAmenity(amenity) {
  const row = copyTemplate("#amenity-row", { name: amenity.name });
  const box = row.querySelector("input");
  box.checked = hotel.amenities.some((own) => own.id === amenity.id);
  box.addEventListener("change", () => saveAmenity(amenity, box));
  find("#amenities").append(row);
}

async function saveAmenity(amenity, box) {
  const message = find("#amenity-message");
  box.disabled = true;
  try {
    await api(`${address}/amenities/${amenity.id}`, { method: box.checked ? "PUT" : "DELETE" });
    showMessage(message, `${amenity.name} was ${box.checked ? "added" : "removed"}.`, "success");
  } catch (error) {
    box.checked = !box.checked; // the tick goes back
    showMessage(message, error.message, "error");
  }
  box.disabled = false;
  if (document.activeElement === document.body) box.focus(); // a disabled box loses the keyboard focus
}

// ---- Room types and rooms ----------------------------------------------------

function showType(type) {
  const row = copyTemplate("#type-row", {
    name: type.name,
    description: type.description,
    capacity: type.capacity,
    price: money(type.base_price),
    rooms: hotel.rooms.filter((room) => room.room_type_id === type.id).length,
  });
  const [edit, remove] = row.querySelectorAll("button");
  edit.ariaLabel = `Edit ${type.name}`;
  remove.ariaLabel = `Delete ${type.name}`;
  edit.addEventListener("click", () => openTypeDialog(type));
  remove.addEventListener("click", () => {
    askDelete(`Delete ${type.name}?`, "Only a room type without rooms and bookings can be deleted.", "Delete room type",
      () => change(`/host/room-types/${type.id}`, { method: "DELETE" }, "#type-message", `${type.name} was deleted.`));
  });
  find("#types").append(row);
}

function showRoom(room) {
  const row = copyTemplate("#room-row", {
    number: room.room_number,
    type: hotel.room_types.find((type) => type.id === room.room_type_id).name,
  });
  const [edit, remove] = row.querySelectorAll("button");
  edit.ariaLabel = `Change number of room ${room.room_number}`;
  remove.ariaLabel = `Delete room ${room.room_number}`;
  edit.addEventListener("click", () => openRoomDialog(room));
  remove.addEventListener("click", () => {
    askDelete(`Delete room ${room.room_number}?`, "Only a room that was never booked can be deleted.", "Delete room",
      () => change(`/host/rooms/${room.id}`, { method: "DELETE" }, "#room-message", `Room ${room.room_number} was deleted.`));
  });
  find("#rooms").append(row);
}

function showRooms() {
  const { room_types: types, rooms } = hotel;
  find("#types").replaceChildren();
  find("#rooms").replaceChildren();
  types.forEach(showType);
  rooms.forEach(showRoom);
  find("#type-table").hidden = !types.length;
  find("#no-types").hidden = types.length > 0;
  find("#room-table").hidden = !rooms.length;
  find("#no-rooms").hidden = rooms.length > 0;
  find("#no-rooms").textContent = types.length ? "No rooms yet." : "Add a room type first, and then its rooms.";
  find("#add-room").disabled = !types.length;
  roomForm.elements.roomTypeId.replaceChildren(...types.map((type) => new Option(type.name, type.id)));
}

// Adds, changes or deletes a room type or a room. Then it reads the hotel again and shows only
// the tables, so text in the form above that is not saved yet stays there.
async function change(path, request, messageId, successText) {
  await api(path, request);
  for (const dialog of document.querySelectorAll("dialog")) dialog.close();
  for (const id of ["#type-message", "#room-message"]) showMessage(find(id), "");
  try {
    await readHotel();
    showRooms();
    showMessage(find(messageId), successText, "success");
  } catch (error) {
    showMessage(find(messageId), error.message, "error");
  }
}

// The API only says "This value already exists"
function explainDuplicate(error, text) {
  if (error.code === "DUPLICATE") error.message = text;
  throw error; // form.js shows it in the dialog
}

function openTypeDialog(type) {
  openType = type;
  clearForm(typeForm);
  find("#type-title").textContent = type ? `Edit ${type.name}` : "Add room type";
  find("#type-save").textContent = type ? "Save changes" : "Add room type";
  if (type) {
    const { name, capacity, basePrice, description } = typeForm.elements;
    name.value = type.name;
    capacity.value = type.capacity;
    basePrice.value = type.base_price;
    description.value = type.description ?? "";
  }
  find("#type-dialog").showModal();
}

onSubmit(typeForm, async (values) => {
  const path = openType ? `/host/room-types/${openType.id}` : `${address}/room-types`;
  await change(path, { method: openType ? "PATCH" : "POST", body: values }, "#type-message",
    `${values.name} was ${openType ? "saved" : "added"}.`)
    .catch((error) => explainDuplicate(error, "This hotel already has a room type with this name."));
});

// The API can change the number of a room, but not its type
function openRoomDialog(room) {
  openRoom = room;
  clearForm(roomForm);
  find("#room-title").textContent = room ? `Change number of room ${room.room_number}` : "Add room";
  find("#room-save").textContent = room ? "Change number" : "Add room";
  const { roomTypeId, roomNumber } = roomForm.elements;
  roomTypeId.disabled = Boolean(room); // a disabled field is not sent
  roomTypeId.closest(".field").hidden = Boolean(room);
  if (room) roomNumber.value = room.room_number;
  find("#room-dialog").showModal();
}

onSubmit(roomForm, async (values) => {
  const path = openRoom ? `/host/rooms/${openRoom.id}` : `${address}/rooms`;
  await change(path, { method: openRoom ? "PATCH" : "POST", body: values }, "#room-message",
    openRoom ? `Room ${openRoom.room_number} is now room ${values.roomNumber}.` : `Room ${values.roomNumber} was added.`)
    .catch((error) => explainDuplicate(error, "This hotel already has a room with this number."));
});

// ---- Delete dialog -----------------------------------------------------------

function askDelete(title, text, button, send) {
  sendDelete = send;
  clearForm(deleteForm);
  find("#delete-title").textContent = title;
  find("#delete-text").textContent = text;
  find("#delete-button").textContent = button;
  find("#delete-dialog").showModal();
}

// If the API refuses, the dialog stays open and shows why
onSubmit(deleteForm, async () => {
  await sendDelete();
  find("#delete-dialog").close();
});

// ---- Bookings ----------------------------------------------------------------

function showBooking(booking) {
  const row = copyTemplate("#booking-row", {
    guest: booking.guest_name,
    code: booking.booking_code,
    type: booking.room_type_name,
    room: `Room ${booking.room_numbers}`,
    dates: stayDates(booking),
    guests: booking.guest_count,
    total: money(booking.total_amount),
  });
  showStatus(row.querySelector(".status"), booking.booking_status);
  find("#bookings").append(row);
}

async function readBookings(page) {
  const { data: bookings, meta } = await api(`${address}/bookings?page=${page}&limit=10`);
  bookingCount = meta.total;
  find("#bookings").replaceChildren();
  bookings.forEach(showBooking);
  find("#booking-table").hidden = !bookings.length;
  find("#no-bookings").hidden = bookings.length > 0;
  showPages(find("#pages"), meta, openBookings);
}

async function openBookings(page) {
  try {
    await readBookings(page);
    showMessage(find("#booking-message"), "");
  } catch (error) {
    showMessage(find("#booking-message"), error.message, "error");
  }
}

// ---- Start -------------------------------------------------------------------

find("#add-type").addEventListener("click", () => openTypeDialog(null));
find("#add-room").addEventListener("click", () => openRoomDialog(null));
for (const button of document.querySelectorAll("dialog .close")) {
  button.addEventListener("click", () => button.closest("dialog").close());
}

try {
  await readHotel();
  const { data: amenities } = await api("/amenities");
  await readBookings(1);
  showDetails();
  amenities.forEach(showAmenity);
  showRooms();
  showMessage(find("#message"), "");
  find("#hotel").hidden = false;
} catch (error) {
  // VALIDATION_ERROR: the address has no number, like /manage/abc
  const isMissing = ["VALIDATION_ERROR", "PROPERTY_NOT_FOUND"].includes(error.code);
  showMessage(find("#message"), isMissing ? "This hotel does not exist." : error.message, "error");
}
