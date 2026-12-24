const mysql = require("mysql2/promise");
const { env } = require("../config/env");
const { toAppError } = require("./errors");

const pool = mysql.createPool({
  ...env.db,
  charset: "UTF8MB4_0900_AI_CI",
  connectionLimit: 20,
  dateStrings: true, // DATE and DATETIME stay text, in Vietnam time, as MySQL stores them
  decimalNumbers: true, // VND amounts are far below 2^53, so a JS number is exact
});

// Read-only query. Values always go through placeholders, never into the SQL text.
async function query(sql, params = []) {
  try {
    const [rows] = await pool.execute(sql, params);
    return rows;
  } catch (error) {
    throw toAppError(error);
  }
}

// Calls a stored procedure.
//   call("sp_cancel_booking", [id, userId, reason])          -> first result set
//   call("sp_create_booking", [...], ["booking_id", ...])    -> { booking_id, ... }
// `name` and `outs` come from our own code, never from a request.
async function call(name, params, outs = []) {
  const args = [...params.map(() => "?"), ...outs.map((out) => `@out_${out}`)].join(", ");
  const values = params.map((value) => (value === undefined ? null : value));
  for (let attempt = 1; ; attempt += 1) {
    let connection;
    try {
      // OUT values live in session variables, so both statements need one connection
      connection = await pool.getConnection();
      const [result] = await connection.execute(`CALL ${name}(${args})`, values);
      if (!outs.length) return Array.isArray(result) ? result[0] : undefined;
      const [rows] = await connection.query(
        `SELECT ${outs.map((out) => `@out_${out} AS ${out}`).join(", ")}`,
      );
      return rows[0];
    } catch (error) {
      // MySQL already rolled the whole transaction back, so repeating it is safe
      if (error.code === "ER_LOCK_DEADLOCK" && attempt < 3) continue;
      throw toAppError(error);
    } finally {
      connection?.release();
    }
  }
}

module.exports = { pool, query, call };
