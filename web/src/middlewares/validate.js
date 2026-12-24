const Joi = require("joi");
const { AppError } = require("../shared/app-error");

// validate({ params, query, body }): checked and converted values replace the originals
const validate = (schemas) => (req, _res, next) => {
  const details = [];
  for (const [part, fields] of Object.entries(schemas)) {
    const schema = Joi.isSchema(fields) ? fields : Joi.object(fields);
    const { value, error } = schema.validate(req[part] ?? {}, { abortEarly: false });
    if (error) details.push(...error.details.map((d) => ({ field: d.path.join("."), message: d.message })));
    // Express 5 defines req.query as a getter, so it must be redefined
    else Object.defineProperty(req, part, { value, writable: true, configurable: true, enumerable: true });
  }
  if (details.length) throw new AppError(422, "VALIDATION_ERROR", "Some fields are not valid.", details);
  next();
};

const isDate = (text) => {
  const date = new Date(`${text}T00:00:00Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().startsWith(text);
};

const id = Joi.number().integer().positive();
const date = Joi.string().pattern(/^\d{4}-\d{2}-\d{2}$/).custom((value, helpers) =>
  isDate(value) ? value : helpers.error("any.invalid"));
const money = Joi.number().min(0).max(9_999_999_999_999).precision(2);
const paging = {
  page: Joi.number().integer().min(1).max(10_000).default(1),
  limit: Joi.number().integer().min(1).max(100).default(20),
};

module.exports = { validate, Joi, id, date, money, paging };
