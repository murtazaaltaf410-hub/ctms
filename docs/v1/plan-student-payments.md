# Plan: student monthly transport fees (Razorpay)

Status: PLAN, nothing implemented yet. Written 2026-12-06. Every phase is self-contained, so each one can run in a fresh session. Read Phase 0 first in every session.

## Decisions (made by the user on 2026-12-06)

| Topic | Decision |
|---|---|
| Gateway | **Razorpay** Standard Checkout (UPI, cards, netbanking). Payments are made from the Flutter app (Android) and the student PWA only. |
| Amount | **Per route**: `routes.monthly_fee_paise`. If it is null, the route has no fee and payment isn't required. |
| Unpaid | **Grace period**. Each month is due on `fee_due_day` (default 1). After `fee_grace_days` (default 10), the bus card and the driver's bus verification show **FEE DUE** in red, and push reminders go out. Live tracking is **not** blocked. |
| Offline | An admin can mark a month **paid in cash** (receipt number required) or **waived** (note required). Every change is audited. |
| Who pays | Only students whose registration status is `approved`. Dues start in the month of approval. |

## Design summary (the orchestrator's synthesis; later phases implement exactly this)

- **Period** = calendar month, stored as a `date` set to the 1st of the month (e.g. `2026-12-01`). The UI labels it "Dec 2026".
- **Dues are rows, not computed values.**
  - `fee_dues` has one row per student per period: `unique(student_id, period)`.
  - Rows are created when a student is approved (for the approval month) and by a daily job (current month for every approved student whose route has a fee). Creation is idempotent: `on conflict do nothing`.
  - The amount is a **snapshot** of the route fee when the row is created, so later fee changes don't rewrite history.
- **Status of a due**: `due` | `paid` | `waived`. `paid_via` is `razorpay` | `cash`. `waived` uses `note`.
- **Card fee status** (derived, never stored) for the bus card and bus verification:
  - `no_fee`: the route has no fee.
  - `paid`: no unpaid dues.
  - `due`: the oldest unpaid due is still inside its grace period.
  - `overdue`: some unpaid due is past `period + (fee_due_day-1) days + fee_grace_days`. For the approval month, the grace period runs from `approved_at` instead.
- **Paying**:
  1. The student picks months: every unpaid month is preselected and the oldest unpaid month is mandatory. Paying ahead (the next month) is allowed only up to `fee_max_months_ahead` (default 1).
  2. The server calls Razorpay `POST /v1/orders` and stores a `payment_orders` row.
  3. The client opens checkout.
  4. The client posts `razorpay_payment_id` and `razorpay_signature` to `/verify`.
  5. The server checks the HMAC against **its own** stored order id and marks the dues paid in one transaction.
  6. The webhook (`order.paid` / `payment.captured`) and a reconcile job are backups for the client callback. Whichever arrives first wins, and the rest are no-ops.
- **Double payment** (cash recorded while an online order is in flight): the online payment still records against the order, the due keeps its first `paid_via`, and the order gets `needs_refund = true` so the admin list can flag it. Admins refund from the Razorpay dashboard. In-app refunds are out of scope.
- **Feature flag**: the `payments_enabled` setting (default `false`). When it is false, the endpoints return 404 `NOT_FOUND`, the UI hides fees, and the card status is `no_fee`. This lets the code ship before the Razorpay account is approved.

## Amendment A (2026-12-06): bus in-charge card scanning

**Role decision:** a bus in-charge uses the **existing `driver` role**. No new role is added; the schema keeps `student|driver|admin` (`0001_schema.sql:64`). An in-charge is a driver-role user created through the existing admin driver flow, and may or may not be assigned to a bus. **Scanning never requires a bus assignment.** Admins can scan too.

**Server (built in Phase 3, because it needs `card_fee_status`):**
- **Leave the public `GET /bus-card/verify` unchanged.** Its minimal response is a deliberate privacy choice (see its docstring).
- **New `POST /api/v1/staff/bus-card/scan {token}`**: role driver or admin, loaded from the DB. Rate limit `bus_scan` per user (config `rate_bus_scan_per_user` 60 / 60 s). It works for both the on-screen card and a **printed** QR, because both carry the same signed token. The response is `result` plus details:
  - `fake`: the signature fails or the token is malformed. No details.
  - `not_registered`: the token is authentic, but the student no longer exists or the status ≠ `approved`. Return `registration_status` (`pending|rejected|deregistered`) and name.
  - `expired`: authentic and approved, but today > `until`.
  - `valid`
  - For any authentic token, return:
    - `student_id`, `name`, `enrollment_no`, `department`, `route_name`, `bus_label`, `has_photo`
    - `bus_match`: true/false when the scanner is assigned a bus (`buses.driver_id = scanner`), null otherwise
    - `fee_status` (`no_fee|paid|due|overdue`; always `no_fee` when payments are disabled)
    - `unpaid_since`: the oldest unpaid period
    - `overdue_since`: the first overdue day (day after grace ends)
    - `months_unpaid` and `outstanding_paise`
