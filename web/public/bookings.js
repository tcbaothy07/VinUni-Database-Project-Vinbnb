// My bookings: reads the list once and shows it in three tabs. A past stay can get a review.
import { api } from "/api.js";
import { onSubmit } from "/form.js";
import { copyTemplate, money, shortDate, showMessage, showPhoto, showStatus } from "/show.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const dialog = find("#review-dialog");
const reviewForm = find("#review-form");
const tabs = document.querySelectorAll(".tabs button");

// The id of each tab, the bookings that belong to it, and the text for an empty list
const TABS = {
  upcoming: { statuses: ["PENDING_PAYMENT", "CONFIRMED"], empty: "You have no upcoming bookings." },
  past: { statuses: ["COMPLETED"], empty: "You have no past stays." },
  cancelled: { statuses: ["CANCELLED", "EXPIRED"], empty: "You have no cancelled bookings." },
};

let bookings = [];
let reviewed; // the booking in the review dialog

// "Jan 15 to Jan 18, 2027". The first year is only there when the stay goes over New Year.
function stayDates({ check_in: checkIn, check_out: checkOut }) {
  const sameYear = checkIn.slice(0, 4) === checkOut.slice(0, 4);
  const start = sameYear ? shortDate(checkIn).split(",")[0] : shortDate(checkIn);
  return `${start} to ${shortDate(checkOut)}`;
}

function showTrip(booking) {
  const isPending = booking.booking_status === "PENDING_PAYMENT";
  const trip = copyTemplate("#trip", {
    hotel: booking.property_name,
    room: `${booking.room_type_name}, ${booking.city}`,
    dates: stayDates(booking),
    rating: booking.review_rating ? `You gave ${booking.review_rating} out of 5` : "",
    price: money(booking.total_amount),
    link: isPending ? "Pay now" : "See booking",
  });
  showPhoto(trip.querySelector("img"), booking.property_id);
  showStatus(trip.querySelector(".status"), booking.booking_status);
  const link = trip.querySelector("a");
  link.href = `/bookings/${booking.booking_id}`;
  link.classList.toggle("secondary", !isPending);
  const button = trip.querySelector("button");
  button.hidden = booking.booking_status !== "COMPLETED" || Boolean(booking.review_rating);
  button.addEventListener("click", () => openReview(booking));
  find("#trips").append(trip);
}

function showTab(name) {
  for (const tab of tabs) tab.ariaSelected = String(tab.id === name);
  find("#trips").setAttribute("aria-labelledby", name);
  find("#trips").replaceChildren();
  showMessage(message, "");
  const { statuses, empty } = TABS[name];
  const rows = bookings.filter((booking) => statuses.includes(booking.booking_status));
  rows.forEach(showTrip);
  if (!rows.length) find("#trips").append(copyTemplate("#empty", { text: empty }));
}

function openReview(booking) {
  reviewed = booking;
  reviewForm.reset();
  showMessage(reviewForm.querySelector(".notice"), "");
  find("#review-stay").textContent = `${booking.property_name}, ${stayDates(booking)}`;
  dialog.showModal();
}

onSubmit(reviewForm, async (values) => {
  try {
    await api(`/bookings/${reviewed.booking_id}/review`, { method: "POST", body: values });
  } catch (error) {
    if (error.code === "DUPLICATE") error.message = "You have already reviewed this stay.";
    throw error; // form.js shows it in the dialog
  }
  reviewed.review_rating = values.rating;
  dialog.close();
  showTab("past");
  showMessage(message, "Your review is sent. Thank you.", "success");
});
find("#review-close").addEventListener("click", () => dialog.close());

// The back button can show the old list, for example before a payment. A reload reads it again.
addEventListener("pageshow", (event) => { if (event.persisted) location.reload(); });

try {
  const { data } = await api("/bookings?limit=100");
  bookings = data;
  for (const tab of tabs) tab.addEventListener("click", () => showTab(tab.id));
  showTab("upcoming");
} catch (error) {
  showMessage(message, error.message, "error");
}
