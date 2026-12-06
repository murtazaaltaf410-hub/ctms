"""Student fees via Razorpay (ADR-12, plan Phase 2): gating, orders, checkout verify, webhook, double pay,
card fee status and the amount snapshot. Razorpay is the FakePaymentProvider on `app.state`; signatures are
computed here with the test secrets from `config_overrides`. The clock is frozen (ADR-4)."""
# ruff: noqa: F811  (pytest fixtures imported from the helper modules)

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import logging
from dataclasses import replace
from datetime import UTC, date, datetime
from uuid import UUID

import asyncpg
import httpx
import pytest

from app.integrations.razorpay_api import (
    PaymentApiError,
    RazorpayClient,
    verify_checkout_signature,
    verify_webhook_signature,
)
from app.modules.fees.service import card_fee_status, ensure_dues
from tests.admin_helpers import admin, err, insert_route  # noqa: F401
from tests.conftest import TEST_DATABASE_URL
from tests.fees_support import (  # noqa: F401  (fixtures)
    API,
    DEC,
    FEB,
    FEE,
    JAN,
    KEY_ID,
    KEY_SECRET,
    NOV,
    NOW,
    RULES,
    WEBHOOK_SECRET,
    checkout_sig,
    config_overrides,
    frozen,
    order,
    paid_event,
    post_webhook,
    provider,
    route,
    student,
)

# --- Pure functions and the HTTP client -----------------------------------------------------------

def test_signature_helpers():
    sig = checkout_sig("order_1", "pay_1")
    assert verify_checkout_signature("order_1", "pay_1", sig, KEY_SECRET)
    assert not verify_checkout_signature("order_1", "pay_2", sig, KEY_SECRET)
    assert not verify_checkout_signature("order_1", "pay_1", sig, WEBHOOK_SECRET)  # wrong secret
    assert not verify_checkout_signature("order_1", "pay_1", sig, None)
    raw = b'{"event":"order.paid"}'
    good = hmac.new(WEBHOOK_SECRET.encode(), raw, hashlib.sha256).hexdigest()
    assert verify_webhook_signature(raw, good, WEBHOOK_SECRET)
    assert not verify_webhook_signature(raw + b" ", good, WEBHOOK_SECRET)  # raw bytes, not re-serialised JSON
    assert not verify_webhook_signature(raw, None, WEBHOOK_SECRET)


async def test_razorpay_client_request_and_errors():
    seen: list[httpx.Request] = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        if request.url.path.endswith("/payments"):
            return httpx.Response(200, json={"items": [{"id": "pay_1", "status": "captured", "amount": 100}]})
        return httpx.Response(200, json={"id": "order_abc", "status": "created"})

    client = RazorpayClient(KEY_ID, KEY_SECRET, api_base="https://api.razorpay.com/v1", timeout_s=5,
                            transport=httpx.MockTransport(handler))
    placed = await client.create_order(FEE, "INR", "r1", {"a": "b"})
    assert placed.id == "order_abc"
    assert json.loads(seen[0].content) == {"amount": FEE, "currency": "INR", "receipt": "r1", "notes": {"a": "b"}}
    assert seen[0].headers["Authorization"].startswith("Basic ")
    assert str(seen[0].url) == "https://api.razorpay.com/v1/orders"
    payments = await client.order_payments("order_abc")
    assert payments[0].status == "captured" and str(seen[1].url).endswith("/orders/order_abc/payments")

    bad = RazorpayClient(KEY_ID, KEY_SECRET, api_base="https://x", timeout_s=5, transport=httpx.MockTransport(
        lambda r: httpx.Response(401, json={"error": {"description": "Authentication failed"}})))
    with pytest.raises(PaymentApiError) as info:
        await bad.create_order(FEE, "INR", "r", {})
    assert info.value.kind == "http_401" and KEY_SECRET not in info.value.message
    with pytest.raises(PaymentApiError) as info:
        await RazorpayClient(None, None, api_base="https://x", timeout_s=5).create_order(FEE, "INR", "r", {})
    assert info.value.kind == "not_configured"


# --- Gating -----------------------------------------------------------------------------------------

@pytest.mark.parametrize("config_overrides", [{}])
async def test_flag_off_is_404(client, student, provider):
    _, headers = await student()
    resp = await client.get(f"{API}/me/fees", headers=headers)
    assert resp.status_code == 404 and err(resp) == "NOT_FOUND"
    assert (await order(client, headers, [DEC])).status_code == 404


