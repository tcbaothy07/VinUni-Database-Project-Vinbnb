// FR1: accounts
const bcrypt = require("bcrypt");
const { Router } = require("express");
const { env } = require("../config/env");
const { call } = require("../db/mysql");
const { signIn, signOut, requireUser } = require("../middlewares/auth");
const { rateLimit, resetRateLimit } = require("../middlewares/rate-limit");
const { validate, Joi } = require("../middlewares/validate");
const { AppError } = require("../shared/app-error");

const router = Router();
const emailField = Joi.string().trim().lowercase().email().max(255).required();
const password = Joi.string().min(8)
  .custom((value, helpers) => (Buffer.byteLength(value) > 72 ? helpers.error("string.max", { limit: 72 }) : value))
  .required(); // bcrypt ignores everything after 72 bytes
const byAccount = (req) => String(req.body?.email || "").trim().toLowerCase().slice(0, 255);

// Compared when the e-mail is unknown, so both cases take the same time
const NO_USER_HASH = bcrypt.hashSync("no such user", 10);

router.post("/auth/register",
  rateLimit("register", 20, 900),
  validate({ body: { fullName: Joi.string().trim().min(2).max(150).required(), email: emailField, password } }),
  async (req, res) => {
    const { fullName, email, password: plain } = req.body;
    const { user_id: id } = await call("sp_register_user", [fullName, email, await bcrypt.hash(plain, 10)], ["user_id"]);
    const token = signIn(res, { id });
    res.status(201).json({ data: { user: { id, full_name: fullName, email, role: "GUEST" }, token } });
  });

router.post("/auth/login",
  rateLimit("login-ip", 100, 900),
  rateLimit("login-account", 10, 900, byAccount),
  validate({ body: { email: emailField, password: Joi.string().max(200).required() } }),
  async (req, res) => {
    const [user] = await call("sp_get_login_user", [req.body.email]);
    const ok = await bcrypt.compare(req.body.password, user?.password_hash || NO_USER_HASH);
    if (!user || !ok) throw new AppError(401, "WRONG_LOGIN", "The e-mail or password is wrong.");
    await resetRateLimit("login-account", req.body.email);
    const { password_hash: _hash, ...safe } = user;
    res.json({ data: { user: safe, token: signIn(res, user) } });
  });

router.post("/auth/logout", (_req, res) => {
  signOut(res);
  res.status(204).end();
});

router.get("/me", requireUser, async (req, res) => {
  const { phone } = await call("sp_get_user_phone", [req.user.id, req.user.id, env.phoneKey], ["phone"]);
  res.json({ data: { ...req.user, phone } });
});

router.put("/me/phone", requireUser,
  validate({ body: { phone: Joi.string().pattern(/^\+?\d{8,15}$/).allow(null).required() } }),
  async (req, res) => {
    await call("sp_set_user_phone", [req.user.id, req.body.phone, env.phoneKey]);
    res.status(204).end();
  });

module.exports = router;
