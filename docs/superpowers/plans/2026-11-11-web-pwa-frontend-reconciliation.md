# Student Web PWA: Reconcile `frontend/` With the Plan — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the teammates' `frontend/` (React + Vite + TS) into the installable, student-first iOS/Android PWA that the 2026-11-11 "Option A" decision calls for, and close the server gaps it needs.

**Architecture:** Keep `frontend/` as the web client (decision gate in Task 0). It talks to the existing `/api/v1` REST + `/api/v1/ws/live`. The student path is built out first (Google sign-in, registration + photo, live map, ETA, bus card, notices), driver GPS is removed from the browser, and the server gets an explicit CORS/WebSocket-Origin allow-list. PWA shell, hosting and CI come last. Admin web and web push are separate later phases.

**Tech Stack:** React 18, Vite 5, TypeScript, zustand, `@vis.gl/react-google-maps`, vitest (new), FastAPI/pytest (server), Firebase Hosting.

---

## 0. Where the teammates' work stands (audit, 2026-11-11)

**What exists** — `frontend/` on `main` (Peera, 2026-11-09/10), ~900 lines, 20 source files:

| Area | State | Verdict |
|---|---|---|
| API client (`api/client.ts`) | Bearer in header, refresh token in **body**, shared deduped refresh, `SESSION_REPLACED`, cold-start retry, cursor `listAll` | Good, matches the API spec |
| Live (`live/useLiveBuses.ts`) | Auth message first (no token in URL), 25 s ping, jittered backoff, REST poll fallback, refetch on `visibilitychange`; message types `bus_position/bus_status/trip_started/trip_ended` match `server/app/live/messages.py` | Good. Missing: refetch snapshot on every reconnect, `online`/`pageshow` triggers |
| Student map | Maps + stop pins + bus pins + stale colour, no route polyline, no ETA card, no pickup, no first/last stop | Thin |
| Student info | Routes list + per-stop ETA + announcements | Works, not the V1.3 student experience |
| Auth | **Password login only** (`/auth/login`) | **Blocker:** students sign in with Google (`/auth/google`); no registration, no photo, no bus card, no consents |
| Driver page | Browser `watchPosition` + `wakeLock` posting fixes | **Violates the plan boundary** (drivers are Android-only; background GPS is unreliable) |
| Admin page | Generic CRUD with raw UUID text fields (`Route ID`, `Bus ID`) | Not usable; none of V1.3 (approvals, seats, deregistrations, route editor, reports replay) |
| PWA | No manifest, no service worker, no icons, no install/iOS guide, no update flow | Missing entirely |
| Tests / CI | No test runner, not in `.github/workflows/ci.yml`, no hosting config | Missing |
| Hygiene | `tsconfig.tsbuildinfo` committed on `origin/frontend`; `README` says "verify shapes against server-contract.md" | Clean up |

**Not verified by me:** `npm ci` hit a network reset in this session, so I could not run `tsc`/`vite build`. Task 1 does that first.

**Branch note:** `origin/frontend` only adds `tsbuildinfo` + a copy of the plan on top of what is already on `main`; the 288-file diff is because that branch is far behind `main`. Do **not** merge it. The plan docs you want are on `plan/web-pwa-cross-platform`.

**How far from the plan:** The plan (`docs/plans/web-pwa-cross-platform-plan.md`, branch `plan/web-pwa-cross-platform`) assumed **Flutter web**; the teammates built **React**. That is the single biggest divergence. Everything else (CORS allow-list, push table, install flow, hosting, student UI) is unbuilt in either stack. Roughly: shared transport/auth ≈ 70 % reusable, student product ≈ 15 %, PWA shell 0 %, admin ≈ 5 %, server browser edge ≈ 30 % (basic CORS exists, no allow-list/WS Origin/client-version).

**Server facts used below (verified in repo):** CORS is `allow_origins=config.cors_origins` with `allow_credentials=True`, `allow_headers=["*"]` (`server/app/main.py:78`); `cors_origins` default `["http://localhost:5173"]` (`config.py:50`); WS auth handshake in `server/app/live/ws.py:95-110`; existing student endpoints `GET/PUT /me/registration`, `PUT /me/registration/photo`, `GET /me/bus`, `/me/eta`, `/me/bus-card`, `/me/pickup`, `/me/deregistration-request`, `PUT /consents`, `PUT /push-token`; latest migration `0012`.

