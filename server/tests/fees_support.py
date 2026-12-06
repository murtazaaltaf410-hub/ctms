"""Shared fixtures for the fee tests (ADR-12): a fee route, approved students, the fake Razorpay
provider on `app.state`, a frozen clock and helpers that sign checkout callbacks and webhooks with the
test secrets from `config_overrides`.

Import the names a test module needs (fixtures with `# noqa: F401`).
"""
from __future__ import annotations

import hashlib
import hmac
import json
from datetime import UTC, date, datetime
from uuid import UUID, uuid4

import httpx
import pytest

from app import clock
from app.integrations.razorpay_api import FakePaymentProvider
from app.modules.fees.service import FeeRules
from tests.admin_helpers import insert_route
from tests.conftest import bearer

API = "/api/v1"
KEY_ID = "rzp_test_key"
KEY_SECRET = "test-key-secret-0123456789"
WEBHOOK_SECRET = "test-webhook-secret-9876543210"
FEE = 50000  # Rs 500.00
# 11:30 IST on 5 Dec 2026
NOW = datetime(2026, 12, 5, 6, 0, tzinfo=UTC)
DEC, NOV, JAN, FEB = date(2026, 12, 1), date(2026, 11, 1), date(2027, 1, 1), date(2027, 2, 1)
RULES = FeeRules(enabled=True, due_day=1, grace_days=10, max_months_ahead=1, currency="INR",
                 timezone="Asia/Kolkata", start_period=date(2026, 10, 1))


@pytest.fixture
def config_overrides() -> dict:
    return {"payments_enabled": True, "razorpay_key_id": KEY_ID, "razorpay_key_secret": KEY_SECRET,
            "razorpay_webhook_secret": WEBHOOK_SECRET, "rate_fee_order_per_user": 100,
            "fee_start_period": "2026-10-01"}


@pytest.fixture
def provider(app) -> FakePaymentProvider:
    fake = FakePaymentProvider(key_id=KEY_ID)
    app.state.payment_provider = fake
    return fake


@pytest.fixture
def frozen(monkeypatch) -> clock.FakeClock:
    fake = clock.FakeClock(NOW)
    monkeypatch.setattr(clock, "_source", fake)
    return fake


@pytest.fixture
async def route(con):
    route_id = await insert_route(con)
    await con.execute("update public.routes set monthly_fee_paise = $2 where id = $1", route_id, FEE)
    return route_id


@pytest.fixture
def student(con, google_login, route, frozen):
    """`await student(n, approved_at=...)` -> (user_id, headers) of an approved student on the fee route."""

    async def make(n: int = 1, *, approved_at: datetime = datetime(2026, 12, 2, 5, 0, tzinfo=UTC),
                   profile: str = "approved") -> tuple[UUID, dict]:
        tokens = await google_login(f"fee-sub-{n}", f"fee{n}@uok.edu.in", f"Fee Student {n}", profile=profile)
        uid = UUID(tokens["user"]["id"])
        await con.execute("update public.student_profiles set route_id = $2, approved_at = $3 where user_id = $1",
                          uid, route, approved_at if profile == "approved" else None)
        return uid, bearer(tokens["access_token"])

    return make


def checkout_sig(provider_order_id: str, payment_id: str, secret: str = KEY_SECRET) -> str:
    return hmac.new(secret.encode(), f"{provider_order_id}|{payment_id}".encode(), hashlib.sha256).hexdigest()


async def post_webhook(client, event: dict, *, event_id: str | None = None, secret: str = WEBHOOK_SECRET,
                       raw: bytes | None = None) -> httpx.Response:
    raw = raw if raw is not None else json.dumps(event).encode()
    sig = hmac.new(secret.encode(), raw, hashlib.sha256).hexdigest()
    return await client.post(f"{API}/payments/razorpay/webhook", content=raw, headers={
        "Content-Type": "application/json", "X-Razorpay-Signature": sig,
        "X-Razorpay-Event-Id": event_id or f"evt_{uuid4().hex[:14]}"})


def paid_event(provider_order_id: str, payment_id: str, event: str = "order.paid", status: str = "captured") -> dict:
    payment = {"id": payment_id, "entity": "payment", "order_id": provider_order_id, "amount": FEE,
               "status": status, "method": "upi", "email": "payer@example.com", "contact": "+919999999999"}
    return {"entity": "event", "event": event, "payload": {
        "payment": {"entity": payment}, "order": {"entity": {"id": provider_order_id, "status": "paid"}}}}


async def order(client, headers, periods) -> httpx.Response:
    return await client.post(f"{API}/me/fees/orders", json={"periods": [p.isoformat() for p in periods]},
                             headers=headers)
