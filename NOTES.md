# NOTES

Work in progress. Sections marked TODO get filled in as the pieces are built.

## What I built (sketch)

TODO once the pipeline and cluster exist.

## Traps I found in the starter

Found by reading the code, then confirmed by running it where marked.

| # | Finding | Status |
|---|---------|--------|
| 1 | The API crashes if the database drops an idle connection: `db.ts` had no `error` listener on the pool. | Reproduced, **fixed** (`db.ts`, regression test `test/resilience.test.ts`) |
| 2 | After SIGTERM the API refuses new connections immediately, while the load balancer still sends traffic for a moment. Needs a `preStop` delay in the deployment. | Reproduced, **handled** in the Helm chart (`preStop` sleep, readiness gating, surge-only rollout) and proven under load (`scripts/prove.sh`) |
| 3 | `npm run seed` and the test suite both `TRUNCATE` the tables. The pipeline must never run seed, and tests only run against a throwaway database. | Handled in the pipeline design |
| 4 | The UI calls `/api/...` with relative URLs and the production rewrite is empty, so the ingress must route `/api` to the API and everything else to the UI. | Done for local Compose (nginx, `deploy/compose/nginx.conf`); the cluster ingress will use the same rules |
| 5 | `/healthz`, `/readyz` and `/version` are not under `/api`, so an ingress that only forwards `/api` cannot reach them. | Decided: expose only `/version` publicly, so the pipeline can check from outside which build answers. `/healthz` and `/readyz` stay internal, for the orchestrator's probes. No app change needed. |
| 6 | Port mismatch: code default 3000, README and `.env.example` say 3001, and the Next.js server also defaults to 3000. | Decided: API 3001, UI 3000, both set explicitly |
| 7 | Migrations take no lock, so two runners at once could collide. | Mitigated by running one migration Job per release |
| 8 | A rollback restores the old code, not the old schema, so migrations must stay backward compatible. | **Documented** under Rollback below; rule: expand/contract migrations |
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
- **Pod hardening:** non-root user, no privilege escalation, all Linux capabilities dropped, default seccomp profile, resource requests and limits, read-only root filesystem on the API, the UI (verified with `docker run --read-only`; writable `emptyDir`s only for `/tmp` and the Next.js cache) and the migration job.
- **Kubernetes `HOSTNAME` trap:** Kubernetes overwrites `HOSTNAME` with the pod name, which would undo the image's `HOSTNAME=0.0.0.0` for the Next.js server. The chart sets it explicitly.

## Pipeline (GitHub Actions, `.github/workflows/ci.yml`)

| Job | Runs on | What it does |
|-----|---------|--------------|
| Tests and lint | PR and main | API type check and integration tests against a throwaway Postgres (password generated in the job), UI lint and build |
| Chart and Terraform checks | PR and main | `helm lint --strict`, `helm template`, `terraform fmt -check`, `terraform validate` for both stages |
| Secret scan | PR and main | gitleaks over the full git history |
| Build and push images | after the three above | Builds both images; pushes to GHCR only on main (pull requests build but do not push). Tag = short commit SHA |
| Release to a throwaway cluster | main only | Pulls the images just pushed, creates the same k3d cluster and Terraform platform as `scripts/up.sh`, deploys with the same Helm chart (`SKIP_BUILD=1 scripts/deploy.sh`), and `verify.sh` proves the new version answers through the ingress |

Decisions:
- **No stored secrets.** The pipeline uses only the automatic `GITHUB_TOKEN`, with read-only permissions by default and `packages: write` only in the build job. Database passwords are generated during the run (`openssl rand` in the test job, Terraform `random_password` in the release job).
- **Nothing is built twice.** The release job deploys the images that were pushed, pulled by SHA, so what is tested and pushed is what runs.
- **Deploy target.** A GitHub-hosted runner cannot reach a laptop, so "deploy" means a real release into an ephemeral cluster that is built exactly like the local one. The same chart deploys locally with `scripts/deploy.sh`; a self-hosted runner on that machine would be the way to deploy there from the pipeline.
- **A bad release fails the job:** Helm `--atomic` rolls back and `verify.sh` refuses to pass.
- **Concurrency:** a newer push to the same pull request cancels the older run; runs on main are never cancelled midway.
- **Actions are pinned to major versions** and tools (k3d, gitleaks, Terraform) to exact versions. Pinning to commit SHAs would be the next hardening step.

## Secrets

TODO

## Rollback: what it does and does not undo

**One command:** `bash scripts/rollback.sh` (previous revision) or `bash scripts/rollback.sh <revision>`. It runs `helm rollback --wait`, then `scripts/verify.sh` to prove the old version is the one answering. Rollback re-applies the old Deployments through the same rolling strategy, so it is also zero-downtime.

**Undone:** image versions, Deployments, Services, Ingress, anything in the chart.
**Not undone:** database migrations. Rollback does not run the migration hook, and no down-migrations exist. The old code runs against the newer schema.

**Rule that makes this safe (expand/contract):** a release may only *add* things (nullable columns, new tables, new indexes). Dropping or renaming a column is split over two releases: first stop using it in code, and only in a later release remove it. A release that breaks this rule cannot be rolled back with a code rollback alone and needs a restore from backup.

**Automatic rollback:** every deploy uses `helm --atomic`. If the migration, the rollout or the probes fail, Helm restores the previous revision by itself.

**Evidence (each run via `scripts/prove.sh`, 40 requests/s through the public entry point, k6 fails on any non-200):**
- `rollout`: a normal release under load, expected 0 failed requests.
- `failed-release`: API pods with an 8Mi memory limit can never start; the rollout stalls, Helm rolls back, the old pods kept serving the whole time (`maxUnavailable: 0`), expected 0 failed requests.
- `unsafe`: control experiment. The same broken release as `failed-release`, but with `maxUnavailable=2`, `maxSurge=0` and no `preStop`; expected to fail requests. It proves the load test can detect downtime, so the clean results above mean something. (A first version of this control, a plain rolling update with those unsafe settings and a healthy image, caused 0 failed requests: this app starts fast enough that the gap was not observable. It was replaced by the broken-release pairing, which is deterministic. That pairing also revealed that with `maxUnavailable=2` Helm's `--wait` accepts a release whose pods all crash-loop, because it only waits for `replicas - maxUnavailable` ready pods; `maxUnavailable: 0` is what makes `--atomic` effective.)

**Rollback target:** `rollback.sh` with no argument goes to the *previous revision*, whatever it was. Running it twice toggles between two revisions, and after a bad release plus an automatic rollback the "previous" one may itself be bad. Check `helm history leadflow -n leadflow` and pass the revision explicitly when in doubt.

## Cost estimate

TODO

## What is missing, and what I would do next

TODO