async def test_flag_from_settings_table_wins(client, con, student, provider):
    _, headers = await student()
    await con.execute("insert into public.settings (key, value) values ('payments_enabled', 'false')")
    assert (await client.get(f"{API}/me/fees", headers=headers)).status_code == 404


async def test_pending_student_needs_registration(client, student, provider):
    _, headers = await student(profile="pending")
    resp = await client.get(f"{API}/me/fees", headers=headers)
    assert resp.status_code == 403 and err(resp) == "REGISTRATION_REQUIRED"


async def test_route_without_fee(client, con, student, route, provider):
    _, headers = await student()
    await con.execute("update public.routes set monthly_fee_paise = null where id = $1", route)
    body = (await client.get(f"{API}/me/fees", headers=headers)).json()
    assert body["fee_status"] == "no_fee" and body["payable_periods"] == [] and body["dues"] == []
    assert body["monthly_fee_paise"] is None


async def test_my_fees_lists_dues_from_approval_month(client, student, provider):
    _, headers = await student(approved_at=datetime(2026, 11, 20, 5, 0, tzinfo=UTC))
    body = (await client.get(f"{API}/me/fees", headers=headers)).json()
    assert [d["period"] for d in body["dues"]] == ["2026-12-01", "2026-11-01"]
    assert all(d["status"] == "due" and d["amount_paise"] == FEE for d in body["dues"])
    # Nov: approved 20 Nov (IST), grace to 30 Nov -> overdue on 5 Dec. Dec: inside grace.
    assert [d["overdue"] for d in body["dues"]] == [False, True]
    assert body["fee_status"] == "overdue" and body["currency"] == "INR" and body["due_day"] == 1
    assert body["payable_periods"] == [
        {"period": "2026-11-01", "amount_paise": FEE, "required": True},
        {"period": "2026-12-01", "amount_paise": FEE, "required": False},
        {"period": "2027-01-01", "amount_paise": FEE, "required": False},
    ]


# --- Orders -----------------------------------------------------------------------------------------

async def test_order_validation(client, student, provider):
    _, headers = await student(approved_at=datetime(2026, 11, 20, 5, 0, tzinfo=UTC))
    for periods in ([DEC], [JAN], [NOV, FEB], [NOV, NOV], [date(2026, 11, 2)], [date(2026, 10, 1), NOV],
                    [NOV, JAN], [DEC, JAN]):  # gaps: ahead (Jan) only once every unpaid month is in
        resp = await order(client, headers, periods)
        assert resp.status_code == 400 and err(resp) == "VALIDATION_ERROR", periods
    assert (await client.post(f"{API}/me/fees/orders", json={"periods": []}, headers=headers)).status_code == 400
    assert provider.orders == []
    assert (await order(client, headers, [NOV])).status_code == 200  # a prefix of the unpaid months is fine
    resp = await order(client, headers, [NOV, DEC, JAN])
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["amount_paise"] == 3 * FEE and body["key_id"] == KEY_ID and body["provider"] == "razorpay"
    assert body["provider_order_id"] == "order_fake000002" and body["currency"] == "INR"
    assert body["description"] == "Transport fee: Nov 2026, Dec 2026, Jan 2027"
    assert body["prefill"]["email"] == "fee1@uok.edu.in"
    amount, currency, receipt, notes = provider.orders[1]
    assert amount == 3 * FEE and currency == "INR" and len(receipt) <= 40
    assert notes["order_id"] == body["order_id"] and notes["periods"] == "2026-11,2026-12,2027-01"
    assert KEY_SECRET not in resp.text and WEBHOOK_SECRET not in resp.text


@pytest.mark.parametrize("config_overrides", [{"payments_enabled": True, "razorpay_key_id": KEY_ID,
                                                "razorpay_key_secret": KEY_SECRET, "rate_fee_order_per_user": 2,
                                                "fee_start_period": "2026-10-01"}])
async def test_order_rate_limited(client, student, provider):
    _, headers = await student()
    assert (await order(client, headers, [DEC])).status_code == 200
    assert (await order(client, headers, [DEC])).status_code == 200
    resp = await order(client, headers, [DEC])
    assert resp.status_code == 429 and err(resp) == "RATE_LIMITED" and "Retry-After" in resp.headers


