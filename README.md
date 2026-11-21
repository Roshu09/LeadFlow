# LeadFlow

A small lead-management app: track leads, log discussions, set follow-up reminders.

| Part | What it is | Folder |
|------|-----------|--------|
| Web UI | Next.js 16 (React, Tailwind) | `frontend/` |
| API | Express + TypeScript | `backend/` |
| Database | PostgreSQL 16 | created by Terraform (cluster) or Compose |

The UI calls the API with relative URLs (`/api/...`).

## Quick start: the full environment on your laptop

Tested on Fedora with Docker. Needs: Docker, [k3d](https://k3d.io) 5.x, kubectl, Helm 3.x, Terraform 1.x, and port 8080 free. Run everything from the repo root.

```bash
bash scripts/up.sh        # k3d cluster + namespace + generated database password + Postgres (Terraform)
bash scripts/deploy.sh    # build both images, load them, helm upgrade --atomic, then verify from outside
```

Open http://localhost:8080. `deploy.sh` ends with `OK: ... reports <version>` when the release is healthy.

| Task | Command |
|------|---------|
| Release a new version | edit the code, then `bash scripts/deploy.sh` |
| Go back to the previous version | `bash scripts/rollback.sh` (or `bash scripts/rollback.sh <revision>`; see `helm history leadflow -n leadflow`) |
| Prove a release drops no requests | `bash scripts/prove.sh rollout` |
| Prove a broken release heals itself | `bash scripts/prove.sh failed-release` |
| Control experiment (should fail requests) | `bash scripts/prove.sh unsafe` |
| Record all of the above into `docs/proof/` | `bash scripts/record-proof.sh` |
| Tear everything down | `bash scripts/down.sh` |

The proof scripts also need Docker to pull the k6 image on first use.

**Lighter option, no Kubernetes:** Docker Compose runs the same images behind an nginx proxy.

```bash
echo "POSTGRES_PASSWORD=$(openssl rand -hex 16)" > .env     # git-ignored
docker compose up --build                                   # http://localhost:8080
```

Postgres only reads the password when its volume is first created. If you later change the password in `.env`, run `docker compose down -v` first (it deletes the local database), otherwise the migration fails to log in. Compose and the Kubernetes setup both use port 8080, so stop one (`docker compose down`, or `bash scripts/down.sh`) before starting the other.

**Pipeline:** `.github/workflows/ci.yml` runs on every pull request and every push to main (tests, chart and Terraform checks, secret scan, image build; on main also push and a verified release to a throwaway cluster). Pipeline runs and the reasoning behind every decision: see [NOTES.md](NOTES.md).

**Evidence** (the repo is private; these links work once access is shared):
- Green run on main: https://github.com/Roshu09/LeadFlow/actions/runs/44882118612
- Red run that stops a bad change (pull request with a deliberately failing test; build and release were skipped): https://github.com/Roshu09/LeadFlow/pull/1
- Release under load, failed release, control experiment and rollback, as text logs: [docs/proof/](docs/proof/)
- Screenshots of both runs, for readers without repo access: [green](docs/proof/pipeline-green-run.png), [red](docs/proof/pipeline-red-pr.png)

## Run it without containers (development)

You need Node 20 or newer and a PostgreSQL database.

```bash
# 0. A throwaway database (or use any Postgres you have)
docker run -d --name leadflow-db -p 5432:5432 -e POSTGRES_PASSWORD=postgres -e POSTGRES_DB=leadflow postgres:16

# 1. API
cd backend
cp .env.example .env            # then export the variables, or use your shell's way of loading them
npm ci
npm run migrate                 # creates the tables
npm run seed                    # optional sample data
npm run dev                     # http://localhost:3001

# 2. Web UI (another terminal)
cd frontend
cp .env.example .env
npm ci
npm run dev                     # http://localhost:3000
```

## Useful commands

| Where | Command | What it does |
|-------|---------|--------------|
| backend | `npm test` | Integration tests. Need `DATABASE_URL`; they empty the tables. |
| backend | `npm run lint` | Type check. |
| backend | `npm run build` / `npm start` | Compile to `dist/` and run it. |
| backend | `npm run migrate:prod` | Apply migrations from the compiled build. |
| frontend | `npm run lint` | ESLint. |
| frontend | `npm run build` | Production build (standalone output). |

## Configuration

| Variable | Where | Notes |
|----------|-------|-------|
| `DATABASE_URL` | backend | PostgreSQL connection string. Required. |
| `PORT` | backend | Default 3000 in code; the containers and the chart set 3001 explicitly. |
| `APP_VERSION` | backend | Shown by `/version`. |
| `DB_POOL_MAX` | backend | Default 10. |
| `DEV_API_URL` | frontend | Dev only. Not used in production builds. |

## API

| Method | Path | Description |
|--------|------|-------------|
| GET | `/healthz` | Liveness |
| GET | `/readyz` | Readiness (checks the database) |
| GET | `/version` | Running version |
| GET | `/api/leads` | List leads. Optional `?status=` and `?search=` |
| POST | `/api/leads` | Create a lead (`name`, `company?`, `phone?`) |
| GET | `/api/leads/:id` | Lead with its discussions |
| PATCH | `/api/leads/:id` | Update status |
| GET | `/api/leads/:id/discussions` | List discussions |
| POST | `/api/leads/:id/discussions` | Add a discussion (`note`, `follow_up_at?`) |
| GET | `/api/stats` | Dashboard numbers |