- **`public.card_scans`** (in migration 0015): `id`, `scanned_by`, `student_id` (nullable for fake cards), `result`, `bus_id` (the scanner's bus or null), `fee_status`, `scanned_at`. It works as a boarding log, and the admin can list it with `GET /admin/card-scans?student_id=&bus_id=&from=` (cursor). Retention keeps 180 days; add it to `jobs/retention.py` with config `card_scan_retention_days`.
- **Photo access:** extend the `GET /students/{id}/photo` permission check (`students/router.py:120-135`, today it allows the student, an admin, or the driver of the student's bus or pickup) to also allow a driver who has a `card_scans` row for that student within `card_scan_photo_window_s` (600). This lets the in-charge match the face.

**Flutter (built in Phase 4):**
- Add a driver home action **"Scan card"**, which opens a camera QR scanner. The package (likely `mobile_scanner`) must first be looked up in Context7 and added to `allowed-apis.md`.
- The result screen is a big coloured verdict:
  - green VALID / amber FEE DUE / red FEE OVERDUE since <date> (N months, ₹X)
  - red FAKE CARD / red NOT REGISTERED (status) / grey EXPIRED
  - It also shows the photo, name, enrollment number, route, bus, and a "wrong bus" warning when `bus_match` is false.
- A "Scan next" button supports quick boarding.
- An admin can open the scan log from the student detail.

**Scanner package (Context7 `/juliansteenbakker/mobile_scanner`, looked up 2026-12-06):**
- Use `mobile_scanner` **7.x** (7.5.0 latest). Plugin `minSdk` is 23, and the app already uses 23. Keep the **bundled** ML Kit model (+3–10 MB, works offline). Do NOT set `useUnbundled`. The plugin manifest merges the CAMERA permission, and `start()` requests it at runtime; don't add `permission_handler`.
- **API**:
  - `MobileScannerController(formats: const [BarcodeFormat.qrCode], detectionSpeed: DetectionSpeed.noDuplicates, facing: CameraFacing.back)`
  - `MobileScanner(controller:, onDetect: (BarcodeCapture c) => c.barcodes.firstOrNull?.rawValue, errorBuilder: (context, MobileScannerException e) => …)`. On denial, `e.errorCode == MobileScannerErrorCode.permissionDenied`; offer `Geolocator.openAppSettings()`.
  - One-shot scanning: a `_handled` guard plus `await controller.stop()` before the API call, then `controller.start()` to scan the next card.
  - `useAppLifecycleState` defaults to true; don't add your own lifecycle observer.
- **Tests:** put the scanner behind a Riverpod `scanCodeSourceProvider` (a builder taking `onCode`). Tests override it with a fake button that emits a code. There is no platform channel in `flutter test`, so never build a real controller in tests.
- **Anti-patterns:** these are ≤v6 APIs and must not be used: `errorBuilder(ctx, err, child)`, `placeholderBuilder(ctx, child)`, `overlay:`, `onPermissionSet`, `onScannerStarted`, `cameraFacingOverride`, the ValueNotifier getters. Also never call `start()` before the widget attaches, and never use two controllers.
- The draft `allowed-apis.md` entry goes under `## App (Flutter, Dart)`. The Phase 4 agent writes it, using the API list above.

**Limitation (tell the user):** the card signature key is server-only, so scanning needs connectivity. There is no offline verification. A scan without network shows "No connection, cannot verify".

## Phase 0: documentation discovery (DONE, consolidated here)

### Allowed APIs: Razorpay (cited; add these to `docs/v1/allowed-apis.md` in Phase 1)

- **Create order**:
  - `POST https://api.razorpay.com/v1/orders` with Basic auth `key_id:key_secret` (https://razorpay.com/docs/api/orders/create/).
  - Body: `amount` int paise (≥100), `currency:"INR"`, `receipt` (≤40 ASCII chars, use `payment_orders.id` without dashes or a short form), `notes` (≤15 pairs, ≤256 chars each).
  - Response: `id` (`order_…`), `status` `created|attempted|paid`, `amount_paid`, `amount_due`.
  - **There is no idempotency header on orders.**
- **Checkout signature**: `hmac_sha256(order_id + "|" + razorpay_payment_id, key_secret).hexdigest()`, compared with `hmac.compare_digest` (standard integration steps page; Context7 `/razorpay/razorpay-python` `utility.py`).
- **Webhook**:
  - Header `X-Razorpay-Signature`: HMAC-SHA256 over the **raw body** (`await request.body()`) with the **webhook secret**, which is not the `key_secret`.
  - Dedupe on header `x-razorpay-event-id`. Events can be duplicated and arrive out of order. Razorpay retries until it gets a 2xx, for up to 24 h, then disables the webhook.
  - Events: `order.paid` (`payload.order.entity` + `payload.payment.entity`), `payment.captured`, `payment.failed` (`payload.payment.entity.{id,order_id,amount,status,method,notes}`), and `refund.processed` (`payload.refund.entity.payment_id`).
- **Reconcile**: `GET /v1/orders/{id}/payments` returns `items[]` with `status` `created|authorized|captured|refunded|failed`.
- **Auto-capture**: captured by default (https://razorpay.com/docs/payments/payments/capture-settings/). Treat `captured` (or order `paid`) as success, never `authorized`.
- **Flutter**:
  - `razorpay_flutter: ^1.4.7` (Android/iOS only, **not web**).
  - Usage: `Razorpay()`, `.on(Razorpay.EVENT_PAYMENT_SUCCESS|EVENT_PAYMENT_ERROR|EVENT_EXTERNAL_WALLET, cb)`, `.open({key, amount, order_id, name, description, prefill:{contact,email}, theme:{color}})`, and `.clear()` in dispose.
  - Callback types: `PaymentSuccessResponse{paymentId, orderId?, signature?}` and `PaymentFailureResponse{code, message}`.
  - ProGuard rules: `-keepattributes *Annotation*`, `-dontwarn com.razorpay.**`, `-keep class com.razorpay.** {*;}`, `-optimizations !method/inlining/`, `-keepclasseswithmembers class * { public void onPayment*(...); }`.
- **Web**:
  - Script `https://checkout.razorpay.com/v1/checkout.js`, used as `new Razorpay({key, amount, currency, name, description, order_id, handler, prefill, notes, theme, modal:{ondismiss}})`.
  - Then `rzp.on('payment.failed', r => r.error.{code,description,reason,metadata.order_id})` and `rzp.open()`.
- **Test mode**: `rzp_test_…` keys; UPI `success@razorpay` / `failure@razorpay`; card `4100 2800 0000 1007`, any CVV and any future expiry. The webhook test OTP is `754081`. Razorpay refuses localhost/ngrok webhook URLs, so test webhooks against the Render staging URL.
- **Play policy**: payments for physical services, including transportation, are exempt from Google Play Billing (https://support.google.com/googleplay/android-developer/answer/9858738).

### Anti-patterns (must never appear)

- Verifying the webhook against re-serialized JSON. Use the raw bytes only.
- Using `key_secret` for webhooks, or the webhook secret for checkout.
- Trusting a client-sent `order_id` or `amount`. Always load the order from the DB by our id.
- Marking dues paid on a client success callback without verifying the HMAC.
- Comparing signatures with `==`.
- Using `razorpay_flutter` in Flutter web. The PWA uses checkout.js.
- The `razorpay` Python SDK. It is sync. Use `httpx.AsyncClient` like `app/integrations/places_api.py`.
- Storing money as float. Use **integer paise** everywhere, and format only in the UI.
- Sending `key_secret` or the webhook secret to any client. Only `key_id` is public.

### Codebase patterns to copy (from the discovery report)

| Need | Copy from |
|---|---|
| Registration statuses and approval | `server/app/modules/students/admin.py:176-231` (`_assign`, `for update` locks, `write_audit`), `:234` approve |
| Approved-only gate | `server/app/modules/students/service.py:47` `approved_route_id`, `:55` `student_scope`, `:68` `ApprovedStudent` |
| Admin cursor lists | `server/app/modules/admin/common.py:17-43` (`AdminUser`, `Cursor`, `Limit`, `page_limit`, `paginate`), example `students/admin.py:99-125` |
| Errors | `server/app/errors.py:22` `AppError`, codes list, `ERROR_CLASSES` tuple `:117-121` |
| Rate limits | `server/app/ratelimit.py:79` `rate_limit(bucket, per=, limit_key=)`, used at `buscard/router.py:78`, config pair at `config.py:165-166` |
| Config, secrets, settings table | `server/app/config.py:24` Settings, `_fail_fast` `:213-229`, `settings_store.py`, admin settings `modules/settings/router.py:29` `KEYS` |
| External client and fake | `server/app/integrations/places_api.py` (Protocol `:52`, client `:73`, `Fake…` `:108`, `build_…` `:123`, `get_…` `:128` lazy `app.state`), test injection `tests/test_route_search.py:44` |
| Jobs | `server/app/jobs/__init__.py:45` `register_job(name, tick, *, interval_s)`; import the module from a router module (`:14`); example `jobs/stop_alerts.py` |
| Push to one student | `get_push(app).submit(PushJob(title=, body=, data=, tag=, user_ids=(id,)))` from `push/dispatcher.py:46`; example `pickups/decisions.py:72` |
| Bus card | `server/app/modules/buscard/router.py:31,58` (SQL filters `sp.status='approved'`), verify endpoint at `:78` |
| Migrations | SQL `supabase/migrations/0014_route_guide_polyline.sql`; Alembic `server/migrations/versions/0014_route_guide_polyline.py` (`revision`, `down_revision`, `run_sql_file`); listed in `docker-compose.dev.yml:41`, `supabase/docker/04_test_db.sql:24`, `.github/workflows/ci.yml:68-69` (keep the trailing `\`); RLS pattern in `0002_rls.sql` |
| Flutter student | `features/student/student_repository.dart:49`, `student_providers.dart:9`, `profile/profile_tab.dart:75-85`, `profile/my_bus_card.dart`, `profile/bus_card_view.dart`, `student_home_screen.dart:124-160`, `router.dart` |
| Flutter admin | `features/admin/admin_repository.dart:105-136`, `student_detail_screen.dart:132`, `students_tab.dart`, `admin_home_screen.dart:47-101` (More tab), `reject_note_dialog.dart` (note dialog) |
| PWA | `frontend/src/App.tsx:28-39`, `api/client.ts:51-84`, `api/endpoints.ts`, `features/student/BusCard.tsx`, `Home.tsx:75`, `Register.tsx:89` `RequireApproved` |
| Docs | `docs/v1/decisions.md` (last is ADR-11 `:242`), `docs/v1/allowed-apis.md` sections |

---

## Phase 1: ADR, schema, config (server only, no endpoints yet)

**Implement**

1. **ADR-12** in `docs/v1/decisions.md`. Follow the ADR-11 format.
   - It records that payments are now in scope. This reverses the PRD's "Non-goals: Payments" (`docs/v1/prd.txt:28-33`); quote that line.
   - It also records: Razorpay, the per-route fee, grace + card status, cash/waiver, the feature flag, and the new error codes (below).
2. **Migration `supabase/migrations/0015_student_fees.sql`**. Make it additive and idempotent (`if not exists`, `on conflict do nothing`), like 0013/0014.
   - `alter table public.routes add column if not exists monthly_fee_paise integer check (monthly_fee_paise is null or monthly_fee_paise >= 100);`
   - `alter table public.student_profiles add column if not exists approved_at timestamptz;` Backfill it with `reviewed_at` where `status='approved'`. Grace for the first month needs the approval time. Check first whether `reviewed_at` already serves this purpose; if it does, skip the new column and use `reviewed_at`.
   - `public.payment_orders`:
     - `id uuid pk default gen_random_uuid()`
     - `student_id uuid not null references users on delete cascade`
     - `provider text not null default 'razorpay'`
     - `provider_order_id text unique`
     - `amount_paise int not null`
     - `currency text not null default 'INR'`
     - `status text not null check (status in ('created','paid','failed','expired'))`
     - `provider_payment_id text unique`
     - `needs_refund bool not null default false`
     - `created_at timestamptz default now()`, `paid_at timestamptz`
   - `public.fee_dues`:
     - `id uuid pk`
     - `student_id uuid not null references users on delete cascade`
     - `period date not null check (extract(day from period)=1)`
     - `route_id uuid references routes`
     - `amount_paise int not null`
     - `status text not null default 'due' check (status in ('due','paid','waived'))`
     - `paid_via text check (paid_via in ('razorpay','cash'))`
     - `order_id uuid references payment_orders`
     - `cash_receipt_no text`, `note text`, `recorded_by uuid references users`
     - `settled_at timestamptz`, `reminded_at timestamptz`, `reminder_stage smallint not null default 0`
     - `created_at`
     - `unique(student_id, period)`
     - Index `(status, period)`.
   - `public.payment_order_dues`: `order_id`, `due_id`, pk `(order_id, due_id)`. Links one order to several months.
   - `public.payment_events`: `event_id text pk`, `event text`, `payload jsonb`, `received_at timestamptz default now()`. Used for webhook dedupe.
   - `public.card_scans`: see Amendment A. Index `(student_id, scanned_at desc)` and `(scanned_at)`.
   - **Use a separate `approved_at` column.** Do not reuse `reviewed_at`, because it is also set on reject.
   - Enable RLS on all the new tables the way `0002_rls.sql` does. The server uses the service role, as it does today.
3. **Alembic** `server/migrations/versions/0015_student_fees.py`: `revision="0015"`, `down_revision="0014"`, `upgrade()` runs `run_sql_file("0015_student_fees.sql")`, forward-only.
4. **List 0015 in all three files**: `docker-compose.dev.yml` (`15_student_fees.sql`), `supabase/docker/04_test_db.sql`, and `.github/workflows/ci.yml` (add the `\` to the 0014 line).
5. **Config** (`server/app/config.py`). These are settings-table keys, so the field names must match the keys exactly:
   - `payments_enabled: bool = False`
   - `fee_due_day: int = 1` (1–28)
   - `fee_grace_days: int = 10`
   - `fee_max_months_ahead: int = 1`
   - `fee_reminder_lead_days: int = 3`
   - `fee_currency: str = "INR"`
   - `payment_order_ttl_s: int = 1800`
   - `fee_reconcile_interval_s: int = 300`
   - Rate limits `rate_fee_order_per_user` (5) + `_window_s` (60), and `rate_payment_webhook_per_ip` (120) + `_window_s` (60).
   - Secrets: `razorpay_key_id`, `razorpay_key_secret`, `razorpay_webhook_secret` (all `str | None`), plus `razorpay_api_base: str = "https://api.razorpay.com/v1"` and `razorpay_timeout_s: float = 10`.
   - In `_fail_fast`, require all three secrets in production **only when** `payments_enabled` is true. The DB setting can flip at runtime, so the order endpoint must also check the secrets and fail with 503.
   - Add the non-secret keys to the admin settings `KEYS` (`modules/settings/router.py:29`) so admins can edit fee_due_day, grace and the enabled flag.
6. **Errors** (`errors.py`, and add each to `ERROR_CLASSES`):
   - `AlreadyPaid`: 409 `ALREADY_PAID`.
   - `PaymentProviderError`: 503 `PAYMENT_UNAVAILABLE`. The upstream Razorpay call failed or isn't configured.
   - A bad signature uses the existing 400 `VALIDATION_ERROR`.
   - Document the two new codes in ADR-12 and `docs/v1/api-spec.txt` addenda, if an addenda section exists. Otherwise add them to ADR-12 only.
7. Add the Razorpay section to `docs/v1/allowed-apis.md` (content from Phase 0).
8. Add `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET` and `RAZORPAY_WEBHOOK_SECRET` (`sync: false`) to `render.yaml`. The user adds the empty placeholders to `server/.env.example` by hand, because agents can't edit `.env*`.

**Verify**
- `docker compose -f docker-compose.dev.yml up -d` on a fresh volume applies 0015 cleanly. Apply it twice; the second run is a no-op.
- `cd server && uv run pytest -q` stays green, including any migration and head tests.
- `uv run ruff check .`.
- Grep: the new migration is in all 4 places (3 lists plus the Alembic file).

**Anti-pattern guards**: no money floats; no `drop` or destructive statements; don't edit earlier migrations.

---

## Phase 2: Razorpay client, student fee endpoints, webhook

**Implement**

1. **`server/app/integrations/razorpay_api.py`**: copy the structure of `places_api.py`.
   - `PaymentProvider(Protocol)` with `create_order(amount_paise, currency, receipt, notes) -> ProviderOrder(id, status)` and `order_payments(order_id) -> list[ProviderPayment(id, status, amount)]`.
   - `RazorpayClient`: httpx `AsyncClient`, Basic auth. Map errors to `PaymentApiError(kind, message)`; never put the secret in a message.
   - Pure functions `verify_checkout_signature(order_id, payment_id, signature, key_secret) -> bool` and `verify_webhook_signature(raw: bytes, header_sig, webhook_secret) -> bool`, both using `hmac.compare_digest`.
   - `FakePaymentProvider`: records calls, has a `fail` switch, and lets tests script payments per order.
   - `build_payment_provider(config)` and `get_payment_provider(request)`: lazy `app.state.payment_provider`.
2. **New module `server/app/modules/fees/`**: `service.py`, `router.py`, `schemas.py`.
   - **service.py**:
     - `ensure_dues(con, student_id, upto_period)`: inserts missing `fee_dues` rows from `date_trunc('month', approved_at)` to `upto_period`. Amount is the route's `monthly_fee_paise`; skip if it's null; `on conflict do nothing`.
     - `card_fee_status(con, student_id, today, cfg) -> Literal['no_fee','paid','due','overdue']` (rules in the Design summary).
     - `settle_order(con, order_row, provider_payment_id, via)`, which is idempotent:
       - Lock the order `for update`.
       - If it is already `paid`, return.
       - Set it to `paid`, then lock and update each linked due **only where `status='due'`**.
       - If any linked due was already paid or waived, set `needs_refund=true`.
       - Write an audit row with action `fee.paid`.
   - **Student endpoints**. All are behind the approved gate (`approved_route_id`/`student_scope`) and return 404 when `payments_enabled` is false.
     - `GET /api/v1/me/fees` returns `{fee_status, currency, monthly_fee_paise, due_day, grace_days, dues:[{id, period, amount_paise, status, paid_via, settled_at, overdue}], payable_periods:[...]}`. It calls `ensure_dues` up to the current month first.
     - `POST /api/v1/me/fees/orders {periods:[date]}`:
       - Rate-limited `fee_order` per user.
       - Validate: periods are unique and are unpaid dues, or `≤ fee_max_months_ahead` future months (create those dues). They must include the oldest unpaid month. Otherwise 400 `VALIDATION_ERROR`.
       - Sum the amounts and insert a `payment_orders` row with status `created`.
       - Call `create_order(receipt=<short id>, notes={student_id, order_id, periods})` and store `provider_order_id`.
       - Return `{order_id (ours), provider:'razorpay', key_id, provider_order_id, amount_paise, currency, name:'University of Kashmir – Transport', description, prefill:{email, contact}}`.
       - If a `created` order for the exact same set of dues exists and is younger than `payment_order_ttl_s`, **reuse it** instead of creating another.
     - `POST /api/v1/me/fees/orders/{order_id}/verify {provider_payment_id, signature}`:
       - Load the order by our id and check it belongs to the caller.
       - Verify the HMAC against the **stored** `provider_order_id`. If it doesn't match, 400.
       - `settle_order(via='razorpay')`, then return the updated `GET /me/fees` body.
       - On an already-paid order, return 200 with the same body; it's idempotent.
     - `GET /api/v1/me/fees/receipts/{due_id}` returns JSON receipt data (student, enrollment number, route, period, amount, paid_via, provider payment id or cash receipt number, settled_at) for client-side rendering or printing. No PDF.
   - **Webhook** `POST /api/v1/payments/razorpay/webhook`:
     - No auth, rate limit per ip.
     - Read `raw = await request.body()` and verify `X-Razorpay-Signature`. Return **400 if it's invalid**.
     - `insert into payment_events … on conflict (event_id) do nothing`. If it's a duplicate, return 200.
     - `order.paid` / `payment.captured`: find the order by `payload.payment.entity.order_id`, run `settle_order(via='razorpay')`, and store `provider_payment_id`.
     - `payment.failed`: mark the order `failed` only if it is still `created`. The student can retry, and each retry creates or reuses an order.
     - `refund.processed`: audit plus a note only. Don't un-pay automatically. Add `needs_refund=false`, or flag it for admin review.
     - Always return 2xx for verified events we choose to ignore.
   - Mount the router under `/api/v1`. Mount the webhook outside the auth dependencies. Check how `main.py` includes routers.
3. **Approval hook**: in `students/admin.py` `_assign` (approve only, not reassign), set `approved_at = now()` if it is null, and call `ensure_dues` for the current month.
   - Reassigning to another route doesn't change existing dues. Future months use the new route's fee.
   - Reject and deregistration delete nothing (dues history stays). When status is no longer approved, the student simply stops accruing dues because `ensure_dues` is gated on `approved`.

**Verify**: new `server/tests/test_fees.py`, using `FakePaymentProvider` via `app.state.payment_provider`.
- Gating:
  - Flag off: 404.
  - Pending student: 403 `REGISTRATION_REQUIRED`.
  - Route without a fee: `no_fee` and an empty payable list.
- Order validation: the oldest unpaid month is required; too far ahead returns 400; reuse within the TTL.
- `verify`:
  - A good signature, computed in the test with the test secret, gives paid.
  - A bad signature gives 400.
  - Someone else's order gives 404.
  - Repeating it is idempotent.
- Webhook:
  - A bad signature gives 400.
  - The same event id twice is processed once.
  - `order.paid` before the client verifies settles it, and a later verify returns 200.
  - `payment.failed` marks the order failed.
- Double pay: a cash due plus an online settle gives `needs_refund`.
- Card status transitions with a frozen "today": `due` inside grace, then `overdue` after, and the approval-month grace runs from `approved_at`.
- Amount snapshot: changing the route fee doesn't alter existing dues.
- Run the full suite with `uv run pytest -q`, plus ruff.

**Anti-pattern guards**:
- Use `await request.body()` before any JSON parse in the webhook.
- The secret never appears in logs or responses (grep the test logs).
- No `==` on signatures (`grep -n "signature ==" server/app` must be empty).

---

## Phase 3: admin endpoints, jobs, bus card and verification

**Implement**

1. **Route fee**: `monthly_fee_paise` becomes optional in the admin route create/PATCH schemas and responses. Find them in `modules/routes`/`modules/admin`. Validate `null` or ≥100.
2. **Admin fees** (`modules/fees/admin.py`, prefix `/admin/fees`; copy `students/admin.py` list and `common.py`):
   - `GET /admin/fees?period=&status=&route_id=&cursor=&limit=` returns a cursor list of dues joined with the student name, enrollment number, route and bus.
   - `GET /admin/fees/summary?period=` returns, per route, `{expected_paise, collected_online_paise, collected_cash_paise, waived_paise, outstanding_paise, overdue_count}`, plus the count of orders with `needs_refund`.
   - `GET /admin/students/{id}/fees` returns that student's dues (it calls `ensure_dues` first).
   - `POST /admin/fees/{due_id}/cash {receipt_no, note?}` requires a `due` status, else 409 `ALREADY_PAID`. Audit action `fee.cash`.
   - `POST /admin/fees/{due_id}/waive {note}` requires a note. Audit action `fee.waive`.
   - `POST /admin/fees/{due_id}/reopen {note}` undoes cash or waived. **It refuses razorpay-paid dues**, because those are refunded in the dashboard. Audit action `fee.reopen`.
   - `GET /admin/payments?needs_refund=true` lists orders for refund follow-up. `POST /admin/payments/{id}/refund-done` clears the flag (audited).
3. **Jobs** (`server/app/jobs/fees.py`, `register_job`, imported from the fees router module):
   - `fee_dues` (every hour): `ensure_dues` for the current month for every approved student whose route has a fee. Bulk `insert … select … on conflict do nothing`. Skip when payments are disabled.
   - `fee_reminders` (every hour; send only between 09:00 and 20:00 IST, use config `fee_reminder_hour_from/to`):
     - Push "Transport fee for Dec 2026 is due" on the due day.
     - Push again `fee_reminder_lead_days` before the grace period ends.
     - Push "overdue" once the grace period ends.
     - Track what was sent with `reminded_at` and `reminder_stage` (0 none, 1 due day, 2 grace ending, 3 overdue). Both columns come from 0015.
     - Use `PushJob(user_ids=(id,), tag=f"fee-{period}")` so a later reminder replaces the earlier one.
   - `fee_reconcile` (every `fee_reconcile_interval_s`):
     - For orders `created` that are older than 2 min and younger than 24 h, call `order_payments`. Any `captured` payment means `settle_order`.
     - Orders older than `payment_order_ttl_s` with no payment are set to `expired`.
4. **Bus card and verification**:
   - Add `fee_status` (and `fee_overdue_since` if overdue) to `GET /me/bus-card` and to the bus verify endpoint response (`buscard/router.py:58`, `:78`).
   - It is `no_fee` when payments are disabled. Don't change the card's signature payload unless the verify flow already embeds status; check `buscard/service.py:24-81` first.
5. **Retention**: confirm `jobs/retention.py` doesn't touch the new tables. Keep fee records indefinitely; they are financial records.

**Verify**: `server/tests/test_fees_admin.py` and `test_fee_jobs.py`.
- Cash, waive and reopen, including the audit rows and the 409s.
- Summary arithmetic on seeded dues.
- `fee_dues` job idempotency.
- Reminder stages fire once each with the fake push (`get_push(app).drain(app)`), and nothing fires outside the allowed hours.
- Reconcile settles via the fake provider and expires stale orders.
- The bus card and verify responses include `fee_status`.
- Full suite plus ruff.

---

## Phase 4: Flutter student (Android)

**Implement**

1. `app/pubspec.yaml`: add `razorpay_flutter: ^1.4.7`. Add the ProGuard rules from Phase 0 to `app/android/app/proguard-rules.pro`; check whether minify is enabled in `android/app/build.gradle(.kts)`, and create the file and reference it if it is. Add it to `docs/v1/allowed-apis.md` under the App section.
2. Models in `app/lib/core/models/fees.dart`: `FeeStatus` enum (`noFee, paid, due, overdue`), `FeeDue`, `FeesOverview`, `FeeOrder` (with `fromJson`, snake_case keys like the other models).
3. `StudentRepository` gets `fees()`, `createFeeOrder(periods)`, `verifyFeeOrder(orderId, paymentId, signature)` and `feeReceipt(dueId)`. Add a `feesProvider` (AsyncNotifier) in `student_providers.dart` style.
4. **Checkout behind an interface** so it can be tested:
   - `abstract class PaymentLauncher { Future<PaymentResult> pay(FeeOrder order); }`
   - `RazorpayPaymentLauncher` wraps `Razorpay()`, completes a `Completer` from the SUCCESS and ERROR events, and calls `clear()` afterwards.
   - `paymentLauncherProvider` can be overridden in tests, like `urlOpenerProvider` in `my_bus_card.dart:14`.
5. **UI**:
   - `features/student/fees/fees_screen.dart`:
     - Status header (green Paid / amber Due by <date> / red Overdue since <date>).
     - Month list with checkboxes. The oldest unpaid month is checked and locked; the next month is optional.
     - A total and a "Pay ₹X" button.
     - Paid months show via (UPI/cash/waived) and a receipt view.
   - On success, call verify, refresh the fees, the bus card and the snackbar.
   - On error or cancel, show the message and leave it retryable. If verify fails with a network error, show "Payment received, confirming…" and poll `GET /me/fees` (the webhook or reconcile will settle it).
   - Entry points:
     - A "Transport fee" card in the Profile tab (`profile_tab.dart:75-85`, above the bus card).
     - A red banner on the student home when `overdue` (`student_home_screen.dart`).
     - The bus card shows a red "FEE DUE" ribbon when overdue (`bus_card_view.dart`).
   - Add a route in `router.dart` (`/fees`). Hide everything when the server returns 404 (flag off).
6. **Driver bus verification UI**: wherever the driver sees a scanned card result, show the fee status chip.

**Verify**:
- Widget tests with a fake `PaymentLauncher` and a fake API:
  - Overdue banner shows and hides.
  - The oldest month is locked.
  - Success calls verify and refreshes.
  - Cancel keeps the button enabled.
  - Flag off (404) hides the fee card.
  - The bus card ribbon appears.
- `flutter analyze` and `flutter test`.
- Build a release APK, `flutter build apk --flavor prod --release`, to confirm the ProGuard rules.
- Manual: a test-mode payment with `success@razorpay` on a device.

---

## Phase 5: Flutter admin

**Implement**
1. Route form: add a "Monthly fee (₹)" field. Convert rupees to paise in the form and accept empty for no fee. Show it in the route list subtitle.
2. Student detail (`student_detail_screen.dart`): a "Fees" section listing the dues, with actions **Record cash** (dialog: receipt number + note), **Waive** (note required; reuse the pattern from `reject_note_dialog.dart`) and **Reopen**.
3. New `features/admin/fees_screen.dart`, opened from the More tab (`admin_home_screen.dart`):
   - A period picker and per-route summary cards (expected, collected online/cash, waived, outstanding, overdue count).
   - A filterable dues list (status/route) with cursor paging.
   - A "Refund follow-ups" list (`needs_refund`) with "Mark refunded".
4. Settings screen: `payments_enabled`, `fee_due_day`, `fee_grace_days` and `fee_max_months_ahead`, wherever the admin settings already render.
5. `admin_repository.dart` methods and `admin_models.dart` models for everything above.

**Verify**: widget tests for the cash/waive dialogs (validation: receipt required, note required), the summary rendering and the route fee field (rupees to paise). Run `flutter analyze` and `flutter test`.

---

## Phase 6: student PWA (React)

**Implement**
1. `src/api/endpoints.ts`: `fees: "/me/fees"`, `feeOrders: "/me/fees/orders"`, plus the verify and receipt paths. Add types to `types.ts`.
2. `src/lib/razorpay.ts`:
   - `loadCheckout()` injects `<script src="https://checkout.razorpay.com/v1/checkout.js">` once and returns a promise.
   - `payOrder(order): Promise<{payment_id, signature} | {cancelled} | {error}>` uses `new Razorpay({... handler, modal:{ondismiss}})` and `rzp.on('payment.failed')`.
   - Add a typed `declare global { interface Window { Razorpay: … } }`.
3. A `src/features/student/Fees.tsx` page at `/fees` inside `RequireApproved` (`App.tsx:28-39`). It follows the same rules as the Flutter screen: oldest unpaid month locked, verify, then poll on a network failure.
4. A fee badge or ribbon on `BusCard.tsx`, and an overdue banner on `Home.tsx`. Hide everything on a 404.
5. **CSP / hosting**:
   - Check `firebase.json` headers. If a CSP exists, allow `https://checkout.razorpay.com` (script, frame) and `https://api.razorpay.com` (connect, frame).
   - Validate in the browser console, because no official CSP list was found. Use report-only first.
   - Check the server CORS config; no change should be needed, because the PWA calls our API, not Razorpay's.

**Verify**: `npx vitest run` (never `npm run test`; it is watch mode), with tests for `payOrder`, using a mocked `window.Razorpay` (success, dismiss, failed) and the Fees page states. Run `npm run lint`/`tsc`, `npm run build`, and a manual test-mode payment in Chrome.

---

## Phase 7: final verification and go-live

1. **Grep guards** (all must be empty):
   - `grep -rn "signature ==" server/app`
   - `grep -rni "key_secret\|webhook_secret" app/lib frontend/src`
   - `grep -rn "float(.*paise\|paise.*float" server/app`
   - `grep -rn "import razorpay" server`
2. Full suites: server pytest plus ruff, `flutter analyze` plus `flutter test`, `npx vitest run` plus build. CI must be green on all 4 jobs.
3. Update `docs/v1/requirements-matrix.md` (new rows PAY-1…), and write the memory note `project-student-payments.md` plus its MEMORY.md pointer.
4. **Go-live (user steps)**:
   1. Create the Razorpay account and complete KYC (an entity or bank account in the university's or operator's name), then get the **test** keys.
   2. Render env: `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET`.
   3. Razorpay Dashboard → Webhooks: add `https://<render-host>/api/v1/payments/razorpay/webhook` with the events `order.paid`, `payment.captured`, `payment.failed` and `refund.processed`, and the same secret.
   4. Run migration 0015 (and 0016 if created) in the Supabase SQL editor, then deploy on Render.
   5. In the admin app: set the fee on each route, then set `payments_enabled` = true.
   6. Do an end-to-end test-mode payment from the app and from the PWA. Check that the webhook arrived (Razorpay dashboard → webhook logs) and that the admin summary updated.
   7. Switch to live keys only after this; the same webhook must be added again in live mode.

## Out of scope (V1 of payments)

In-app refunds (use the Razorpay dashboard), partial payments, late fees/penalties, pro-rating the first month, PDF receipts and GST invoices, iOS native (the PWA covers it), and blocking tracking for non-payment.

## Open questions to confirm during Phase 1 (defaults are already chosen above)

1. Is the first month due in full even when the student is approved late in the month? **Default: yes, with grace from the approval date.**
2. What fee applies over summer and winter breaks? **Default: the admin waives those months per student, or sets the route fee to null for that period.** A bulk waive could come later.
3. What account is the money paid to? This is up to the user and the university; it does not block the code, because of the flag.