---

## File Structure

```
frontend/
  package.json                      MODIFY  add vitest, jsdom, @testing-library/react, vite-plugin-pwa
  vite.config.ts                    MODIFY  test env + PWA plugin
  public/icons/                     CREATE  192/512/maskable icons (design supplies; placeholder generated from logo)
  src/api/types.ts                  MODIFY  add registration/bus-card/eta types
  src/api/endpoints.ts              MODIFY  add missing paths (photo, consents, bus, eta, bus-card)
  src/auth/GoogleSignIn.tsx         CREATE  Google Identity Services button -> /auth/google
  src/auth/authStore.ts             MODIFY  loginWithGoogle()
  src/features/student/Register.tsx CREATE  registration form + photo upload + consent gate
  src/features/student/Home.tsx     CREATE  my bus, ETA, first/last stop, live map entry
  src/features/student/BusCard.tsx  CREATE  QR bus card
  src/features/driver/DriverPage.tsx MODIFY replace GPS code with "Android app required"
  src/pwa/InstallGuide.tsx          CREATE  iOS Add-to-Home-Screen + Android install prompt
  src/pwa/UpdatePrompt.tsx          CREATE  "new version" banner
  src/live/useLiveBuses.ts          MODIFY  refetch on reconnect, online, pageshow
  src/**/*.test.ts(x)               CREATE  colocated tests
server/app/config.py                MODIFY  cors_origins validation, web_origin_strict
server/app/main.py                  MODIFY  explicit headers, client-version gate
server/app/live/ws.py               MODIFY  Origin check
server/tests/test_web_edge.py       CREATE
supabase/migrations/0013_web_push.sql CREATE (Phase W5, deferred)
firebase.json, .firebaserc          CREATE  hosting + SPA rewrite + headers
.github/workflows/ci.yml            MODIFY  add web job
docs/v1/decisions.md                MODIFY  ADR: web delivery
```

---

### Task 0: Decision — React `frontend/` (DECIDED 2026-11-11, option A)

**Status: decided by the user. Implementation not started; this document is the saved, final plan.** The comparison below is kept for the record.

Accepted trade-offs: two codebases (models, rules and design tokens are duplicated in TypeScript and kept in sync by hand), V1.3 Flutter widgets are rebuilt in React, a second test suite and CI job. Revisit if the admin console moves to web (a Flutter-web admin-only build is the fallback).

| | **A. Adopt React `frontend/` (recommended)** | **B. Flutter web per the plan docs** |
|---|---|---|
| Already built | Transport, auth, live socket, basic map | Nothing for web; `bootstrap.dart`, push, storage, firebase options all need conditional imports |
| iPhone load / feel | Small bundle, fast first paint, native scrolling | Multi-MB CanvasKit/Wasm download, canvas text, weaker accessibility |
| Code reuse | Duplicates models/tokens in TS (two codebases) | One Dart codebase, shared models and V1.3 widgets |
| Teammates | Already on it (Peera) | They would have to switch stacks |
| Risk | Design drift vs the Pencil V1.3 UI | Regression risk to the working Android app |

Recommendation: **A**, because the web client is student-only and read-mostly, and the plan's own "boundary" work for B (guarding Firebase, foreground-task, sqflite, secure storage) is exactly the risk to a working Android app.

- [x] **Step 1: Decision recorded:** A (React). The Flutter-web docs in `docs/plans/web-pwa/` (branch `plan/web-pwa-cross-platform`) are superseded for the web client; reuse only their server, push, privacy and edge-case guidance.
- [ ] **Step 2: Record it.** Append to `docs/v1/decisions.md`:

```markdown
## ADR-11: Web delivery is a student PWA built in React/Vite (frontend/)
Status: accepted 2026-11-11. iOS students use an installable PWA (no native iOS, no Apple account).
Drivers stay Android-only; admins use desktop web later. Supersedes the "no web dashboard" non-goal
for students only. Browser location is foreground-only; pickup alerts stay server-side.
```

