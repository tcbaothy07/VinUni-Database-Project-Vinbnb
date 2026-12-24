const { AppError } = require("../shared/app-error");

// Procedures report a broken rule with SIGNAL '45000' and the text "CODE: message".
// Every code not listed here becomes 409 Conflict.
const STATUS = {
  UNAUTHORIZED: 403,
  UNAUTHORIZED_REVIEW: 403,
  USER_NOT_ACTIVE: 403,
  SELF_UPDATE_BLOCKED: 403,
  CAPACITY_EXCEEDED: 422,
  PAYMENT_AMOUNT_MISMATCH: 422,
  DATE_RANGE_TOO_LARGE: 422,
};

function statusOf(code) {
  if (STATUS[code]) return STATUS[code];
  if (code.endsWith("_NOT_FOUND")) return 404;
  if (code.startsWith("INVALID_") && code !== "INVALID_BOOKING_STATUS") return 422;
  return 409;
}

const UNAVAILABLE = new Set([
  "ECONNREFUSED", "ECONNRESET", "ETIMEDOUT", "ENOTFOUND", "PROTOCOL_CONNECTION_LOST",
  "ER_LOCK_WAIT_TIMEOUT", "ER_LOCK_DEADLOCK", "ER_CON_COUNT_ERROR",
]);

// Turns a MySQL error into an answer for the client. SQL text is never sent out.
function toAppError(error) {
  if (error.sqlState === "45000") {
    const match = /^([A-Z_]+): (.*)$/s.exec(error.sqlMessage || "");
    if (match) return new AppError(statusOf(match[1]), match[1], match[2]);
  }
  switch (error.code) {
    case "ER_DUP_ENTRY":
      return new AppError(409, "DUPLICATE", "This value already exists.");
    case "ER_ROW_IS_REFERENCED_2":
      return new AppError(409, "IN_USE", "Other records still depend on this one.");
    case "ER_NO_REFERENCED_ROW_2":
      return new AppError(422, "REFERENCE_NOT_FOUND", "A referenced record does not exist.");
    case "ER_CHECK_CONSTRAINT_VIOLATED":
    case "ER_DATA_TOO_LONG":
    case "ER_WARN_DATA_OUT_OF_RANGE":
    case "ER_BAD_NULL_ERROR":
      return new AppError(422, "INVALID_DATA", "The data breaks a database rule.");
  }
  if (UNAVAILABLE.has(error.code))
    return new AppError(503, "DATABASE_BUSY", "The database is busy. Please try again.");
  return error;
}

module.exports = { toAppError };
