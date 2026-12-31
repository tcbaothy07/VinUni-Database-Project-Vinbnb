// Used by every page: calls the API, and opens the right page after log-in.

// Our own texts for some error codes. For all others we show the message of the API.
const TEXTS = {
  RATE_LIMITED: "Too many tries. Please wait a few minutes.",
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

// Back to the page that asked for the log-in, or to the start page of the role
export function goAfterLogin(user) {
  const returnTo = sessionStorage.getItem("returnTo");
  sessionStorage.removeItem("returnTo");
  location.href = returnTo || START_PAGE[user.role];
}
