const { AppError } = require("../shared/app-error");

function notFound(req, _res, next) {
  next(new AppError(404, "NOT_FOUND", `No route for ${req.method} ${req.path}`));
}

function errorHandler(error, req, res, _next) {
  // body-parser errors (broken JSON, body too large) carry a 4xx status
  const known = error instanceof AppError || (error.status >= 400 && error.status < 500);
  if (!known) req.log?.error({ err: error }, "Unexpected error");
  if (error.status === 503) res.set("Retry-After", "1");
  res.status(known ? error.status : 500).json({
    error: {
      code: error instanceof AppError ? error.code : known ? "BAD_REQUEST" : "INTERNAL_ERROR",
      message: known ? error.message : "Something went wrong.",
      details: error.details,
    },
  });
}

module.exports = { notFound, errorHandler };
