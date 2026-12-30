# FounderOps Atelier — Business Operations Command Center

A local-first, multi-tenant **executive operations & CRM dashboard** built with a modular PowerShell HTTP backend and a vanilla HTML/CSS/JS single-page frontend.

---

## Problem & Solution
Early-stage founders, freelancers, and small agencies often scatter customer research, outreach, tasks, and client tracking across spreadsheets and browser tabs. **FounderOps** unifies onboarding, lead discovery, prospect qualification, pipeline tracking, clients/projects, weekly actions, and an executive Copilot inside one lightweight, self-hosted workspace with **zero mandatory paid APIs**.

## Implemented Features
- **Authentication & Workspace Isolation:** Signup, login, logout, session tokens, and per-workspace data isolation (`401` on unauthenticated protected routes).
- **Universal Business Onboarding & URL Extraction:** Extracts business details from a public website URL with SSRF protection (blocks localhost/private IPs and validates redirect hops).
- **Lead Discovery (Hybrid):** Supports Google Places API (New) when `GOOGLE_MAPS_API_KEY` is set, with a **Free OpenStreetMap (Nominatim + Overpass)** fallback, TTL caching, and per-workspace rate limiting.
- **Prospect Qualification & Deduplication:** Rule-based 0–100 scoring (`relevanceScore`, `qualificationStatus`, `priorityCategory`) and `409 Conflict` duplicate prevention.
- **Pipeline, Clients, Projects & Actions:** Full workspace-scoped CRUD for prospects, incoming leads, clients, projects, deals, payments, meetings, follow-ups, emails (drafts), and weekly actions.
- **Hybrid AI Copilot (`/api/ai/assist`):** Uses Gemini 2.0 Flash when `GEMINI_API_KEY` is configured; otherwise routes greetings, feature explanations, draft templates, and live DB status in a clean zero-API rule-based mode.
- **Security Hardening:** Static path-traversal protection and `403` blocks on `.env`, `data/`, `server/`, `*.ps1`, `*.bak`, and `*.log`; mutex-locked atomic JSON DB writes with corrupt-file backup.

## Tech Stack
- **Backend:** PowerShell 5.1+ (`TcpListener` HTTP server, modular `server/*.ps1` scripts)
- **Frontend:** Vanilla HTML5, CSS3, JavaScript (`index.html`, `js/founderops-app.js`, `auth/authority.js`)
- **Database:** Local atomic JSON store (`data/founderops.db.json`, excluded from Git)
- **Optional Integrations:** Google Gemini API, Google Places API (New), Google Sheets OAuth, SMTP

## Architecture & Folder Structure
```text
business-ops-challenge/
├── serve.ps1                 # Primary full-stack PowerShell HTTP server (port 3847)
├── server/
│   ├── config.ps1            # .env loader, paths, MIME types, logging, ID/SHA-256 helpers
│   ├── cache.ps1             # In-memory TTL cache & per-workspace rate limiter
│   ├── http.ps1              # JSON response helpers & SSRF-safe HTML fetcher
│   ├── db.ps1                # Mutex-locked atomic DB read/write & prospect qualification
│   └── maps-service.ps1      # Google Places / Free OSM discovery & auto-discovery
├── index.html                # Single-page dashboard UI
├── js/founderops-app.js      # Frontend API client & module renderers
├── auth/                     # Client-side auth/authority helpers & tests
├── integrations/             # Google Sheets integration helper (OAuth / CSV fallback)
├── server.js / server.py     # Optional static-only fallback servers
├── .env.example              # Placeholder environment variable template
├── AGENTS.md                 # Engineering & coding standards
└── README.md
```

## Local Setup & Startup
1. **Copy environment template:**
   ```powershell
   Copy-Item .env.example .env
   ```
   *(All API keys are optional — FounderOps runs in free/rule-based mode without them.)*
2. **Start the primary server:**
   ```powershell
   powershell -ExecutionPolicy Bypass -File serve.ps1
   ```
3. **Open in browser:** [http://localhost:3847](http://localhost:3847)

## Environment Variables (`.env`)
| Variable | Required | Purpose |
|----------|----------|---------|
| `APP_BASE_URL` | No | Local base URL (default: `http://localhost:3847`) |
| `GEMINI_API_KEY` | No | Enables Gemini 2.0 Flash AI extraction, query generation & Copilot |
| `GOOGLE_MAPS_API_KEY` | No | Enables Google Places API (New); Free OSM fallback works without it |
| `GOOGLE_CLIENT_ID` | No | Enables Google Sheets OAuth; CSV workflow works without it |
| `SMTP_URL` / `SMTP_HOST` | No | Enables approval-only email sending; Draft & Copy works without it |
| `MAPS_DAILY_LIMIT` | No | Per-workspace daily discovery quota (default: `100`) |

## Key API Endpoints
- `GET /api/health` — Server & DB connectivity check
- `GET /api/integrations/status` — Integration readiness (shows `Active - Free OSM Discovery` when no Maps key is set)
- `POST /api/auth/signup`, `/api/auth/signin`, `/api/auth/signout` — Multi-tenant authentication
- `GET /api/bootstrap` — Workspace-scoped initial state load
- `POST /api/onboarding/extract` — SSRF-safe website extraction
- `POST /api/maps/search`, `POST /api/leads/auto-discover` — Lead discovery & scoring
- `GET|POST|PUT|DELETE /api/{collection}` — Scoped CRUD (`prospects`, `incoming-leads`, `clients`, `projects`, `followups`, `meetings`, `deals`, `payments`, `emails`, `actions`)
- `POST /api/ai/assist` — Hybrid Gemini / rule-based Copilot

## Verified Limitations & Future Improvements
- **Untested with live paid keys:** Google Places API, Gemini API, SMTP delivery, and Google Sheets OAuth require real credentials in `.env` to verify end-to-end.
- **Unverified live Overpass search:** Live `/api/maps/search` and `/api/leads/auto-discover` against external OpenStreetMap Overpass servers were not executed in the latest automated audit.
- **Static fallback servers:** `server.js`, `server.py`, and `simple-server.ps1` serve static files only; use `serve.ps1` for the full API.
- **Future improvements:** Extract inline CSS/JS from `index.html` into dedicated `styles/` and `js/` modules, and add automated Pester/browser tests.
