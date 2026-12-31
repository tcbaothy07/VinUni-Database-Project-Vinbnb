// Sends a form and shows its errors. Every <div class="field"> has a <p class="field-error">,
// and the form has one <p class="notice"> for all other messages.

// These two errors belong to one field, but the API sends no `details` with them
const FIELD_OF_CODE = { WRONG_LOGIN: "password", EMAIL_TAKEN: "email" };

function showFieldError(form, name, text) {
  const field = form.elements[name];
  const error = field.closest(".field").querySelector(".field-error");
  field.ariaInvalid = text ? "true" : null;
  error.textContent = text;
  error.hidden = !text;
}

function showNotice(form, kind, text) {
  const notice = form.querySelector(".notice");
  notice.dataset.kind = kind;
  notice.textContent = text;
  notice.hidden = !text;
}

function showError(form, error) {
  const fieldErrors = error.code === "VALIDATION_ERROR" ? error.details
    : FIELD_OF_CODE[error.code] ? [{ field: FIELD_OF_CODE[error.code], message: error.message }]
    : [];
  if (!fieldErrors.length) return showNotice(form, "error", error.message);
  showNotice(form, "info", "");
  for (const { field, message } of fieldErrors) showFieldError(form, field, message);
  form.querySelector("[aria-invalid='true']").focus();
}

// Empties a form in a dialog before it opens again, with its old errors
export function clearForm(form) {
  form.reset();
  for (const field of form.querySelectorAll("[aria-invalid]")) showFieldError(form, field.name, "");
  showNotice(form, "info", "");
}

// While a request runs, all buttons of the form are off, and the Escape key does not close its dialog
function setBusy(form, busy) {
  for (const button of form.querySelectorAll("button")) button.disabled = busy;
  const dialog = form.closest("dialog");
  if (dialog) dialog.closedBy = busy ? "none" : "closerequest";
}

// send(values) makes the request. `values` holds the fields by their names.
// It can return a text, which the form shows as a success message.
export function onSubmit(form, send) {
  form.addEventListener("submit", async (event) => {
    event.preventDefault(); // the script sends the data, not the browser
    const values = Object.fromEntries(new FormData(form));
    for (const name of Object.keys(values)) showFieldError(form, name, "");
    showNotice(form, "info", "Please wait...");
    setBusy(form, true);
    try {
      const text = await send(values);
      showNotice(form, "success", text ?? "");
    } catch (error) {
      showError(form, error);
    } finally {
      setBusy(form, false);
    }
  });
}