async def test_order_reused_within_ttl(client, student, provider, frozen):
    _, headers = await student()
    first = (await order(client, headers, [DEC])).json()
    frozen.advance(60)
    again = (await order(client, headers, [DEC])).json()
    assert again["order_id"] == first["order_id"] and len(provider.orders) == 1
    other = (await order(client, headers, [DEC, JAN])).json()  # a different set of months = a new order
    assert other["order_id"] != first["order_id"] and len(provider.orders) == 2
    frozen.advance(1800)
    late = (await order(client, headers, [DEC])).json()
    assert late["order_id"] != first["order_id"] and len(provider.orders) == 3


async def test_order_provider_failure_is_503(client, con, student, provider):
    _, headers = await student()
    provider.fail = PaymentApiError("timeout", "Razorpay timed out")
    resp = await order(client, headers, [DEC])
    assert resp.status_code == 503 and err(resp) == "PAYMENT_UNAVAILABLE"
    assert await con.fetchval("select status from public.payment_orders") == "failed"


async def test_order_without_secrets_is_503(client, app, student, provider):
    _, headers = await student()
    app.state.config = app.state.config.model_copy(update={"razorpay_key_secret": None})
    resp = await order(client, headers, [DEC])
    assert resp.status_code == 503 and err(resp) == "PAYMENT_UNAVAILABLE" and provider.orders == []


# --- Verify -----------------------------------------------------------------------------------------

async def test_verify_good_bad_foreign_and_idempotent(client, con, student, provider, caplog):
    caplog.set_level(logging.DEBUG)
    _, headers = await student()
    _, other_headers = await student(2)
    placed = (await order(client, headers, [DEC])).json()
    url = f"{API}/me/fees/orders/{placed['order_id']}/verify"

    bad = await client.post(url, json={"provider_payment_id": "pay_1", "signature": "0" * 64}, headers=headers)
    assert bad.status_code == 400 and err(bad) == "VALIDATION_ERROR"
    # A signature for another Razorpay order id is rejected: only OUR stored order id counts.
    forged = checkout_sig("order_other", "pay_1")
    assert (await client.post(url, json={"provider_payment_id": "pay_1", "signature": forged},
                              headers=headers)).status_code == 400

    good = {"provider_payment_id": "pay_1", "signature": checkout_sig(placed["provider_order_id"], "pay_1")}
    provider.pay(placed["provider_order_id"], "pay_1", FEE)
    foreign = await client.post(url, json=good, headers=other_headers)
    assert foreign.status_code == 404 and err(foreign) == "NOT_FOUND"

    resp = await client.post(url, json=good, headers=headers)
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["fee_status"] == "paid"
    assert body["dues"][0]["status"] == "paid" and body["dues"][0]["paid_via"] == "razorpay"
    again = await client.post(url, json=good, headers=headers)
    assert again.status_code == 200 and again.json()["fee_status"] == "paid"
    row = await con.fetchrow("select status, provider_payment_id, needs_refund, paid_at from public.payment_orders")
    assert row["status"] == "paid" and row["provider_payment_id"] == "pay_1" and not row["needs_refund"]
    assert row["paid_at"] == NOW
    assert await con.fetchval("select count(*) from public.audit_log where action = 'fee.paid'") == 1

    due_id = body["dues"][0]["id"]
    receipt = (await client.get(f"{API}/me/fees/receipts/{due_id}", headers=headers)).json()
    assert receipt["provider_payment_id"] == "pay_1" and receipt["amount_paise"] == FEE
    assert receipt["period"] == "2026-12-01" and receipt["paid_via"] == "razorpay"
    assert (await client.get(f"{API}/me/fees/receipts/{due_id}", headers=other_headers)).status_code == 404
    assert KEY_SECRET not in caplog.text and WEBHOOK_SECRET not in caplog.text


# --- Webhook ----------------------------------------------------------------------------------------

async def test_webhook_bad_signature(client, con, provider):
    event = paid_event("order_x", "pay_x")
    resp = await post_webhook(client, event, secret="wrong-secret")
    assert resp.status_code == 400 and err(resp) == "VALIDATION_ERROR"
    # Signed with key_secret instead of the webhook secret: rejected too.
    assert (await post_webhook(client, event, secret=KEY_SECRET)).status_code == 400
    assert await con.fetchval("select count(*) from public.payment_events") == 0


