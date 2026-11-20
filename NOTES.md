# NOTES

Work in progress. Sections marked TODO get filled in as the pieces are built.

## What I built (sketch)

TODO once the pipeline and cluster exist.

## Traps I found in the starter

Found by reading the code, then confirmed by running it where marked.

| # | Finding | Status |
|---|---------|--------|
| 1 | The API crashes if the database drops an idle connection: `db.ts` had no `error` listener on the pool. | Reproduced, **fixed** (`db.ts`, regression test `test/resilience.test.ts`) |
| 2 | After SIGTERM the API refuses new connections immediately, while the load balancer still sends traffic for a moment. Needs a `preStop` delay in the deployment. | Reproduced, to be handled in the Helm chart |
| 3 | `npm run seed` and the test suite both `TRUNCATE` the tables. The pipeline must never run seed, and tests only run against a throwaway database. | Handled in the pipeline design |
| 4 | The UI calls `/api/...` with relative URLs and the production rewrite is empty, so the ingress must route `/api` to the API and everything else to the UI. | To do (ingress) |
| 5 | `/healthz`, `/readyz` and `/version` are not under `/api`, so an ingress that only forwards `/api` cannot reach them. | To decide (health check design) |
| 6 | Port mismatch: code default 3000, README and `.env.example` say 3001, and the Next.js server also defaults to 3000. | Decided: API 3001, UI 3000, both set explicitly |
| 7 | Migrations take no lock, so two runners at once could collide. | Mitigated by running one migration Job per release |
| 8 | A rollback restores the old code, not the old schema, so migrations must stay backward compatible. | To document under rollback |
| 9 | Node's keep-alive timeout (5s) is shorter than common proxy idle timeouts (about 60s), which can cause intermittent 502s. | **Fixed** (`server.ts`) |
| 10 | `.gitignore` had no Terraform or kubeconfig entries, and there was no `.dockerignore`. | **Fixed** |

## Changes to the app, and why

- `backend/src/db.ts`: added a pool `error` listener that logs only the error message (trap 1).
- `backend/src/server.ts`: keep-alive and headers timeouts raised above typical proxy idle timeouts (trap 9).
- `backend/test/resilience.test.ts`: new test that kills an idle connection and checks the API recovers.

## Decisions

TODO

## Secrets

TODO

## Rollback: what it does and does not undo

TODO

## Cost estimate

TODO

## What is missing, and what I would do next

TODO
