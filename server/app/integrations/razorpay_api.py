"""Razorpay Standard Checkout: orders, payment lookup and signature checks (ADR-12).

    provider = get_payment_provider(request)        # app.state.payment_provider, built lazily
    order = await provider.create_order(amount_paise, currency, receipt, notes)   # raises PaymentApiError
    payments = await provider.order_payments(order.id)

API (docs/v1/allowed-apis.md "Razorpay", checked 2026-12-06):

    POST {api_base}/orders                  Basic auth key_id:key_secret
    {"amount": <paise, >= 100>, "currency": "INR", "receipt": "<= 40 chars", "notes": {<= 15 pairs}}
    -> {"id": "order_...", "status": "created|attempted|paid", ...}
    GET  {api_base}/orders/{id}/payments    -> {"items": [{"id", "status", "amount", ...}]}

There is no idempotency header on orders. Checkout signature = HMAC-SHA256(order_id + "|" + payment_id)
with key_secret; the webhook signature is HMAC-SHA256 over the RAW request body with the webhook
secret. Both are compared with hmac.compare_digest. No message here ever contains a secret.
"""

from __future__ import annotations

import hashlib
import hmac
from dataclasses import dataclass, field
from typing import Protocol

import httpx
from fastapi import FastAPI, Request

from app.config import Settings


class PaymentApiError(Exception):
    """The Razorpay call failed. `kind` is a short code safe for logs."""

    def __init__(self, kind: str, message: str) -> None:
        self.kind = kind
        self.message = message
        super().__init__(message)


@dataclass(frozen=True, slots=True)
class ProviderOrder:
    id: str
    status: str


@dataclass(frozen=True, slots=True)
class ProviderPayment:
    id: str
    status: str  # created | authorized | captured | refunded | failed
    amount: int


class PaymentProvider(Protocol):
    key_id: str | None

    async def create_order(self, amount_paise: int, currency: str, receipt: str,
                           notes: dict[str, str]) -> ProviderOrder: ...

    async def order_payments(self, order_id: str) -> list[ProviderPayment]: ...


def _hmac_hex(secret: str, message: bytes) -> str:
    return hmac.new(secret.encode(), message, hashlib.sha256).hexdigest()


def verify_checkout_signature(order_id: str, payment_id: str, signature: str, key_secret: str | None) -> bool:
    if not key_secret or not signature:
        return False
    expected = _hmac_hex(key_secret, f"{order_id}|{payment_id}".encode())
    return hmac.compare_digest(expected, signature)


def verify_webhook_signature(raw: bytes, header_sig: str | None, webhook_secret: str | None) -> bool:
    if not webhook_secret or not header_sig:
        return False
    return hmac.compare_digest(_hmac_hex(webhook_secret, raw), header_sig)


def _error_detail(resp: httpx.Response) -> str:
    try:
        detail = (resp.json().get("error") or {}).get("description")
    except ValueError:
        detail = None
    return str(detail or resp.reason_phrase or "error")[:300]


class RazorpayClient:
    def __init__(self, key_id: str | None, key_secret: str | None, *, api_base: str, timeout_s: float,
                 transport: httpx.AsyncBaseTransport | None = None) -> None:
        self.key_id = key_id
        self._key_secret = key_secret
        self._api_base = api_base.rstrip("/")
        self._timeout_s = timeout_s
        self._transport = transport

    async def _call(self, method: str, path: str, body: dict | None = None) -> dict:
        if not self.key_id or not self._key_secret:
            raise PaymentApiError("not_configured", "RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET is not configured")
        try:
            async with httpx.AsyncClient(timeout=self._timeout_s, transport=self._transport,
                                         auth=(self.key_id, self._key_secret)) as client:
                resp = await client.request(method, f"{self._api_base}{path}", json=body)
        except httpx.TimeoutException as exc:
            raise PaymentApiError("timeout", "Razorpay timed out") from exc
        except httpx.HTTPError as exc:
            raise PaymentApiError("network", f"Razorpay unreachable ({type(exc).__name__})") from exc
        if resp.status_code != 200:
            raise PaymentApiError(f"http_{resp.status_code}",
                                  f"Razorpay error (HTTP {resp.status_code}): {_error_detail(resp)}")
        try:
            data = resp.json()
        except ValueError as exc:
            raise PaymentApiError("bad_response", "Razorpay returned invalid JSON") from exc
        if not isinstance(data, dict):
            raise PaymentApiError("bad_response", "Razorpay returned an unexpected body")
        return data

    async def create_order(self, amount_paise: int, currency: str, receipt: str,
                           notes: dict[str, str]) -> ProviderOrder:
        data = await self._call("POST", "/orders", {"amount": amount_paise, "currency": currency,
                                                   "receipt": receipt, "notes": notes})
        if not isinstance(data.get("id"), str):
            raise PaymentApiError("bad_response", "Razorpay order has no id")
        return ProviderOrder(id=data["id"], status=str(data.get("status") or "created"))

    async def order_payments(self, order_id: str) -> list[ProviderPayment]:
        data = await self._call("GET", f"/orders/{order_id}/payments")
        return [ProviderPayment(id=str(p["id"]), status=str(p.get("status")), amount=int(p.get("amount") or 0))
                for p in data.get("items") or [] if isinstance(p, dict) and p.get("id")]


@dataclass
class FakePaymentProvider:
    """Test double: records calls, raises `fail` while it is set, and returns `payments[order_id]`
    (script them with `pay`)."""

    key_id: str | None = "rzp_test_fake"
    fail: PaymentApiError | None = None
    orders: list[tuple[int, str, str, dict[str, str]]] = field(default_factory=list)
    payments: dict[str, list[ProviderPayment]] = field(default_factory=dict)
    lookups: list[str] = field(default_factory=list)  # order ids passed to order_payments

    async def create_order(self, amount_paise: int, currency: str, receipt: str,
                           notes: dict[str, str]) -> ProviderOrder:
        if self.fail is not None:
            raise self.fail
        self.orders.append((amount_paise, currency, receipt, dict(notes)))
        return ProviderOrder(id=f"order_fake{len(self.orders):06d}", status="created")

    async def order_payments(self, order_id: str) -> list[ProviderPayment]:
        if self.fail is not None:
            raise self.fail
        self.lookups.append(order_id)
        return list(self.payments.get(order_id, []))

    def pay(self, order_id: str, payment_id: str, amount: int = 0, status: str = "captured") -> None:
        """Script a payment on a Razorpay order (status `authorized` = not captured yet)."""
        self.payments.setdefault(order_id, []).append(ProviderPayment(payment_id, status, amount))


def build_payment_provider(config: Settings) -> RazorpayClient:
    return RazorpayClient(config.razorpay_key_id, config.razorpay_key_secret,
                          api_base=config.razorpay_api_base, timeout_s=config.razorpay_timeout_s)


def payment_provider_for(app: FastAPI) -> PaymentProvider:
    provider = getattr(app.state, "payment_provider", None)
    if provider is None:
        provider = build_payment_provider(app.state.config)
        app.state.payment_provider = provider
    return provider


def get_payment_provider(request: Request) -> PaymentProvider:
    return payment_provider_for(request.app)
