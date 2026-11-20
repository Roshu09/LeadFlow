import pg from "pg";

/** Build a connection pool from DATABASE_URL (no default on purpose). */
export function createPool(): pg.Pool {
  const url = process.env.DATABASE_URL;
  if (!url) {
    throw new Error("DATABASE_URL is not set");
  }
  const pool = new pg.Pool({
    connectionString: url,
    max: Number(process.env.DB_POOL_MAX ?? 10),
    connectionTimeoutMillis: 5000,
  });

  // An idle client can fail at any time (database restart, failover, network
  // drop). pg re-emits that on the pool, and with no listener Node treats it as
  // an uncaught exception and kills the process. Log only the message (never the
  // client or config objects) and let the pool open a fresh connection next time.
  pool.on("error", (err) => {
    console.error(JSON.stringify({ level: "error", msg: "idle database client error", error: err.message }));
  });

  return pool;
}
