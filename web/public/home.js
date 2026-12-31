// Home page: the search box and the five best rated hotels
import { api } from "/api.js";
import { copyTemplate, money, showMessage, showPhoto, showScore } from "/show.js";
import { fillCities, fillStay } from "/stay-form.js";

const form = document.querySelector("#search-form");
const message = document.querySelector("#message");

function showHotel(hotel) {
  const card = copyTemplate("#hotel-card", {
    name: hotel.property_name,
    city: hotel.city,
    price: money(hotel.min_base_price),
  });
  card.href = `/properties/${hotel.property_id}`;
  showPhoto(card.querySelector("img"), hotel.property_id);
  showScore(card.querySelector(".score"), hotel);
  document.querySelector("#cards").append(card);
}

fillStay(form);
try {
  const { data: hotels } = await api("/properties?sort=rating_desc&limit=100");
  fillCities(form, hotels);
  hotels.slice(0, 5).forEach(showHotel);
  showMessage(message, hotels.length ? "" : "There are no hotels yet.");
} catch (error) {
  showMessage(message, error.message, "error");
}
