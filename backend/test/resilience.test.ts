import { after, before, describe, it } from "node:test";
import assert from "node:assert/strict";
import type pg from "pg";
import { createPool } from "../src/db.js";

// Regression test for the "idle client error" crash.
//
// Every connection this file opens is tagged with its own application_name
// (pg reads PGAPPNAME when a connection is made), so terminating "our"
// connections never touches the other test files, which run at the same time
// against the same database.

let pool: pg.Pool;
let control: pg.Pool;

before(async () => {
  process.env.PGAPPNAME = "leadflow-resilience-test";
  pool = createPool();
  await pool.query("SELECT 1"); // connect now, so the idle client carries the tag above

  process.env.PGAPPNAME = "leadflow-resilience-control";
  control = createPool();
});

after(async () => {
  await Promise.all([pool.end(), control.end()]);
});

describe("database connection loss", () => {
  it("survives an idle connection being killed and recovers", async () => {
    await control.query(
      `SELECT pg_terminate_backend(pid)
         FROM pg_stat_activity
        WHERE application_name = 'leadflow-resilience-test'
          AND pid <> pg_backend_pid()`
    );
    // Give the 'error' event time to fire. Without a pool error handler the
    // process dies here and the whole test run fails.
    await new Promise((r) => setTimeout(r, 300));

    const { rows } = await pool.query("SELECT 1 AS ok");
    assert.equal(rows[0].ok, 1);
  });
});
