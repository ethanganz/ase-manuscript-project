# ase-manuscript-project

A web-based application for recognizing, analysing and understanding historical manuscripts.

## Overview

One application, three cooperating parts:

- **frontend/** — the user interface. A React page where people browse collections of uploaded manuscripts, view page images, and explore places mentioned in the text on an interactive map.
- **backend/** — the server. A FastAPI app that serves the frontend, authenticates users, stores uploaded files and metadata in Supabase, and turns PDFs into page images.
- **HTR-NLP/** — the machine-learning pipeline, run separately. It turns cropped handwritten manuscript lines into text with a trained TrOCR model, then turns that text into place mentions with a GLiNER model plus historical place-name variants.

The frontend calls the backend over HTTP. The backend writes and reads files and rows in Supabase. HTR-NLP reads the transcriptions and page images produced by the rest of the app and writes place mentions back, which the frontend displays on the map.

## Live

The header links to a dedicated **Bullinger Comparison** page with four
manuscript lines from letters 611, 6, 7 and 9 (Latin and German). Each slide shows
the manuscript image, reference transcription, saved HTR output, optional difference
highlighting and character error rate. Previous/Next, slide indicators and optional
autoplay move between manuscripts. Open
`#bullinger-comparison` to go directly to the page. The displayed prediction is the recorded
CPU inference output, not a live recognition request or an independent benchmark.
Source artifacts are in `HTR-NLP/examples/`; the frontend bundles a copy under
`frontend/src/data/bullinger/`, including the dataset license. Arbitrary uploaded
pages do not yet have matched references or HTR results in the viewer.

The application is live at:

**https://manuscript.ethanganz.com**

It is served from the Docker images built by CI on every push to `main`; see [Deploying to the server](#deploying-to-the-server).


## Run locally

### Prerequisites

- Python 3.10+ (CI uses 3.10)
- Node.js 24 and npm
- Optional: a Supabase project (only needed to keep data between restarts)

### Quick start (demo mode, no accounts needed)

Demo mode keeps everything in memory and starts with a sample collection that
already has a transcribed page and places on the map. Nothing is saved when the
backend stops.

```bash
# 1. Backend  ->  http://localhost:3000
cd backend
python -m venv .venv
source .venv/bin/activate            # Windows: .venv\Scripts\activate
pip install -r requirements-dev.txt
cp .env.example .env                 # then set DEMO_MODE=true in .env
uvicorn main:app --reload --port 3000

# 2. Frontend (second terminal)  ->  http://localhost:5173
cd frontend
npm ci
npm run dev
```

Log in with **demo@example.com / demo-password**. New accounts also work: the
verification link is printed in the backend log instead of being emailed.

### With your own Supabase project

1. Create a project at [supabase.com](https://supabase.com).
2. **SQL Editor** → paste all of `backend/database/schema.sql` → **Run**.
   (Optional: `backend/database/seed/demo_places.sql` adds demo places after
   you have uploaded some pages.)
3. **Storage** → create a **private** bucket named `documents`.
4. **Project Settings → API**: put the project URL and the `service_role`
   (secret) key into `backend/.env` as `SUPABASE_URL` / `SUPABASE_API_KEY`,
   and set `DEMO_MODE=false`.
5. Set `JWT_SECRET` to a long random string. For verification emails, add a
   `RESEND_API_KEY` from [resend.com](https://resend.com); without one,
   registration works but the email is not sent.
6. Start backend and frontend as in the quick start.

Handwriting recognition is optional and runs as a separate service; see
`HTR-NLP/README.md` and `HTR_SERVICE_URL` in `backend/config.py`. Without it,
uploaded pages are stored and stay "pending".

### Tests

```bash
cd backend && python -m pytest        # offline, uses the in-memory repository
cd frontend && npm run lint && npm run build
```


## Database

PostgreSQL on Supabase. Only the backend connects to it, with the
`service_role` key; the browser only talks to the backend.

| Table | Holds |
| --- | --- |
| `users` | accounts (email, bcrypt password hash, verification state) |
| `collections` | named groups of documents, with `owner_id` and `is_public` |
| `documents` | one uploaded file (PDF / image), stored in Supabase Storage |
| `pages` | one row per page image, with size and recognition status |
| `page_lines` | the recognised text of a page, one row per line, with its box and places |
| `text_lines` | imported reference transcriptions, with full-text search |
| `places`, `place_mentions` | places found in the text, and the pages that mention them (view: `mention_details`) |
| `reports` | users reporting a collection to its owner |

**Changing the schema:** add `backend/database/migrations/NNN_short_name.sql`
with the next free number, written so it can safely run again
(`if not exists`, …). Then run `python -m database.build_schema` in `backend/`
to regenerate `schema.sql`, and run the new migration in the Supabase SQL
editor. CI fails if `schema.sql` is out of date or two migrations share a number.

**Access control:** the backend decides who sees what. Private collections are
already filtered out in the database query, and every route checks visibility
again before answering (a private collection answers 404 to others, so its
existence is not revealed). As a second barrier, migration
`012_lock_down_client_roles.sql` gives the public `anon` and `authenticated`
roles no table privileges and a "deny" RLS policy on every table, so even a
leaked public key cannot read or write anything.


## Codebase organization

### `backend/`

FastAPI (Python) REST API.

- `main.py` — creates the app and registers all routes.
- `config.py` — environment variables (Supabase URL/key, JWT secret, upload limits, mail).
- `schemas.py` — Pydantic request/response shapes.
- `deps.py` — FastAPI dependencies: database, storage, mailer, current-user checks.
- `database/` — the only code that reads/writes the PostgreSQL tables (see [Database](#database)):
  `repository.py` (Supabase and in-memory versions), `migrations/` (numbered, run in order),
  `schema.sql` (all migrations in one file, generated), `seed/` (demo data only).
- `services/` — auth, email (Resend), file ingestion (PDF/ZIP → page images), and storage (Supabase Storage), plus `demo.py` (sample data for `DEMO_MODE`).
- `routes/` — one file per resource: `ask`, `auth`, `collections`, `documents`, `map`, `reports`.
- `tests/` — pytest suite; the repositories and storage have in-memory fakes so they run offline.

### `frontend/`

React 19 + Vite + Tailwind CSS single-page app.

- `src/App.jsx` — root component; owns global state (user, modal, notices).
- `src/main.jsx` — entry point.
- `src/components/` — the screens: `Hero`, `CollectionSection` (list), `MapSection` (country map), `CollectionViewer` (page + transcription), `UploadSection`, `ProfilePage`, `AuthModal`, etc.
- `src/api/` — thin `fetch()` wrappers for each backend resource.
- `src/tools/` and `src/library/` — shared helpers (`useFetch`, page-image URLs, country names).
- `src/data/` — mock transcripts/collections for demoing without uploads.
- `vite.config.js` — Vite + React + Tailwind; `index.html` and `public/` hold static assets.

### `HTR-NLP/`

Handwriting recognition and place-resolution pipeline (Python 3.10).

- `scripts/` — `transcribe_images.py` (TrOCR), `extract_places.py` (GLiNER + historical-aliases), plus download and build helpers.
- `configs/` — inference configs (window size, thresholds, model IDs).
- `models-release/` — the distributed TrOCR checkpoint (delivered as a GitHub Release asset, not in Git).
- `data/splits/` — training/validation/test line manifests.
- `scripts/download_model.py` / `download_htr_checkpoint.py` — fetch pinned model snapshots.
- `docs/` — dataset, reproduction, and evaluation notes.

### `docs/` and root

Project documentation (`docs/ASE_Manuscript_Project_Documentation.pdf`, `docs/tech_stack.md`, `docs/upload_pipeline.md`, …), `docker-compose.yml`, `deploy.sh`, and the GitHub Actions CI workflow that build and push the backend and frontend images to GHCR.

### `Presentations/`

Slides and demo videos of the presentations shown during the ASE lecture.

## Deploying to the server

CI (`.github/workflows/docker-build.yml`) builds the images on push to `main`
and pushes them to GHCR tagged with the version in `backend/docker/IMAGE_VERSION`
and `frontend/docker/IMAGE_VERSION`, plus `:latest` and the commit SHA.

**Which tag the server runs is set on the server**, in an `.env` file next to
`docker-compose.yml` (gitignored):

```bash
BACKEND_IMAGE_VERSION=0.0.1
FRONTEND_IMAGE_VERSION=0.0.1
```

Docker Compose reads `.env` automatically, so either:

```bash
./deploy.sh                 # git pull + docker compose pull + up -d
# or manually:
docker compose pull && docker compose up -d
```

`deploy.sh` prefers `.env`, falls back to the `IMAGE_VERSION` files if a
variable isn't set there, and compose falls back to `:latest` if neither exists.

**To deploy a new version:** bump the `IMAGE_VERSION` file(s), push to `main`,
wait for CI, then update the tags in the server's `.env` and run `./deploy.sh`.

**To roll back:** edit the server's `.env` to an older tag (old tags stay in
GHCR) and run `docker compose pull && docker compose up -d`.
