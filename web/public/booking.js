// Booking page: shows one booking, counts down the 15 minutes, pays and cancels
import { api, TEXTS } from "/api.js";
import { count, dateText, longDate, money, showMessage, showPhoto, showStatus } from "/show.js";
import { addDays, today } from "/stay-form.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const dialog = find("#cancel-dialog");
const address = `/bookings/${location.pathname.split("/")[2]}`; // the page and the API use the same address

const TITLES = {
  PENDING_PAYMENT: "Complete your booking",
  CONFIRMED: "Your booking is confirmed",
  COMPLETED: "Your past stay",
  CANCELLED: "Your booking is cancelled",
  EXPIRED: "Your booking has expired",
};

let booking;
let timer; // the countdown, and after it the repeated reading

// hold_expires_at is Vietnam time without a zone
const secondsLeft = () => Math.ceil((new Date(`${booking.hold_expires_at.replace(" ", "T")}+07:00`) - Date.now()) / 1000);

// confirmed_at is the moment of the payment. It stays there after a cancellation.
function paymentText() {
  const { booking_status: status, confirmed_at: paid, total_amount: total } = booking;
  if (status === "PENDING_PAYMENT") return "";
  if (status === "EXPIRED") return TEXTS.HOLD_EXPIRED;
  if (status === "CANCELLED") return paid ? `${money(total)} was paid back to you.` : "You did not pay for this booking.";
  const tooLate = status === "CONFIRMED" && booking.check_in <= today;
  return `You paid ${money(total)}.${tooLate ? ` ${TEXTS.CANCELLATION_DEADLINE_PASSED}` : ""}`;
}

function showBooking(newBooking) {
  booking = newBooking;
  const status = booking.booking_status;
  const isPending = status === "PENDING_PAYMENT";
  const isBeforeStay = booking.check_in > today;
  // A paid booking cannot be cancelled from the check-in day. One that waits for payment always can.
  const canCancel = isPending || (status === "CONFIRMED" && isBeforeStay);

  find("#title").textContent = TITLES[status];
  document.title = `${TITLES[status]} | Vinbnb`;
  showPhoto(find("#photo"), booking.property_id);
  find("#hotel").textContent = booking.property_name;
  find("#room").textContent = `${booking.room_type_name}, room ${booking.room_numbers}`;
  find("#city").textContent = booking.city;
  find("#check-in").textContent = longDate(booking.check_in);
  find("#check-out").textContent = longDate(booking.check_out);
  find("#stay").textContent = `${count(booking.night_count, "night")}, ${count(booking.guest_count, "guest")}`;
  find("#price").textContent = money(booking.total_amount);
  find("#total").textContent = money(booking.total_amount);
  find("#code").textContent = `Booking code ${booking.booking_code}`;

  showStatus(find("#status"), status);
  showMessage(find("#side-text"), paymentText());
  find("#side").classList.toggle("pay", isPending); // the amber box
  find("#pay").textContent = `Pay ${money(booking.total_amount)}`;
  find("#last-free-day").textContent = dateText(addDays(booking.check_in, -1));
  for (const id of ["#hold", "#pay", "#no-money"]) find(id).hidden = !isPending;
  find("#cancel").hidden = !canCancel;
  find("#free-until").hidden = !canCancel || !isBeforeStay;
  find("#cancel-text").textContent = `${booking.confirmed_at ? "You get the full amount back."
    : "You have not paid yet."} Other guests can book the room again.`;

  // "Book again" opens the hotel with the same dates, if they are not in the past
  const stay = new URLSearchParams({ checkIn: booking.check_in, checkOut: booking.check_out, guests: booking.guest_count });
  find("#again").href = `/properties/${booking.property_id}${booking.check_in >= today ? `?${stay}` : ""}`;
  find("#again").hidden = status !== "EXPIRED";

  clearInterval(timer);
  if (isPending) {
    timer = setInterval(countDown, 1000);
    countDown();
  }
}

function countDown() {
  const seconds = secondsLeft();
  if (seconds > 0) {
    find("#countdown").textContent = `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`;
    return;
  }
  // MySQL looks for old bookings once a minute, so we read the booking again until it changes
  clearInterval(timer);
  timer = setInterval(readAgain, 10_000);
  find("#hold").hidden = true;
  find("#pay").disabled = true;
  showMessage(find("#side-text"), TEXTS.HOLD_EXPIRED);
}

async function readAgain() {
  try {
    const { data } = await api(address);
    if (data.booking_status !== "PENDING_PAYMENT") showBooking(data);
  } catch {
    // no connection: the next try comes in 10 seconds
  }
}

function setBusy(busy) {
  find("#cancel").disabled = busy;
  find("#pay").disabled = busy || (booking.booking_status === "PENDING_PAYMENT" && secondsLeft() <= 0);
}

// Pays or cancels. The API answers with the changed booking.
async function send(path, body, successText) {
  setBusy(true);
  showMessage(message, "Please wait...");
  try {
    const { data } = await api(address + path, { method: "POST", body });
    showBooking(data);
    showMessage(message, successText, "success");
  } catch (error) {
    showMessage(message, error.message, "error");
    await readAgain(); // maybe the booking was changed in another window
  }
  setBusy(false);
}

find("#pay").addEventListener("click", () => {
  send("/payments", { amount: booking.total_amount }, "We received your payment.");
});
find("#cancel").addEventListener("click", () => {
  dialog.returnValue = ""; // the Escape key keeps the booking
  dialog.showModal();
});
dialog.addEventListener("close", () => {
  if (dialog.returnValue === "cancel") send("/cancel", {}, "Your booking is cancelled.");
});

try {
  const { data } = await api(address);
  showBooking(data);
  showMessage(message, "");
  find("#booking").hidden = false;
} catch (error) {
  // VALIDATION_ERROR: the address has no number, like /bookings/abc
  showMessage(message, error.code === "VALIDATION_ERROR" ? "Booking does not exist." : error.message, "error");
}
