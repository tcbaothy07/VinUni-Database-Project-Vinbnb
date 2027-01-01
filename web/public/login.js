import { api, goAfterLogin } from "/api.js";
import { onSubmit } from "/form.js";

onSubmit(document.querySelector("#login-form"), async (values) => {
  const { data } = await api("/auth/login", { method: "POST", body: values });
  await goAfterLogin(data.user);
});
