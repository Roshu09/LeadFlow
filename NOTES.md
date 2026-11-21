# NOTES

Short version: LeadFlow runs the same way on a laptop and in the pipeline: Docker images, a k3d cluster created by Terraform, a Helm chart for the apps, and GitHub Actions on top. How to run it is in the README.

## What I built (sketch)

```
 git push to main
       |
       v
 GitHub Actions: tests + chart/Terraform checks + secret scan
       |  (all green)
       v
 build both images ---push---> GHCR (tag = commit SHA)
       |
       v
 release job: k3d cluster + Terraform platform (same scripts as locally)
              pull the pushed images, helm upgrade --atomic, verify.sh from outside

 Laptop (scripts/up.sh, scripts/deploy.sh):

 browser -> localhost:8080 -> k3d load balancer -> Traefik ingress
              /api, /version -> API  (2 pods) -+
              /              -> web  (2 pods)  +--> Postgres (StatefulSet, 1 volume)
 Terraform owns: cluster, namespace, generated DB password Secret, Postgres.
 Helm owns:      API, web, ingress, migration Job (the part that changes every release).
```

Proof that it works is in `docs/proof/` (release under load, failed release, control experiment, rollback) and in the green and red pipeline runs linked in the README.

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
- **Pod hardening:** non-root user, no privilege escalation, all Linux capabilities dropped, default seccomp profile, resource requests and limits, no mounted Kubernetes API token (`automountServiceAccountToken: false`, the pods never call the API), read-only root filesystem on the API, the UI (verified with `docker run --read-only`; writable `emptyDir`s only for `/tmp` and the Next.js cache) and the migration job.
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

**Where they live and how they travel**

| Secret | Created by | Stored in | Reaches the app via |
|--------|-----------|-----------|---------------------|
| Database password | Terraform `random_password` (32 URL-safe characters, never typed or committed) | Terraform state (local, git-ignored) and a Kubernetes Secret `leadflow-db` | `secretKeyRef` env vars in the pods. The chart only references the Secret by name, so the value is in no manifest and no Helm release. |
| Compose password (local, optional) | `openssl rand` into `.env` | `.env`, git-ignored (only `.env.example` is committed) | Compose variable substitution |
| CI database password | `openssl rand` in the test job, masked with `::add-mask::` | the runner, for the length of the job | environment variable |
| Registry access | the automatic `GITHUB_TOKEN`, per job | nowhere (short-lived) | `docker/login-action` |

No long-lived credential exists in the repo, in the pipeline, or in my GitHub settings.

**Keeping them out of git, including history:** `.gitignore` covers `.env*`, Terraform state and tfvars, kubeconfigs and keys. The pipeline runs gitleaks over the *full* history on every push and pull request.

**Keeping them out of logs:**
- The API logs only fixed messages, the port, the version and error messages. It never logs the connection string or request bodies.
- Terraform and Helm outputs name the Secret, never its contents; the generated password and the Secret data are marked sensitive by their providers, so `terraform apply` prints them as `(sensitive value)`.
- CI-generated passwords are masked in the log.

**Least privilege:** workflows are read-only by default and only the build job may write packages. The app pods (API, UI, migration Job) run as non-root, with all capabilities dropped, no API token mounted and a read-only filesystem. The database pod is not hardened yet: it uses the stock Postgres image defaults (see below).

**Honest limits (what I would change for a real environment):**
- A Kubernetes Secret is base64, not encryption. Anyone who can read Secrets in the namespace can read the password.
- The Terraform state file holds the password in plain text. It is local and git-ignored; for a team it needs an encrypted remote backend.
- No rotation procedure yet. Rotating means a new `random_password`, an apply, and a restart of the database and API pods, with a short window to coordinate.
- For real use I would use a secret manager (a cloud one, or SOPS-encrypted files) plus the External Secrets Operator, so the cluster pulls the value and Terraform state never contains it.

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

