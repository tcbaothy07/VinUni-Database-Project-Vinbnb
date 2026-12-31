// Users: the list of accounts with filters and pages. An admin changes a role, blocks and unblocks.
import { api } from "/api.js";
import { clearForm, onSubmit } from "/form.js";
import { copyTemplate, ROLE_WORDS, shortDate, showMessage, showPages, showStatus } from "/show.js";

const find = (selector) => document.querySelector(selector);
const message = find("#message");
const filters = find("#filters");
const roleForm = find("#role-form");
const statusForm = find("#status-form");

let me; // the admin who is logged in
let opened; // the user in the dialog
let page = 1;
let lastRequest = 0;
let timer; // waits until you stop typing

function showUser(user) {
  const row = copyTemplate("#row", {
    name: user.full_name,
    email: user.email,
    role: ROLE_WORDS[user.role],
    since: shortDate(user.created_at.slice(0, 10)),
  });
  showStatus(row.querySelector(".status"), user.status);

  const [changeRole, changeStatus] = row.querySelectorAll("button");
  const isMe = user.id === me.id;
  const isBlocked = user.status === "BLOCKED";
  // No buttons for your own account, and none for a deleted one: "Unblock" would bring it back
  changeRole.hidden = changeStatus.hidden = isMe || user.status === "DELETED";
  row.querySelector(".actions .muted").hidden = !isMe;
  changeStatus.textContent = isBlocked ? "Unblock" : "Block";
  changeStatus.classList.add(isBlocked ? "secondary" : "danger");
  changeRole.ariaLabel = `Change role of ${user.full_name}`;
  changeStatus.ariaLabel = `${changeStatus.textContent} ${user.full_name}`;
  changeRole.addEventListener("click", () => openRole(user));
  changeStatus.addEventListener("click", () => openStatus(user));
  find("#rows").append(row);
}

// Reads one page of the list. successText is the message after a change.
async function load(number, successText = "") {
  clearTimeout(timer);
  const request = ++lastRequest;
  const values = new URLSearchParams({ page: number, limit: 10 });
  for (const [name, value] of new FormData(filters)) if (value) values.set(name, value); // no empty fields
  try {
    const { data: users, meta } = await api(`/admin/users?${values}`);
    if (request !== lastRequest) return; // an old answer that comes too late
    if (!users.length && number > 1) return await load(1, successText); // the last user of this page is gone
    page = number;
    find("#rows").replaceChildren();
    users.forEach(showUser);
    find("#table").hidden = !users.length;
    find("#empty").hidden = users.length > 0;
    showPages(find("#pages"), meta, load);
    showMessage(message, successText, "success");
    find("#users").hidden = false;
  } catch (error) {
    if (request === lastRequest) showMessage(message, error.message, "error");
  }
}

filters.addEventListener("submit", (event) => event.preventDefault()); // the Enter key
filters.addEventListener("input", () => {
  clearTimeout(timer);
  timer = setTimeout(() => load(1), 300);
});

// ---- Role --------------------------------------------------------------------

function openRole(user) {
  opened = user;
  clearForm(roleForm);
  find("#role-title").textContent = `Change role of ${user.full_name}?`;
  find("#role-text").textContent = `The role is ${ROLE_WORDS[user.role]} now. A new role works at once.`;
  const others = Object.keys(ROLE_WORDS).filter((role) => role !== user.role);
  roleForm.elements.role.replaceChildren(...others.map((role) => new Option(ROLE_WORDS[role], role)));
  find("#role-dialog").showModal();
}

// If the API refuses, the dialog stays open and shows why
onSubmit(roleForm, async ({ role }) => {
  await api(`/admin/users/${opened.id}`, { method: "PATCH", body: { role } });
  find("#role-dialog").close();
  await load(page, `The role of ${opened.full_name} is ${ROLE_WORDS[role]} now.`);
});

// ---- Block and unblock ---------------------------------------------------------

function openStatus(user) {
  opened = user;
  const isBlocked = user.status === "BLOCKED";
  const button = find("#status-button");
  clearForm(statusForm);
  find("#status-title").textContent = `${isBlocked ? "Unblock" : "Block"} ${user.full_name}?`;
  find("#status-text").textContent = isBlocked
    ? "This person can log in again."
    : "This person cannot use the account any more, also when they are logged in now. Their bookings stay.";
  button.textContent = isBlocked ? "Unblock" : "Block";
  button.classList.toggle("danger", !isBlocked);
  find("#status-dialog").showModal();
}

onSubmit(statusForm, async () => {
  const status = opened.status === "BLOCKED" ? "ACTIVE" : "BLOCKED";
  await api(`/admin/users/${opened.id}`, { method: "PATCH", body: { status } });
  find("#status-dialog").close();
  await load(page, `${opened.full_name} was ${status === "BLOCKED" ? "blocked" : "unblocked"}.`);
});

// ---- Start -------------------------------------------------------------------

for (const button of document.querySelectorAll("dialog .close")) {
  button.addEventListener("click", () => button.closest("dialog").close());
}

try {
  ({ data: me } = await api("/me"));
  await load(1);
} catch (error) {
  showMessage(message, error.message, "error");
}
