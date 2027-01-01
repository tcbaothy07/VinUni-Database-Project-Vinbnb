import { api, goAfterLogin } from "/api.js";
import { onSubmit } from "/form.js";

// The API logs the new user in at once
onSubmit(document.querySelector("#register-form"), async (values) => {
  const { data } = await api("/auth/register", { method: "POST", body: values });
  await goAfterLogin(data.user);
});