- [ ] **Step 3: Commit**

```bash
git commit -m "docs(v1): ADR-11 student web PWA in React" -- docs/v1/decisions.md
```

---

### Task 1: Baseline build, test runner, hygiene

**Files:** Modify `frontend/package.json`, `frontend/vite.config.ts`, `frontend/.gitignore`; Create `frontend/src/lib.test.ts`

- [ ] **Step 1: Verify the baseline builds**

Run: `cd frontend && npm ci && npx tsc --noEmit && npx vite build`
Expected: PASS. If it fails, fix the type errors first and commit separately (`fix(web): ...`). Record the result.

- [ ] **Step 2: Add vitest (never bare `vitest`; it watches)**

Run: `cd frontend && npm i -D vitest jsdom @testing-library/react @testing-library/jest-dom`

In `package.json` scripts add `"test": "vitest run"`. In `vite.config.ts` add `test: { environment: "jsdom", globals: true }` (import `defineConfig` from `vitest/config`).

- [ ] **Step 3: Write a first test against existing code**

Read `src/lib.ts` (9 lines: `ago`, `isStale`, `kmh`, `localTime`) and test `isStale`:

```ts
import { isStale } from "./lib";
import { config } from "./config";

test("isStale is true past the configured threshold", () => {
  const old = new Date(Date.now() - config.staleBusAfterMs - 1000).toISOString();
  expect(isStale(old)).toBe(true);
  expect(isStale(new Date().toISOString())).toBe(false);
});
```

- [ ] **Step 4: Run** `cd frontend && npm test` — Expected: PASS.
- [ ] **Step 5: Ignore build artefacts**: add `*.tsbuildinfo` and `dist/` to `frontend/.gitignore`.
- [ ] **Step 6: Commit**

```bash
git add frontend/package.json frontend/package-lock.json frontend/vite.config.ts frontend/.gitignore frontend/src/lib.test.ts
git commit -m "test(web): add vitest runner and baseline test"
```

---

### Task 2: Drivers can't track in the browser

The plan boundary says trip tracking is Android-only. Remove the GPS code instead of shipping a worse tracker.

**Files:** Modify `frontend/src/features/driver/DriverPage.tsx`; Create `frontend/src/features/driver/DriverPage.test.tsx`

- [ ] **Step 1: Failing test**

```tsx
import { render, screen } from "@testing-library/react";
import DriverPage from "./DriverPage";

test("driver web page never offers Start trip", () => {
  render(<DriverPage />);
  expect(screen.getByText(/requires the CTMS Android app/i)).toBeTruthy();
  expect(screen.queryByRole("button", { name: /start trip/i })).toBeNull();
});
```

- [ ] **Step 2:** `npm test` — Expected: FAIL (page renders the start form).
- [ ] **Step 3: Replace the file**

```tsx
export default function DriverPage() {
  return (
    <div className="page">
      <h2>Trip tracking</h2>
      <p className="banner">Trip tracking requires the CTMS Android app. Browsers cannot send GPS reliably in the background.</p>
    </div>
  );
}
```

- [ ] **Step 4:** `npm test` — Expected: PASS.
- [ ] **Step 5: Commit**

```bash
git commit -m "fix(web): drivers use the Android app; remove browser GPS tracking" -- frontend/src/features/driver
```

---

### Task 3: Server browser edge (CORS allow-list, WebSocket Origin)

`allow_headers=["*"]` with `allow_credentials=True` and any configured origin is looser than needed (the refresh token is in the body, so credentials are not needed). The WebSocket has no Origin check.

**Files:** Modify `server/app/config.py`, `server/app/main.py`, `server/app/live/ws.py`; Create `server/tests/test_web_edge.py`

- [ ] **Step 1: Failing tests** (`server/tests/test_web_edge.py`)