**What I actually ran: 0.** Everything ran on my laptop (k3d) and on GitHub's free tier. Nothing below was bought; it is an estimate.

**Assumptions:** a small team, about 10 to 20 users, a few requests per second at peak, one environment, a target of roughly 99.5% availability (a few hours of downtime a month is acceptable), data that can be restored from last night's backup. The chart asks for about 0.25 CPU and 0.6 GiB of memory in total, so one small server is enough.

**Option A, recommended: one VM running k3s (the same stack as here)**

| Item | Monthly | Basis |
|------|---------|-------|
| Hetzner Cloud CX33 server (CX23 at EUR 5.49 would also fit; CX33 leaves headroom for rollouts, which briefly run extra pods) | EUR 8.49 excl. VAT | Hetzner price list, prices valid from 15 June 2026 |
| Nightly `pg_dump` to object storage | about EUR 1 to 5 | assumption, not checked |
| Domain name | about EUR 1 | assumption |
| TLS certificate | 0 | Let's Encrypt |
| CI | 0 | GitHub Free includes 2,000 Actions minutes a month for private repos; one run took 5m27s, so about 300 runs |
| **Total** | **about EUR 10 to 15** | |

Trade-off: one VM is a single point of failure. Releases are still zero-downtime, but a dead VM means an outage until it is rebuilt from Terraform and the backup restored.

**Option B, managed on AWS (for comparison, not recommended at this size)**

| Item | Monthly | Basis |
|------|---------|-------|
| EKS control plane | about USD 73 | USD 0.10 per hour, from the AWS EKS pricing page |
| Worker nodes, load balancer, data transfer | not priced here | would add tens of dollars |
| RDS PostgreSQL, db.t4g.micro single-AZ | about USD 12 | third-party figure, not from AWS directly; Multi-AZ is roughly double (assumption) |
| **Total** | **well over USD 100** | the two checked lines alone are about USD 85 |

I would move from A to B only when losing a day of data, or a few hours of downtime, costs more than the difference.

**How the throwaway cluster in the pipeline differs from a real one:** it is created fresh on a runner for each release and destroyed afterwards, so it has no persistent data, no domain or TLS, one node, a freshly generated database password each time, and images loaded from the pushed copies rather than pulled by the cluster itself. It proves that the artifacts build, deploy, pass the probes and answer the right version. It does not prove anything about upgrading a long-lived database or about real-world capacity.

## What is missing, and what I would do next

**Missing or weak (in the order I would fix them):**
1. **Branch protection is not enforced.** The red pull request in my test could still have been merged. Requiring the checks needs branch protection, which private repos only get on a paid GitHub plan.
2. **No persistent environment.** The pipeline releases to a throwaway cluster, and the laptop is released by hand with `scripts/deploy.sh`. A real target would be one VM with k3s created by Terraform, deployed to from the pipeline.
3. **No backups and no tested restore** for the database. With one replica and one volume, the data is only as safe as the disk.
4. **Secrets:** state file and Secret are not encrypted; no rotation (see Secrets).
5. **No monitoring, alerts or log collection.** Probes and `verify.sh` only prove health at release time.
6. **Supply chain:** images are not scanned for vulnerabilities or signed, and actions are pinned to major versions instead of commit SHAs.
7. **Expand/contract is a rule, not a check.** Nothing stops a destructive migration from being merged.
8. **The zero-downtime proof runs from my laptop**, not in the pipeline.
9. **The database pod is not hardened** like the app pods (it still has an API token mounted and no security context). I left it alone because changing it restarts the database; it is a small Terraform change for the next iteration.
10. **No TLS or domain**, one database replica, no autoscaling.

**What I deliberately left out:** a second environment, a cloud account (no spend), service mesh, GitOps tooling and Argo/Flux. One working environment that I can explain seemed better than several that I cannot.

**Next, if I had another day:** branch protection and required checks, a Trivy scan job, the rollout-under-load proof as a pipeline job, a nightly backup with a restore test, and external secrets with an encrypted remote Terraform state.
