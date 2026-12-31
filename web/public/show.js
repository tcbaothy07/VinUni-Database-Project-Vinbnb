// Small helpers that show data on a page. They only use textContent, so text from users is safe.

export const money = (value) => `${value.toLocaleString("vi-VN")} ₫`;

// count(1, "night") is "1 night", count(3, "night") is "3 nights"
export const count = (number, word) => `${number} ${word}${number === 1 ? "" : "s"}`;

// "2027-01-15" becomes "January 15, 2027"
export const dateText = (value) => new Date(`${value}T00:00:00Z`)
  .toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric", timeZone: "UTC" });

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