async def test_webhook_settles_before_verify_and_dedupes(client, con, student, provider):
    _, headers = await student()
    placed = (await order(client, headers, [DEC])).json()
    event = paid_event(placed["provider_order_id"], "pay_9")
    first = await post_webhook(client, event, event_id="evt_same")
    assert first.status_code == 200 and first.json() == {"status": "ok"}
    dup = await post_webhook(client, event, event_id="evt_same")
    assert dup.status_code == 200 and dup.json() == {"status": "duplicate"}
    # payment.captured for the same payment (another event id) is a no-op: the order is already paid.
    assert (await post_webhook(client, paid_event(placed["provider_order_id"], "pay_9",
                                                  event="payment.captured"))).status_code == 200
    assert await con.fetchval("select count(*) from public.audit_log where action = 'fee.paid'") == 1
    assert await con.fetchval("select count(*) from public.payment_events") == 2
    stored = await con.fetchval("select payload from public.payment_events where event_id = 'evt_same'")
    assert "payer@example.com" not in json.dumps(stored)  # payer contact details are not kept
    # The client's verify arrives late: still 200, still paid.
    verify = await client.post(f"{API}/me/fees/orders/{placed['order_id']}/verify", headers=headers,
                               json={"provider_payment_id": "pay_9",
                                     "signature": checkout_sig(placed["provider_order_id"], "pay_9")})
    assert verify.status_code == 200 and verify.json()["fee_status"] == "paid"


async def test_webhook_payment_failed_and_ignored_events(client, con, student, provider):
    _, headers = await student()
    placed = (await order(client, headers, [DEC])).json()
    failed = paid_event(placed["provider_order_id"], "pay_f", event="payment.failed", status="failed")
    assert (await post_webhook(client, failed)).status_code == 200
    assert await con.fetchval("select status from public.payment_orders") == "failed"
    # A retry gets a new order (failed orders are never reused) ...
    retry = (await order(client, headers, [DEC])).json()
    assert retry["order_id"] != placed["order_id"]
    # ... and a capture on the first order (a second attempt on it) still settles.
    assert (await post_webhook(client, paid_event(placed["provider_order_id"], "pay_ok"))).status_code == 200
    assert await con.fetchval("select status from public.fee_dues") == "paid"
    unknown = {"event": "subscription.charged", "payload": {}}
    assert (await post_webhook(client, unknown)).status_code == 200
    assert (await post_webhook(client, paid_event("order_unknown", "pay_u"))).status_code == 200


async def test_double_payment_flags_refund(client, con, student, provider):
    uid, headers = await student()
    placed = (await order(client, headers, [DEC])).json()
    # Cash is recorded at the office while the online order is in flight.
    await con.execute("""update public.fee_dues set status = 'paid', paid_via = 'cash', cash_receipt_no = 'R-1',
                                                    settled_at = now() where student_id = $1""", uid)
    assert (await post_webhook(client, paid_event(placed["provider_order_id"], "pay_d"))).status_code == 200
    row = await con.fetchrow("select status, needs_refund from public.payment_orders")
    assert row["status"] == "paid" and row["needs_refund"]
    assert await con.fetchval("select paid_via from public.fee_dues") == "cash"  # keeps its first paid_via
    refund = {"event": "refund.processed", "payload": {"refund": {"entity": {
        "id": "rfnd_1", "payment_id": "pay_d", "amount": FEE, "status": "processed"}}}}
    assert (await post_webhook(client, refund)).status_code == 200
    assert not await con.fetchval("select needs_refund from public.payment_orders")
    assert await con.fetchval("select status from public.fee_dues") == "paid"  # never un-paid automatically


# --- Card status, approval hook, snapshot ---------------------------------------------------------------

async def test_card_status_transitions(con, student, frozen):
    uid, _ = await student(approved_at=datetime(2026, 12, 2, 5, 0, tzinfo=UTC))  # 2 Dec IST
    await ensure_dues(con, uid, DEC, RULES)
    # Approval month: grace runs from 2 Dec -> last day 12 Dec.
    assert await card_fee_status(con, uid, date(2026, 12, 12), RULES) == "due"
    assert await card_fee_status(con, uid, date(2026, 12, 13), RULES) == "overdue"
    await con.execute("update public.fee_dues set status = 'paid' where student_id = $1", uid)
    assert await card_fee_status(con, uid, date(2026, 12, 13), RULES) == "paid"
    # Next month: due day 1 + 10 days grace -> due on 11 Jan, overdue on 12 Jan.
    await ensure_dues(con, uid, JAN, RULES)
    assert await card_fee_status(con, uid, date(2027, 1, 11), RULES) == "due"
    assert await card_fee_status(con, uid, date(2027, 1, 12), RULES) == "overdue"
    assert await card_fee_status(con, uid, date(2027, 1, 12), replace(RULES, enabled=False)) == "no_fee"


