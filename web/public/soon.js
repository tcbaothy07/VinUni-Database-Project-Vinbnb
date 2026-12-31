// Temporary, for the pages that only show their title: without a log-in, api() opens /login.
import { api } from "/api.js";

await api("/me");
