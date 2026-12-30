# AGENTS.md — Engineering Standards for FounderOps Business OS

This document defines mandatory coding, architecture, security, and testing standards for all contributors and AI agents working in this repository.

## 1. Modular Architecture
- **Frontend separation:** Keep markup (`index.html`), styles (`styles/*.css`), and client logic (`js/*.js`) in separate, single-responsibility modules. Avoid inline `<script>` or `<style>` blocks in HTML.
- **Backend separation:** Split PowerShell server responsibilities into focused modules under `server/` (`config.ps1`, `db.ps1`, `auth.ps1`, `routes/*.ps1`, `ai.ps1`, `utils.ps1`). Keep `serve.ps1` as a thin entrypoint.
- **Small, single-purpose functions:** Functions must do one thing well with shallow nesting and early returns. Duplicate logic must be extracted into shared helpers.

## 2. Naming Conventions
- **JavaScript:** `camelCase` for variables and functions, `PascalCase` for classes/constructors, `UPPER_SNAKE_CASE` for constants.
- **PowerShell:** Approved `Verb-Noun` PascalCase for functions (e.g., `Get-WorkspaceData`, `Save-DbState`), `camelCase` for local variables, `UPPER_SNAKE_CASE` for environment variable names.
- **Files & Folders:** `kebab-case` for filenames (e.g., `lead-discovery.js`, `maps-service.ps1`).

## 3. Mandatory Error Handling & Validation
- **No silent catches:** Every `try/catch` block must log or return a structured error (`{ ok: false, error: "..." }`). Never leave empty `catch {}` blocks.
- **Input validation:** Validate all API request bodies, query parameters, and form inputs at the boundary (required fields, types, lengths, formats) and return `400 Bad Request` on invalid input.
- **Async UI states:** All network/async UI actions must show a loading state, disable duplicate submissions, and surface clear error/success feedback to the user.

## 4. Secrets & Environment Variables
- **Zero hardcoded secrets:** Never hardcode API keys, passwords, OAuth client secrets, or tokens in source files.
- **Environment-driven config:** Load all secrets from `.env` (documented in `.env.example`) via `[Environment]::GetEnvironmentVariable(...)` on the server. Never expose server-side secrets to frontend responses or logs.
- **Ignore rules:** Keep `.env`, runtime databases (`data/founderops.db.json`, `data/tenants/`), and backups excluded in `.gitignore` and `.antigravityignore`.

## 5. Performance & Token Optimization
- Cache repeated external API/AI responses where appropriate and enforce per-workspace rate limits.
- Debounce high-frequency UI inputs (search/filter) before triggering API calls.
- Cap and compress LLM context payloads to avoid unnecessary token usage.

## 6. Documentation & Testing
- Add concise JSDoc / PowerShell comment-based help headers to all public functions and non-obvious logic.
- Every core module must have unit tests under `tests/` that can be executed locally without external network dependencies.