async def test_amount_snapshot(con, student, route):
    uid, _ = await student(approved_at=datetime(2026, 11, 20, 5, 0, tzinfo=UTC))
    await ensure_dues(con, uid, DEC, RULES)
    await con.execute("update public.routes set monthly_fee_paise = 70000 where id = $1", route)
    await ensure_dues(con, uid, JAN, RULES)
    amounts = await con.fetch("select period, amount_paise from public.fee_dues where student_id = $1 order by period",
                              uid)
    assert [(r["period"], r["amount_paise"]) for r in amounts] == [(NOV, FEE), (DEC, FEE), (JAN, 70000)]


async def test_approval_sets_approved_at_and_creates_due(client, con, admin, route, google_login, frozen):
    _, admin_headers = await admin()
    tokens = await google_login("fee-new", "feenew@uok.edu.in", "New Student", profile=None)
    uid = UUID(tokens["user"]["id"])
    await con.execute(
        """insert into public.student_profiles (user_id, full_name, phone, department, enrollment_no, home_address,
                                                route_id, status, photo, photo_mime)
           values ($1, 'New Student', '+919876543210', 'Physics', 'E-1', 'Addr', $2, 'pending', $3, 'image/jpeg')""",
        uid, route, b"\xff\xd8photo")
    bus = await con.fetchval("""insert into public.buses (label, plate, default_route_id, capacity)
                                values ('Fee Bus', 'JK01FEE001', $1, 10) returning id""", route)
    resp = await client.post(f"{API}/admin/students/{uid}/approve", json={"bus_id": str(bus)}, headers=admin_headers)
    assert resp.status_code == 200, resp.text
    assert await con.fetchval("select approved_at from public.student_profiles where user_id = $1", uid) == NOW
    dues = await con.fetch("select period, amount_paise from public.fee_dues where student_id = $1", uid)
    assert [(d["period"], d["amount_paise"]) for d in dues] == [(DEC, FEE)]
    # Reassign keeps approved_at.
    frozen.advance(86400)
    assert (await client.post(f"{API}/admin/students/{uid}/reassign", json={"bus_id": str(bus)},
                              headers=admin_headers)).status_code == 200
    assert await con.fetchval("select approved_at from public.student_profiles where user_id = $1", uid) == NOW
    # Rejected, then re-approved in February: approved_at moves, so Jan (the rejected gap) is never billed.
    assert (await client.post(f"{API}/admin/students/{uid}/reject", json={"note": "Wrong route"},
                              headers=admin_headers)).status_code == 200
    frozen.current = datetime(2027, 2, 3, 6, 0, tzinfo=UTC)
    assert (await client.post(f"{API}/admin/students/{uid}/approve", json={"bus_id": str(bus)},
                              headers=admin_headers)).status_code == 200
    assert await con.fetchval("select approved_at from public.student_profiles where user_id = $1",
                              uid) == frozen.current
    periods = [r["period"] for r in await con.fetch(
        "select period from public.fee_dues where student_id = $1 order by period", uid)]
    assert periods == [DEC, FEB]


async def test_fee_start_period_floor_and_unset(con, student):
    uid, _ = await student(approved_at=datetime(2026, 9, 10, 5, 0, tzinfo=UTC))
    await ensure_dues(con, uid, DEC, replace(RULES, start_period=None))  # unset: nothing is billed
    assert await con.fetchval("select count(*) from public.fee_dues where student_id = $1", uid) == 0
    await ensure_dues(con, uid, DEC, replace(RULES, start_period=NOV))  # approved in Sep: no backdating
    periods = [r["period"] for r in await con.fetch(
        "select period from public.fee_dues where student_id = $1 order by period", uid)]
    assert periods == [NOV, DEC]


@pytest.mark.parametrize("config_overrides", [{"payments_enabled": True}])
async def test_fee_start_period_unset_via_api(client, student, provider):
    _, headers = await student(approved_at=datetime(2026, 11, 20, 5, 0, tzinfo=UTC))
    body = (await client.get(f"{API}/me/fees", headers=headers)).json()
    assert body["dues"] == [] and body["fee_status"] == "no_fee" and body["payable_periods"] == []


