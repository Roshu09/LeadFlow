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
| 4 | The UI calls `/api/...` with relative URLs and the production rewrite is empty, so the ingress must route `/api` to the API and everything else to the UI. | Done for local Compose (nginx, `deploy/compose/nginx.conf`); the cluster ingress will use the same rules |
| 5 | `/healthz`, `/readyz` and `/version` are not under `/api`, so an ingress that only forwards `/api` cannot reach them. | Decided: expose only `/version` publicly, so the pipeline can check from outside which build answers. `/healthz` and `/readyz` stay internal, for the orchestrator's probes. No app change needed. |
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

- **Images:** one multi-stage Dockerfile per app (`node:22-alpine`, non-root `node` user, `node` as the main process so SIGTERM reaches the app). The API image also runs the migration Job (`node dist/migrate.js`).
- **Ports:** API 3001, UI 3000, both set explicitly.
- **Routing:** one entry point splits traffic: `/api/*` to the API, `/version` to the API, everything else to the UI. Locally this is nginx in Compose; in the cluster it will be an ingress with the same rules.
- **Version stamp:** the image is built with `APP_VERSION=<git sha>`, and `/version` returns it. "Healthy" will mean: `/readyz` passes inside the cluster, and `/version` through the public route equals the commit just deployed.
- **Local run:** `docker compose up --build -d` starts db, a one-shot migrate job, the API, the UI and the proxy. The database is not published to the host. Migrations run as their own step before the API starts, as the starter intends.
- **Local secrets:** the Compose database password comes from a git-ignored `.env`, with `.env.example` as the template.
- **Where it runs:** a single-node k3d cluster (k3s in Docker), Kubernetes version pinned in `infra/cluster/k3d.yaml`. Free, starts in about a minute, and the same definition can be used on the CI runner. Metrics-server is disabled to save memory.
- **Infrastructure as code:** Terraform in two stages. `infra/cluster` creates the cluster (k3d has no native provider, so a `terraform_data` resource runs the k3d CLI against `k3d.yaml`). `infra/platform` creates the namespace, the database and its credentials with the Kubernetes provider. Two stages because that provider needs a reachable cluster when it is configured. Apps are not in Terraform: the pipeline deploys them with Helm, so a release never needs infrastructure permissions.
- **How traffic reaches the apps:** k3d maps host port 8080 to the cluster load balancer, which hands it to Traefik, the ingress controller that ships with k3s. The Helm chart will define the Ingress rules (same split as the Compose proxy).
- **Database:** official `postgres:16` as a one-replica StatefulSet with a 1 Gi volume, written by hand instead of using a third-party chart (fewer moving parts, fully readable). A managed database would replace it in a real setup.
- **How the database password travels:** `random_password` (Terraform) creates it, a Kubernetes Secret holds it, and pods read it by reference (`secretKeyRef`). It is never typed, committed or printed. It does sit in the Terraform state file, which is local and git-ignored; a real setup would use an encrypted remote backend. Note that a Kubernetes Secret is only base64-encoded, not encrypted: anyone with `kubectl` access to the namespace can read it, so access to the namespace is the real protection.
- **Deploying the apps:** one Helm chart (`deploy/helm/leadflow`) for the API, the UI, the ingress and the migration job. Releases use `helm upgrade --install --atomic`, so a failed release rolls itself back.
- **What makes a release invisible to users (zero downtime):**
  - *Rolling update with `maxUnavailable: 0`, `maxSurge: 1`:* a new pod starts and must be Ready before an old one is removed, so capacity never drops. `minReadySeconds: 5` stops a flapping pod from counting.
  - *Readiness vs liveness:* readiness uses `/readyz` (database reachable) and only removes a pod from traffic. Liveness uses `/healthz` (process alive) and deliberately does not touch the database, so a database outage cannot make Kubernetes restart healthy API pods.
  - *`preStop` sleep (10s):* a terminating pod keeps serving while the ingress learns to stop routing to it. Without it, SIGTERM closes the listener at once and requests sent in that window fail (reproduced locally, trap 2).
  - *Grace period 45s:* at least `preStop` (10s) plus the 25s the app allows itself to drain, plus margin.
  - *PodDisruptionBudget (`minAvailable: 1`):* a node drain can never remove both replicas at once.
- **Migrations:** a Helm `pre-install,pre-upgrade` hook Job runs `node dist/migrate.js` from the new image before the Deployments change. If it fails, Helm stops and the running version is untouched. One Job per release also removes the concurrent-migration risk (trap 7).
- **Images locally vs in the pipeline:** locally, `scripts/deploy.sh` builds the images and loads them into k3d (built with `--provenance=false`, because BuildKit attestation manifests break `k3d image import`). The pipeline will push to a registry instead. The chart is identical.
- **How "healthy" is proven:** `scripts/verify.sh <version>` polls the public `/version` route until it returns the version just deployed, then calls the UI and an API route through the same entry point.
- **Pod hardening:** non-root user, no privilege escalation, all Linux capabilities dropped, default seccomp profile, resource requests and limits, read-only root filesystem on the API and the migration job. The UI's read-only mode exists as a switch but is off until verified.
- **Kubernetes `HOSTNAME` trap:** Kubernetes overwrites `HOSTNAME` with the pod name, which would undo the image's `HOSTNAME=0.0.0.0` for the Next.js server. The chart sets it explicitly.

## Secrets

TODO

## Rollback: what it does and does not undo

TODO

## Cost estimate

TODO

## What is missing, and what I would do next

TODO