```python
from app.live.ws import origin_allowed
from fastapi.testclient import TestClient
from app.main import create_app
from tests.conftest import make_config


def test_origin_allowed_matches_exact_list_only():
    allowed = ["https://app.example.edu"]
    assert origin_allowed("https://app.example.edu", allowed)
    assert not origin_allowed("https://evil.example", allowed)
    assert origin_allowed(None, allowed)  # native clients send no Origin


def test_preflight_allows_listed_origin_only():
    app = create_app(make_config(cors_origins=["https://app.example.edu"]))
    with TestClient(app) as c:
        ok = c.options("/api/v1/me", headers={"Origin": "https://app.example.edu",
                       "Access-Control-Request-Method": "GET",
                       "Access-Control-Request-Headers": "authorization"})
        bad = c.options("/api/v1/me", headers={"Origin": "https://evil.example",
                        "Access-Control-Request-Method": "GET"})
    assert ok.headers.get("access-control-allow-origin") == "https://app.example.edu"
    assert "access-control-allow-origin" not in bad.headers
```

(If `make_config` does not take `cors_origins`, check `tests/conftest.py::make_config` and pass it the same way other settings are overridden.)

- [ ] **Step 2:** `cd server && uv run pytest tests/test_web_edge.py -v` — Expected: FAIL (`origin_allowed` undefined).
- [ ] **Step 3: Implement.** In `ws.py` add:

```python
def origin_allowed(origin: str | None, allowed: list[str]) -> bool:
    """Browsers always send Origin; native clients send none. Reject browser origins not in the allow-list."""
    return origin is None or origin in allowed
```

Call it at the top of `live_ws` before `ws.accept()` using `ws.headers.get("origin")` and `app.state.config.cors_origins`; on failure `await ws.close(code=1008)` and return. In `main.py` change CORS to `allow_credentials=False` and `allow_headers=["Authorization", "Content-Type", "X-Client-Version"]`.
- [ ] **Step 4:** `uv run pytest tests/test_web_edge.py tests/test_ws_live.py -v` — Expected: PASS (existing WS tests send no Origin, so they stay green).
- [ ] **Step 5: Commit**

```bash
git commit -m "feat(server): explicit CORS headers and WebSocket Origin check" -- server/app/config.py server/app/main.py server/app/live/ws.py server/tests/test_web_edge.py
```

---

### Task 4: Student Google sign-in

Students cannot get in today. The server verifies a Google ID token at `POST /auth/google` and creates the student on first sign-in.

**Files:** Create `frontend/src/auth/GoogleSignIn.tsx`; Modify `frontend/src/auth/authStore.ts`, `frontend/src/auth/LoginPage.tsx`, `frontend/src/config.ts`, `frontend/.env.example`, `frontend/index.html`
**Prerequisite (user):** add the web origin(s) as *Authorized JavaScript origins* on the web OAuth client and put that client id in `VITE_GOOGLE_CLIENT_ID`; the id must be in the server's `google_oauth_client_ids`.

- [ ] **Step 1: Failing test** for the store action (`authStore.test.ts`): mock `fetch` to return `{access_token, refresh_token, user:{role:"student",...}}` for `/auth/google`; call `useAuth.getState().loginWithGoogle("idtoken")`; assert the request body is `{"id_token":"idtoken"}` and `user.role === "student"`. (Confirm the exact body field name in `server/app/modules/auth/router.py:44`.)
- [ ] **Step 2:** `npm test` — Expected: FAIL (`loginWithGoogle` missing).
- [ ] **Step 3: Implement**

```ts
// authStore.ts
async loginWithGoogle(idToken) {
  const r = await post<LoginResponse>(paths.googleLogin, { id_token: idToken });
  session.set(r); set({ user: r.user, notice: null });
},
```

```tsx
// GoogleSignIn.tsx
import { useEffect, useRef } from "react";
import { config } from "../config";
declare const google: any;
export default function GoogleSignIn({ onToken }: { onToken(t: string): void }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (typeof google === "undefined" || !ref.current) return;
    google.accounts.id.initialize({ client_id: config.googleClientId, callback: (r: { credential: string }) => onToken(r.credential) });
    google.accounts.id.renderButton(ref.current, { theme: "outline", size: "large" });
  }, [onToken]);
  return <div ref={ref} />;
}
```