@pytest.mark.parametrize("config_overrides", [{}])  # null falls back to FEE_START_PERIOD (unset)
async def test_admin_sets_fee_start_period(client, con, admin, app):
    _, headers = await admin()
    url = f"{API}/admin/settings"
    for bad in ("2026-12-02", "not-a-date"):
        resp = await client.put(url, json={"fee_start_period": bad}, headers=headers)
        assert resp.status_code == 400 and err(resp) == "VALIDATION_ERROR", bad
    resp = await client.put(url, json={"fee_start_period": "2027-01-01"}, headers=headers)
    assert resp.status_code == 200 and resp.json()["fee_start_period"] == "2027-01-01"
    assert app.state.settings_store.get_cached("fee_start_period") == "2027-01-01"
    resp = await client.put(url, json={"fee_start_period": None}, headers=headers)
    assert resp.status_code == 200 and resp.json()["fee_start_period"] is None
    assert await con.fetchval("select count(*) from public.settings where key = 'fee_start_period'") == 0


# --- Review fixes: start period, serialised orders, captured-only verify -------------------------------

@pytest.mark.parametrize("config_overrides", [{"payments_enabled": True, "razorpay_key_id": KEY_ID,
                                                "razorpay_key_secret": KEY_SECRET,
                                                "fee_start_period": "2027-01-01"}])
async def test_nothing_offered_before_fee_start_period(client, con, student, provider):
    uid, headers = await student(approved_at=datetime(2026, 11, 20, 5, 0, tzinfo=UTC))
    body = (await client.get(f"{API}/me/fees", headers=headers)).json()
    # Nov and Dec are before the start period: only Jan (a month ahead) may be paid.
    assert body["dues"] == [] and body["payable_periods"] == [
        {"period": "2027-01-01", "amount_paise": FEE, "required": False}]
    assert body["fee_status"] == "paid"
    assert (await order(client, headers, [DEC])).status_code == 400
    assert (await order(client, headers, [JAN])).status_code == 200
    assert await con.fetchval("select array_agg(period) from public.fee_dues where student_id = $1", uid) == [JAN]


async def test_card_status_no_fee_without_start_period(con, student):
    uid, _ = await student(approved_at=datetime(2026, 11, 20, 5, 0, tzinfo=UTC))
    await ensure_dues(con, uid, DEC, RULES)
    assert await card_fee_status(con, uid, date(2026, 12, 20), RULES) == "overdue"
    assert await card_fee_status(con, uid, date(2026, 12, 20), replace(RULES, start_period=None)) == "no_fee"


async def test_concurrent_order_waits_for_the_first(client, con, student, provider):
    """create_order holds a per-student advisory lock across the Razorpay call. Here another session
    holds that lock: the request waits (no Razorpay order) until it is released. The test harness
    shares one connection, so two real requests cannot race; this checks the lock is taken."""
    uid, headers = await student()
    other = await asyncpg.connect(TEST_DATABASE_URL)
    try:
        await other.execute("select pg_advisory_lock(hashtextextended($1, 0))", f"fee_order:{uid}")
        task = asyncio.create_task(order(client, headers, [DEC]))
        await asyncio.sleep(0.5)
        assert not task.done() and provider.orders == []
        await other.execute("select pg_advisory_unlock(hashtextextended($1, 0))", f"fee_order:{uid}")
        resp = await asyncio.wait_for(task, 10)
        assert resp.status_code == 200 and len(provider.orders) == 1
    finally:
        await other.close()


async def test_verify_settles_only_a_captured_payment(client, con, student, provider):
    _, headers = await student()
    placed = (await order(client, headers, [DEC])).json()
    url = f"{API}/me/fees/orders/{placed['order_id']}/verify"
    good = {"provider_payment_id": "pay_2", "signature": checkout_sig(placed["provider_order_id"], "pay_2")}

    async def check_pending() -> None:
        resp = await client.post(url, json=good, headers=headers)
        assert resp.status_code == 200, resp.text
        assert resp.json()["fee_status"] == "due" and resp.json()["dues"][0]["status"] == "due"
        assert await con.fetchval("select status from public.payment_orders") == "created"

    await check_pending()                                         # Razorpay has no payment yet
    provider.pay(placed["provider_order_id"], "pay_2", FEE, status="authorized")
    await check_pending()                                         # authorized is not captured
    provider.pay(placed["provider_order_id"], "pay_other", FEE)
    await check_pending()                                         # captured, but another payment id
    provider.payments.clear()
    provider.pay(placed["provider_order_id"], "pay_2", FEE)
    provider.fail = PaymentApiError("timeout", "Razorpay timed out")
    await check_pending()                                         # Razorpay unreachable: still pending
    provider.fail = None
    resp = await client.post(url, json=good, headers=headers)
    assert resp.status_code == 200 and resp.json()["fee_status"] == "paid"
    assert await con.fetchval("select status from public.payment_orders") == "paid"
