// Used by every page: calls the API, and opens the right page after log-in.

// Our own texts for some error codes. For all others we show the message of the API.
export const TEXTS = {
  ROOM_UNAVAILABLE: "This room has just been taken for these dates. Please try other dates.",
  HOLD_EXPIRED: "Your 15 minutes are over. Please book again.",
  CAPACITY_EXCEEDED: "This room type is too small for your group.",
  CANCELLATION_DEADLINE_PASSED: "A paid booking cannot be cancelled from the check-in day.",
  REVIEW_NOT_ELIGIBLE: "You can write a review after your stay.",
  ROOM_IN_USE: "It still has rooms or bookings, so it cannot be deleted.",
  ROOM_TYPE_IN_USE: "It still has rooms or bookings, so it cannot be deleted.",
  RATE_LIMITED: "Too many tries. Please wait a few minutes.",
  FORBIDDEN: "You have no access to this page", // the wrong role
  UNAUTHORIZED: "You have no access to this page", // the hotel of another host
};

export async function api(path, { method = "GET", body, headers } = {}) {
  let response;
  try {
    response = await fetch(`/api${path}`, {
      method,
      headers: { ...(body && { "Content-Type": "application/json" }), ...headers },
      body: body && JSON.stringify(body),
    });
  } catch {
    throw new Error("No connection to the server. Please try again.");
  }
  // 401 = not logged in. On /login itself it means a wrong password, so we stay there.
  if (response.status === 401 && location.pathname !== "/login") {
    sessionStorage.setItem("returnTo", location.pathname + location.search);
    location.href = "/login";
  }
  if (response.status === 204) return null;
  const result = await response.json();
  if (!response.ok) {
    const { code, message, details } = result.error;
    throw Object.assign(new Error(TEXTS[code] || message), { code, details });
  }
  return result; // { data, meta }
}

const START_PAGE = { GUEST: "/", HOST: "/manage", ADMIN: "/dashboard" };

// Back to the page that asked for the log-in, or to the start page of the role.
// The promise never ends, so the button of the form stays off until the next page opens.
export function goAfterLogin(user) {
  const returnTo = sessionStorage.getItem("returnTo");
  sessionStorage.removeItem("returnTo");
  // The back button can show this page again with its button still off. A reload switches it on.
  addEventListener("pageshow", (event) => { if (event.persisted) location.reload(); });
  location.href = returnTo || START_PAGE[user.role];
  return new Promise(() => {});
}
