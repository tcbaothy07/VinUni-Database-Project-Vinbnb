// Small helpers that show data on a page. They only use textContent, so text from users is safe.

export const money = (value) => `${value.toLocaleString("vi-VN")} ₫`;

// count(1, "night") is "1 night", count(3, "night") is "3 nights"
export const count = (number, word) => `${number} ${word}${number === 1 ? "" : "s"}`;

// "2027-01-15" becomes "January 15, 2027", "Friday, January 15, 2027" or "Jan 15, 2027"
const formatDate = (value, options) => new Date(`${value}T00:00:00Z`)
  .toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric", timeZone: "UTC", ...options });
export const dateText = (value) => formatDate(value);
export const longDate = (value) => formatDate(value, { weekday: "long" });
export const shortDate = (value) => formatDate(value, { month: "short" });
// "2027-01-15 09:30:00" becomes "Jan 15, 2027, 09:30:00". The API already sends Vietnam time.
export const dateTime = (value) => `${shortDate(value.slice(0, 10))}, ${value.slice(11, 19)}`;

// "Jan 15 to Jan 18, 2027". The first year is only there when the stay goes over New Year.
export function stayDates({ check_in: checkIn, check_out: checkOut }) {
  const sameYear = checkIn.slice(0, 4) === checkOut.slice(0, 4);
  const start = sameYear ? shortDate(checkIn).split(",")[0] : shortDate(checkIn);
  return `${start} to ${shortDate(checkOut)}`;
}

// A message for loading, an empty list or an error. Without a text it disappears.
export function showMessage(element, text, kind = "info") {
  element.dataset.kind = kind;
  element.textContent = text;
  element.hidden = !text;
}

// Copies the first element of a <template>. texts = { name: "..." } goes into data-text="name".
export function copyTemplate(id, texts) {
  const copy = document.querySelector(id).content.firstElementChild.cloneNode(true);
  for (const [name, text] of Object.entries(texts)) {
    copy.querySelector(`[data-text="${name}"]`).textContent = text;
  }
  return copy;
}

// The hotel photos have the numbers 1, 2 and 3. If a photo does not exist, we show a neutral picture.
export function showPhoto(image, propertyId, number = 1) {
  image.addEventListener("error", () => { image.src = "/photos/none.svg"; }, { once: true });
  image.src = `/photos/${propertyId}-${number}.jpg`;
}

export const STATUS_WORDS = {
  PENDING_PAYMENT: "Waiting for payment", CONFIRMED: "Confirmed", COMPLETED: "Completed",
  CANCELLED: "Cancelled", EXPIRED: "Expired", ACTIVE: "Active", INACTIVE: "Inactive",
  BLOCKED: "Blocked", DELETED: "Deleted",
  PENDING: "Waiting for payment", SUCCEEDED: "Paid", REFUNDED: "Paid back", FAILED: "Failed", // of a payment
};
export const ROLE_WORDS = { GUEST: "Guest", HOST: "Host", ADMIN: "Admin" };

// Fills <span class="status"> of a booking, a hotel or an account. The stylesheet gives the dot its colour.
export function showStatus(element, status) {
  element.dataset.status = status;
  element.textContent = STATUS_WORDS[status];
}

// Fills <fieldset class="pages">. meta comes from the API, open(number) reads another page.
// With only one page there is nothing to open, so the buttons disappear.
export function showPages(element, meta, open) {
  const [previous, next] = element.querySelectorAll("button");
  const go = async (number) => {
    element.disabled = true; // a fieldset switches off all of its buttons
    await open(number);
    element.disabled = false;
  };
  element.querySelector("span").textContent = `Page ${meta.page} of ${meta.pages}`;
  previous.disabled = meta.page <= 1;
  next.disabled = meta.page >= meta.pages;
  previous.onclick = () => go(meta.page - 1);
  next.onclick = () => go(meta.page + 1);
  element.hidden = meta.pages <= 1;
}

// Fills <div class="score"> of a hotel: the number, a word and the number of reviews
export function showScore(element, hotel) {
  element.hidden = false;
  if (!hotel.review_count) {
    element.className = "muted small";
    element.textContent = "No reviews yet";
    return;
  }
  const score = Number(hotel.avg_rating.toFixed(1));
  const word = score >= 4.5 ? "Excellent" : score >= 4 ? "Very good" : score >= 3.5 ? "Good" : "Fair";
  element.querySelector("b").textContent = score.toFixed(1);
  element.querySelector("strong").textContent = word;
  element.querySelector(".muted").textContent = count(hotel.review_count, "review");
}
