// The search form (city, dates, guests) of the home, result and hotel page.
// The form uses method="get": the browser writes the fields into the address of the page.

export const today = new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Ho_Chi_Minh" }).format(new Date());

export function addDays(date, days) {
  const result = new Date(`${date}T00:00:00Z`);
  result.setUTCDate(result.getUTCDate() + days);
  return result.toISOString().slice(0, 10);
}

// Takes the values from the address. Without them: 2 nights in two weeks, for 2 guests.
export function fillStay(form) {
  const { checkIn, checkOut, guests } = form.elements;
  for (const [name, value] of new URLSearchParams(location.search)) {
    const field = form.elements.namedItem(name);
    if (field) field.value = value;
  }
  checkIn.value ||= addDays(today, 14);
  checkOut.value ||= addDays(checkIn.value, 2);
  guests.value ||= 2;

  checkIn.min = today;
  checkOut.min = addDays(checkIn.value, 1);
  checkIn.addEventListener("change", () => {
    if (!checkIn.value) return;
    checkOut.min = addDays(checkIn.value, 1);
    if (checkOut.value < checkOut.min) checkOut.value = checkOut.min;
  });
  // The back button can show the old page with changed fields. A reload takes the address again.
  addEventListener("pageshow", (event) => { if (event.persisted) location.reload(); });
}

// Every city once, in alphabetical order. The city from the address is selected.
export function fillCities(form, hotels) {
  const selected = new URLSearchParams(location.search).get("city");
  const cities = [...new Set(hotels.map((hotel) => hotel.city))].sort();
  for (const city of cities) form.elements.city.add(new Option(city, city, false, city === selected));
}

// An old or changed address can hold a wrong value, like a date in the past
export function checkStay(form) {
  const wrong = [...form.elements].filter((field) => !field.validity.valid);
  for (const field of wrong) field.ariaInvalid = "true";
  const names = wrong.map((field) => field.labels[0].textContent).join(", ");
  if (names) throw new Error(`Please correct and search again: ${names}`);
}

export function countNights(form) {
  const { checkIn, checkOut } = form.elements;
  return (Date.parse(checkOut.value) - Date.parse(checkIn.value)) / (24 * 60 * 60 * 1000);
}

// The buttons are off while a request runs
export function setBusy(form, busy) {
  for (const field of form.elements) if (field.type === "submit") field.disabled = busy;
}
