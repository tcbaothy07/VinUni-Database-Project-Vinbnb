const jwt = require("jsonwebtoken");
const { env } = require("../config/env");
const { query } = require("../db/mysql");
const { AppError } = require("../shared/app-error");

const COOKIE = "vinbnb_token";
const cookieOptions = { httpOnly: true, sameSite: "strict", secure: env.cookieSecure, path: "/" };

function signIn(res, user) {
  const token = jwt.sign({}, env.jwtSecret, {
    subject: String(user.id), algorithm: "HS256", expiresIn: `${env.jwtHours}h`,
  });
  // The browser uses the cookie, which scripts cannot read. Tests and tools use the token.
  res.cookie(COOKIE, token, { ...cookieOptions, maxAge: env.jwtHours * 3_600_000 });
  return token;
}

const signOut = (res) => res.clearCookie(COOKIE, cookieOptions);

// Checks the token, then reads the user again, so a blocked account or a
// changed role takes effect at once.
async function requireUser(req, _res, next) {
  const bearer = /^Bearer (.+)$/i.exec(req.get("Authorization") || "");
  const token = bearer ? bearer[1] : req.cookies?.[COOKIE];
  let id;
  try {
    id = Number(jwt.verify(token, env.jwtSecret, { algorithms: ["HS256"] }).sub);
  } catch {
    throw new AppError(401, "NOT_LOGGED_IN", "Please log in.");
  }
  const [user] = await query(
    "SELECT id, full_name, email, role FROM users WHERE id = ? AND status = 'ACTIVE'", [id],
  );
  if (!user) throw new AppError(401, "NOT_LOGGED_IN", "This account is not active.");
  req.user = user;
  next();
}

const requireRole = (...roles) => (req, _res, next) => {
  if (!roles.includes(req.user.role))
    throw new AppError(403, "FORBIDDEN", `This page needs the role ${roles.join(" or ")}.`);
  next();
};

module.exports = { signIn, signOut, requireUser, requireRole };
