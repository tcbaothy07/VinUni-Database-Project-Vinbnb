// Sends a form and shows its errors. Every field has a <p class="field-error" id="NAME-error">,
// and the form has one <p class="notice"> for all other messages.

// These two errors belong to one field, but the API sends no `details` with them
const FIELD_OF_CODE = { WRONG_LOGIN: "password", EMAIL_TAKEN: "email" };

function showFieldError(form, name, text) {
  const field = form.elements[name];
  const error = form.querySelector(`#${name}-error`);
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

// send(values) makes the request. `values` holds the fields by their names.
export function onSubmit(form, send) {
  const button = form.querySelector("button");
  form.addEventListener("submit", async (event) => {
    event.preventDefault(); // the script sends the data, not the browser
    const values = Object.fromEntries(new FormData(form));
    for (const name of Object.keys(values)) showFieldError(form, name, "");
    showNotice(form, "info", "Please wait...");
    button.disabled = true;
    try {
      await send(values);
      showNotice(form, "info", "");
    } catch (error) {
      showError(form, error);
    } finally {
      button.disabled = false;
    }
  });
}
