const { query } = require("../db/mysql");

// Runs a list query with a total count. `from`, `where` and `orderBy` are fixed
// strings in our code; user input is only ever in `params`.
async function page({ select, from, where = [], params = [], orderBy, page: number, limit }) {
  const filter = where.length ? ` WHERE ${where.join(" AND ")}` : "";
  const [{ total }] = await query(`SELECT COUNT(*) AS total FROM ${from}${filter}`, params);
  const data = await query(
    `SELECT ${select} FROM ${from}${filter} ORDER BY ${orderBy} LIMIT ? OFFSET ?`,
    [...params, String(limit), String((number - 1) * limit)], // MySQL refuses a DOUBLE here
  );
  return { data, meta: { page: number, limit, total, pages: Math.ceil(total / limit) } };
}

module.exports = { page };