Add `<script src="https://accounts.google.com/gsi/client" async defer></script>` to `index.html`, `googleClientId: import.meta.env.VITE_GOOGLE_CLIENT_ID ?? ""` to `config.ts`, and render the button above the password form in `LoginPage` (password form stays for drivers/admins).
- [ ] **Step 4:** `npm test` — Expected: PASS.
- [ ] **Step 5: Commit**

```bash
git commit -m "feat(web): student Google sign-in" -- frontend/src/auth frontend/src/config.ts frontend/index.html frontend/.env.example
```

---

### Task 5: Registration, consents, photo (gates the student app)

**Files:** Create `frontend/src/features/student/Register.tsx` + test; Modify `api/types.ts`, `api/endpoints.ts`, `App.tsx`

Contract (verify field names against `docs/v1/server-contract.md` and `server/app/modules/students/` before coding): `GET/PUT /me/registration` (route, enrollment_no, home_address, status pending/approved/rejected), `PUT /consents`, `PUT /me/registration/photo` with **raw image bytes** and `Content-Type: image/jpeg`.

- [ ] **Step 1: Failing test:** with registration `status: "pending"` the app shows the pending screen and does **not** render the live map; with no registration it shows the form.
- [ ] **Step 2:** Run — Expected: FAIL.
- [ ] **Step 3: Implement** the gate component `RequireApproved` (fetch `/me/registration`; `none` → `<Register/>`, `pending/rejected` → status screen, `approved` → `<Outlet/>`). Photo: `<input type="file" accept="image/*" capture="user">`, downscale to ≤ 600 px JPEG via canvas, upload with `fetch(..., {method:"PUT", body: blob, headers:{Authorization, "Content-Type":"image/jpeg"}})` (the shared `api()` always sets JSON content type when a body exists, so add an optional `raw` path to `api/client.ts` that skips it and cover it with a test).
- [ ] **Step 4:** Run — Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): student registration, consents and photo gate`

---

### Task 6: Student home (my bus, ETA, first/last stop, bus card)

**Files:** Create `student/Home.tsx`, `student/BusCard.tsx` + tests; Modify `Layout.tsx` (bottom nav on phones), `App.tsx`, `MapPage.tsx` (route polyline, selected-stop highlight)

- [ ] **Step 1: Failing tests:** `Home` shows "No bus running" with route stops and next departure when `/me/bus` returns no active trip; shows ETA seconds as minutes when `/me/eta` returns one; stale bus shows "Last seen <time>", never "Live".
- [ ] **Step 2:** Run — Expected: FAIL.
- [ ] **Step 3: Implement** with endpoints `/me/bus`, `/me/eta`, `/me/bus-card` (render QR with `qrcode` npm package). Keep the freshness rule from the plan: no colour-only status (icon + text + time).
- [ ] **Step 4:** Run — Expected: PASS.
- [ ] **Step 5: Commit** `feat(web): student home, ETA and bus card`

---

### Task 7: Live socket hardening

**Files:** Modify `frontend/src/live/useLiveBuses.ts`; Create `useLiveBuses.test.ts`

- [ ] **Step 1: Failing test** (fake `WebSocket`, fake timers): after a socket reconnects, `GET /buses/live` is called **before** the next `bus_position` is applied; and `window` `online` and `pageshow` events trigger a snapshot + reconnect.
- [ ] **Step 2:** Run — Expected: FAIL (snapshot only runs on mount/visibility).
- [ ] **Step 3: Implement:** call `void snapshot()` inside `ws.onopen`; add `window.addEventListener("online"|"pageshow", vis)` and remove them in cleanup; stop reconnecting while `document.hidden`.
- [ ] **Step 4:** Run — Expected: PASS.
- [ ] **Step 5: Commit** `fix(web): resync live state on reconnect, online and pageshow`

---

### Task 8: PWA shell (manifest, service worker, install guide, update flow)

**Files:** Modify `vite.config.ts`; Create `public/icons/*`, `src/pwa/InstallGuide.tsx`, `src/pwa/UpdatePrompt.tsx`, tests

Rules from the plan: **no API response, token or location in Cache Storage**; service worker caches only the static shell.

- [ ] **Step 1: Failing test:** `InstallGuide` on an iOS user agent (not standalone) shows the Share → Add to Home Screen steps; hidden when `navigator.standalone` or `display-mode: standalone`.
- [ ] **Step 2:** Run — Expected: FAIL.
- [ ] **Step 3: Implement.** `npm i -D vite-plugin-pwa`; config: `registerType: "prompt"`, manifest (`name`, `short_name: "CTMS"`, `display: "standalone"`, `start_url: "/"`, `theme_color: "#2F5D50"`, 192/512/maskable icons), `workbox: { navigateFallback: "/index.html", runtimeCaching: [] }` (empty on purpose: **nothing** from `/api` is cached). `UpdatePrompt` uses `useRegisterSW` to show "New version available — Reload".
- [ ] **Step 4:** `npm test && npm run build` — Expected: PASS; `dist/manifest.webmanifest` and `dist/sw.js` exist; grep `dist/sw.js` for `api/v1` — Expected: no match.
- [ ] **Step 5: Commit** `feat(web): installable PWA shell with iOS install guide and update prompt`

---

### Task 9: Hosting, environments and CI

**Files:** Create `firebase.json`, `.firebaserc`; Modify `.github/workflows/ci.yml`, `frontend/.env.example`

- [ ] **Step 1: `firebase.json`**: `public: "frontend/dist"`, SPA rewrite `** → /index.html`, `Cache-Control: no-cache` for `index.html` and `sw.js`, `immutable` for `/assets/**`.
- [ ] **Step 2: CI job** `web`: `npm ci && npm run lint && npm test && npm run build` in `frontend/`.
- [ ] **Step 3:** Push a branch; Expected: `web` job green.
- [ ] **Step 4:** Set the server `CORS_ORIGINS` env on Render to the hosted origin(s) (staging and prod separately).
- [ ] **Step 5: Commit** `ci(web): build, test and Firebase Hosting config`

User-side prerequisites for this task: domain/hostnames, Firebase web app, a **browser** Maps key restricted by HTTP referrer (separate from the Android key), the web OAuth origin from Task 4.

---

### Task 10: Real-iPhone QA (manual, blocking for launch)

- [ ] On an iPhone (iOS 16.4+), Safari → Add to Home Screen, then verify: Google sign-in, registration photo from camera and gallery, map renders, live bus moves, stale → "Last seen", airplane-mode banner and recovery, updating the app shows the update prompt, no driver tracking UI anywhere.
- [ ] Record results in `docs/v1/test-matrix.md`.

---

## Deferred phases (separate plans, not required for the student launch)

- **W5 Web push:** migration `0013_web_push.sql` (separate table; do **not** reuse the FCM token column), subscribe/unsubscribe endpoints, VAPID keys, push on iOS only after install + user gesture, no location or tokens in payloads.
- **Admin web:** replace raw-UUID CRUD with the V1.3 console (approvals with seats remaining, deregistrations, route editor, trip replay/CSV, settings). Desktop-first, deep-linkable.
- **Design pass:** reconcile with `docs/design/README.md` and the Pencil V1.3 tokens (the plan docs predate V1.3).

## Self-review

- **Spec coverage:** student-only PWA (T4–T8), drivers excluded (T2), server CORS/WS-Origin (T3), install/update flow and iOS guide (T8), hosting + staging/prod separation (T9), real-iPhone QA (T10), ADR (T0). Push and admin are explicitly deferred per the memory note.
- **Execution order:** T0 → T1 → T2 → T3 (server, can run in parallel with T2) → T4 → T5 → T6 → T7 → T8 → T9 → T10. Max 2 agents at once; commit with a pathspec, author Technolity only, no co-author lines.
- **Open items I could not verify offline:** the build baseline (T1), the exact `/auth/google` body field and registration field names (flagged in T4/T5 to confirm against the router/contract), and whether `make_config` accepts `cors_origins` (T3).
