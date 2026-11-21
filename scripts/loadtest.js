// Steady background traffic for the release-safety proofs (run by scripts/prove.sh
// through k6). It mimics a few users browsing: the page, the lead list, the
// stats, and the version route, all through the single public entry point.
//
// The run FAILS if even one request fails. That is the point: a release that
// drops a single request is not zero-downtime.
import http from "k6/http";
import { check } from "k6";

const BASE = __ENV.BASE_URL || "http://localhost:8080";

export const options = {
  scenarios: {
    steady: {
      // A fixed request rate, independent of how fast the server answers, so a
      // slow or missing server cannot hide failures by reducing the load.
      executor: "constant-arrival-rate",
      rate: Number(__ENV.RATE || 40),
      timeUnit: "1s",
      duration: __ENV.DURATION || "150s",
      preAllocatedVUs: 20,
      maxVUs: 200,
    },
  },
  thresholds: {
    http_req_failed: ["rate==0"],
    checks: ["rate==1"],
  },
};

const PATHS = ["/", "/api/leads", "/api/stats", "/version"];

export default function () {
  const path = PATHS[Math.floor(Math.random() * PATHS.length)];
  const res = http.get(`${BASE}${path}`, { timeout: "5s", tags: { name: path } });
  check(res, { "status is 200": (r) => r.status === 200 });
}
