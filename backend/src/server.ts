import { createApp } from "./app.js";
import { createPool } from "./db.js";

const port = Number(process.env.PORT ?? 3000);
const pool = createPool();
const server = createApp(pool).listen(port, "0.0.0.0", () => {
  console.log(JSON.stringify({ level: "info", msg: "listening", port, version: process.env.APP_VERSION ?? "dev" }));
});

// Keep idle connections open longer than a typical proxy/ingress idle timeout
// (nginx and cloud load balancers use about 60s). Node's 5s default can close a
// connection at the same moment the proxy reuses it, which shows up as a 502.
server.keepAliveTimeout = 65_000;
server.headersTimeout = 66_000;

// Finish in-flight requests, then exit.
function shutdown(signal: string) {
  console.log(JSON.stringify({ level: "info", msg: "shutting down", signal }));
  server.close(async () => {
    await pool.end();
    process.exit(0);
  });
  setTimeout(() => process.exit(1), 25_000).unref();
}
process.on("SIGTERM", () => shutdown("SIGTERM"));
process.on("SIGINT", () => shutdown("SIGINT"));
