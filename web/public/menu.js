// The menu on every page. It uses fetch and not api(), because api() would send
// people who are not logged in to /login, also from the public pages.
const LINKS = {
  GUEST: [["My bookings", "/bookings"]],
  HOST: [["Hotels", "/manage"], ["Calendar", "/calendar"]],
  ADMIN: [["Dashboard", "/dashboard"], ["Hotels", "/manage"], ["Calendar", "/calendar"],
    ["Users", "/admin/users"], ["Audit log", "/admin/audit"]],
};

const menu = document.querySelector("#menu");

function addLink(text, address, className = "") {
  const link = document.createElement("a");
  link.textContent = text;
  link.href = address;
  link.className = className;
  // /manage/5 also belongs to "Hotels"
  if (location.pathname === address || location.pathname.startsWith(`${address}/`)) link.ariaCurrent = "page";
  menu.append(link);
}

function addLogOut() {
  const button = document.createElement("button");
  button.type = "button";
  button.textContent = "Log out";
  button.addEventListener("click", async () => {
    button.disabled = true;
    try {
      const response = await fetch("/api/auth/logout", { method: "POST" });
      if (!response.ok) throw new Error("Log-out failed");
      sessionStorage.removeItem("returnTo");
      location.href = "/";
    } catch {
      button.disabled = false;
      button.textContent = "Log out failed, try again";
    }
  });
  menu.append(button);
}

async function getUser() {
  try {
    const response = await fetch("/api/me");
    return response.ok ? (await response.json()).data : null;
  } catch {
    return null; // no connection
  }
}

const user = await getUser();
if (user) {
  for (const [text, address] of LINKS[user.role]) addLink(text, address);
  addLogOut();
} else {
  addLink("Register", "/register", "button");
  addLink("Log in", "/login", "button");
}
