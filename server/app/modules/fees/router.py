"""Student fees and the Razorpay webhook (ADR-12, docs/v1/plan-student-payments.md Phase 2).

GET  /me/fees                                approved student: dues, card fee status, payable months
POST /me/fees/orders {periods}               create (or reuse) a Razorpay order for those months
POST /me/fees/orders/{order_id}/verify       checkout callback: HMAC check against OUR stored order id
GET  /me/fees/receipts/{due_id}              receipt data for a paid month (rendered by the client)
POST /payments/razorpay/webhook              no auth; HMAC over the raw body with the webhook secret

While the `payments_enabled` setting is false every endpoint here answers 404 NOT_FOUND. The amount
and Razorpay order id are always loaded from the database, never taken from the client.
"""

from __future__ import annotations

import hashlib
import json
import logging
from datetime import date, timedelta
from typing import Annotated, Any
from uuid import UUID

import asyncpg
from fastapi import APIRouter, Depends, Request

import app.jobs.fees  # noqa: F401  (registers fee_dues, fee_reminders, fee_reconcile)
from app import clock
from app.audit import write_audit
from app.db import Conn
from app.errors import NotFound, PaymentProviderError, ValidationFailed
from app.integrations.razorpay_api import (
    PaymentApiError,
    get_payment_provider,
    verify_checkout_signature,
    verify_webhook_signature,
)
from app.modules.fees.schemas import (
    FeeDueOut,
    FeeReceipt,
    MyFees,
    OrderIn,
    OrderOut,
    PayablePeriod,
    Prefill,
    VerifyIn,
)
from app.modules.fees.service import (
    FeeRules,
    add_months,
    approved_on,
    card_fee_status,
    ensure_dues,
    grace_end,
    load_rules,
    month_start,
    period_label,
    route_fee,
    settle_order,
    today_for,
)
from app.modules.students.service import ApprovedStudent
from app.ratelimit import rate_limit
from app.settings_store import get_settings_store

log = logging.getLogger("ctms.fees")

router = APIRouter(tags=["fees"])


async def fee_rules(request: Request, con: Conn) -> FeeRules:
    """Dependency: the fee settings; 404 while payments are disabled (checked before the approval gate)."""
    rules = await load_rules(get_settings_store(request), con)
    if not rules.enabled:
        raise NotFound("Payments are not enabled")
    return rules


Rules = Annotated[FeeRules, Depends(fee_rules)]


async def _payable(con: asyncpg.Connection, student_id: UUID, rules: FeeRules, current: date,
                   dues: list[asyncpg.Record]) -> list[PayablePeriod]:
    """Oldest first: the unpaid months up to the current one, then up to `fee_max_months_ahead` future
    months not yet settled (at the current route fee). Never a month before `fee_start_period`, and
    nothing while it is unset. An order must be a prefix of this list (`_check_periods`)."""
    start = rules.start_period
    if start is None:
        return []
    unpaid = [d for d in dues if d["status"] == "due" and start <= d["period"] <= current]
    out = [PayablePeriod(period=d["period"], amount_paise=d["amount_paise"], required=False) for d in unpaid]
    fee = await route_fee(con, student_id)
    by_period = {d["period"]: d for d in dues}
    for n in range(1, rules.max_months_ahead + 1):
        period = add_months(current, n)
        row = by_period.get(period)
        if period < start:
            continue
        if row is not None and row["status"] == "due":
            out.append(PayablePeriod(period=period, amount_paise=row["amount_paise"], required=False))
        elif row is None and fee is not None:
            out.append(PayablePeriod(period=period, amount_paise=fee, required=False))
    if out:
        out[0] = out[0].model_copy(update={"required": bool(unpaid)})
    return out


async def build_my_fees(con: asyncpg.Connection, student_id: UUID, rules: FeeRules) -> MyFees:
    today = today_for(rules)
    current = month_start(today)
    await ensure_dues(con, student_id, current, rules)
    dues = await con.fetch(
        """select id, period, amount_paise, status, paid_via, settled_at from public.fee_dues
            where student_id = $1 order by period desc""", student_id)
    approved = await approved_on(con, student_id, rules)
    return MyFees(
        fee_status=await card_fee_status(con, student_id, today, rules),
        currency=rules.currency,
        monthly_fee_paise=await route_fee(con, student_id),
        due_day=rules.due_day,
        grace_days=rules.grace_days,
        dues=[FeeDueOut(**dict(d), overdue=d["status"] == "due" and today > grace_end(d["period"], rules, approved))
              for d in dues],
        payable_periods=await _payable(con, student_id, rules, current, list(reversed(dues))),
    )


@router.get("/me/fees", response_model=MyFees)
async def my_fees(rules: Rules, user: ApprovedStudent, con: Conn) -> MyFees:
    return await build_my_fees(con, user.id, rules)


def _check_periods(periods: list[date], payable: list[PayablePeriod]) -> None:
    """The chosen months must be the N oldest payable ones: no gaps, and months ahead only once every
    unpaid month is included."""
    if any(p.day != 1 for p in periods):
        raise ValidationFailed("periods: each period must be the 1st of a month")
    if len(set(periods)) != len(periods):
        raise ValidationFailed("periods: duplicate month")
    allowed = {p.period for p in payable}
    if not payable or any(p not in allowed for p in periods):
        raise ValidationFailed("periods: only unpaid months and up to the allowed months ahead can be paid")
    if payable[0].required and payable[0].period not in periods:
        raise ValidationFailed(
            f"periods: the oldest unpaid month ({period_label(payable[0].period)}) must be paid first")
    if sorted(periods) != [p.period for p in payable[:len(periods)]]:
        raise ValidationFailed("periods: months must be paid in order, oldest first, without gaps")


async def _reusable_order(con: asyncpg.Connection, student_id: UUID, due_ids: list[UUID],
                          ttl_s: int) -> asyncpg.Record | None:
    return await con.fetchrow(
        """select o.id, o.provider_order_id, o.amount_paise, o.currency from public.payment_orders o
            where o.student_id = $1 and o.status = 'created' and o.provider_order_id is not null
              and o.created_at > $3
              and (select array_agg(pod.due_id order by pod.due_id) from public.payment_order_dues pod
                    where pod.order_id = o.id) = $2::uuid[]
            order by o.created_at desc limit 1""",
        student_id, sorted(due_ids), clock.now() - timedelta(seconds=ttl_s))


async def _order_out(request: Request, con: asyncpg.Connection, student_id: UUID, order: asyncpg.Record,
                     periods: list[date], key_id: str) -> OrderOut:
    contact = await con.fetchrow(
        """select u.email, coalesce(sp.phone, u.phone) as phone from public.users u
             left join public.student_profiles sp on sp.user_id = u.id where u.id = $1""", student_id)
    config = request.app.state.config
    return OrderOut(
        order_id=order["id"], key_id=key_id, provider_order_id=order["provider_order_id"],
        amount_paise=order["amount_paise"], currency=order["currency"], name=config.payment_display_name,
        description="Transport fee: " + ", ".join(period_label(p) for p in sorted(periods)),
        prefill=Prefill(email=contact["email"] if contact else None, contact=contact["phone"] if contact else None),
    )


@router.post("/me/fees/orders", response_model=OrderOut,
             dependencies=[Depends(fee_rules),
                           rate_limit("fee_order", per="user", limit_key="rate_fee_order_per_user")])
async def create_order(body: OrderIn, request: Request, rules: Rules, user: ApprovedStudent,
                       con: Conn) -> OrderOut:
    """One transaction under a per-student advisory lock, the Razorpay call included: a concurrent request
    for the same months waits, then reuses this order instead of creating a second Razorpay order."""
    config = request.app.state.config
    if not config.razorpay_key_id or not config.razorpay_key_secret:
        raise PaymentProviderError("Online payment is not configured; pay at the transport office")
    current = month_start(today_for(rules))
    periods = sorted(body.periods)
    failure: PaymentApiError | None = None
    async with con.transaction():
        await con.execute("select pg_advisory_xact_lock(hashtextextended($1, 0))", f"fee_order:{user.id}")
        fees = await build_my_fees(con, user.id, rules)
        _check_periods(body.periods, fees.payable_periods)
        await con.executemany(  # future months paid ahead get their due rows now (route fee snapshot)
            """insert into public.fee_dues (student_id, period, route_id, amount_paise)
               select sp.user_id, $2::date, sp.route_id, r.monthly_fee_paise
                 from public.student_profiles sp join public.routes r on r.id = sp.route_id
                where sp.user_id = $1 and r.monthly_fee_paise is not null
               on conflict (student_id, period) do nothing""",
            [(user.id, p) for p in periods if p > current])
        dues = await con.fetch(
            """select id, amount_paise, status from public.fee_dues
                where student_id = $1 and period = any($2::date[]) order by id for update""",
            user.id, periods)
        if len(dues) != len(periods) or any(d["status"] != "due" for d in dues):
            raise ValidationFailed("periods: only unpaid months can be paid")
        due_ids = [d["id"] for d in dues]
        reused = await _reusable_order(con, user.id, due_ids, int(await get_settings_store(request).get(
            "payment_order_ttl_s", con)))
        if reused is not None:
            return await _order_out(request, con, user.id, reused, periods, config.razorpay_key_id)
        amount = sum(d["amount_paise"] for d in dues)
        order_id = await con.fetchval(
            """insert into public.payment_orders (student_id, amount_paise, currency, status, created_at)
               values ($1, $2, $3, 'created', $4) returning id""", user.id, amount, rules.currency, clock.now())
        await con.executemany("insert into public.payment_order_dues (order_id, due_id) values ($1, $2)",
                              [(order_id, d) for d in due_ids])
        notes = {"student_id": str(user.id), "order_id": str(order_id),
                 "periods": ",".join(p.strftime("%Y-%m") for p in periods)}
        try:
            placed = await get_payment_provider(request).create_order(amount, rules.currency, order_id.hex, notes)
        except PaymentApiError as exc:
            log.warning("razorpay create_order failed: %s", exc.kind)
            await con.execute("update public.payment_orders set status = 'failed' where id = $1", order_id)
            failure = exc
        else:
            order = await con.fetchrow(
                """update public.payment_orders set provider_order_id = $2 where id = $1
                   returning id, provider_order_id, amount_paise, currency""", order_id, placed.id)
    if failure is not None:
        raise PaymentProviderError() from failure
    return await _order_out(request, con, user.id, order, periods, config.razorpay_key_id)


async def _captured(request: Request, provider_order_id: str, payment_id: str) -> bool:
    """Razorpay says this payment of the order is captured. False while it is not (yet), or when Razorpay
    cannot be asked: the client polls, and the webhook or the reconcile job settles it later."""
    try:
        payments = await get_payment_provider(request).order_payments(provider_order_id)
    except PaymentApiError as exc:
        log.warning("razorpay order_payments failed: %s", exc.kind)
        return False
    return any(p.id == payment_id and p.status == "captured" for p in payments)


@router.post("/me/fees/orders/{order_id}/verify", response_model=MyFees)
async def verify_order(order_id: UUID, body: VerifyIn, request: Request, rules: Rules, user: ApprovedStudent,
                       con: Conn) -> MyFees:
    """Idempotent: an order that is already paid (by an earlier call or the webhook) returns 200. A valid
    signature alone settles nothing: the payment must be captured at Razorpay. Until it is, the body shows
    the months still due and the client polls GET /me/fees."""
    order = await con.fetchrow(
        "select id, provider_order_id, status from public.payment_orders where id = $1 and student_id = $2",
        order_id, user.id)
    if order is None:
        raise NotFound("Payment order not found")
    if order["status"] != "paid":
        key_secret = request.app.state.config.razorpay_key_secret
        if not order["provider_order_id"] or not verify_checkout_signature(
                order["provider_order_id"], body.provider_payment_id, body.signature, key_secret):
            raise ValidationFailed("signature: payment could not be verified")
        if await _captured(request, order["provider_order_id"], body.provider_payment_id):
            await settle_order(con, order_id, body.provider_payment_id, source="checkout", actor_id=user.id)
    return await build_my_fees(con, user.id, rules)


@router.get("/me/fees/receipts/{due_id}", response_model=FeeReceipt)
async def receipt(due_id: UUID, rules: Rules, user: ApprovedStudent, con: Conn) -> FeeReceipt:
    row = await con.fetchrow(
        """select d.id as due_id, coalesce(sp.full_name, u.name, 'Student') as student_name, sp.enrollment_no,
                  r.name as route_name, d.period, d.amount_paise, d.paid_via, o.provider_payment_id,
                  d.cash_receipt_no, d.settled_at
             from public.fee_dues d
             join public.users u on u.id = d.student_id
             left join public.student_profiles sp on sp.user_id = d.student_id
             left join public.routes r on r.id = d.route_id
             left join public.payment_orders o on o.id = d.order_id
            where d.id = $1 and d.student_id = $2 and d.status = 'paid'""", due_id, user.id)
    if row is None:
        raise NotFound("No receipt: this month is not paid")
    return FeeReceipt(**dict(row), currency=rules.currency)


# --- Webhook -------------------------------------------------------------------------------------

def _entity(payload: dict, name: str) -> dict:
    entity = ((payload.get("payload") or {}).get(name) or {}).get("entity")
    return entity if isinstance(entity, dict) else {}


async def _handle_event(con: asyncpg.Connection, event: str, payload: dict) -> None:
    payment = _entity(payload, "payment")
    if event in ("order.paid", "payment.captured"):
        provider_order_id = payment.get("order_id") or _entity(payload, "order").get("id")
        if payment.get("status") != "captured" or not payment.get("id") or not provider_order_id:
            return
        order_id = await con.fetchval(
            "select id from public.payment_orders where provider_order_id = $1", provider_order_id)
        if order_id is not None:
            await settle_order(con, order_id, str(payment["id"]), source="webhook")
    elif event == "payment.failed":
        if payment.get("order_id"):
            await con.execute(
                """update public.payment_orders set status = 'failed'
                    where provider_order_id = $1 and status = 'created'""",
                payment["order_id"])
    elif event == "refund.processed":
        refund = _entity(payload, "refund")
        order = await con.fetchrow(
            "select id, needs_refund from public.payment_orders where provider_payment_id = $1 for update",
            refund.get("payment_id"))
        if order is not None:
            await con.execute("update public.payment_orders set needs_refund = false where id = $1", order["id"])
            # Dues stay paid; a refund the admin did not expect is visible in the audit log for review.
            await write_audit(con, actor_id=None, action="fee.refund", target_type="payment_order",
                              target_id=order["id"],
                              meta={"refund_id": refund.get("id"), "amount_paise": refund.get("amount"),
                                    "was_flagged": order["needs_refund"]})


def _event_summary(event: str, payload: dict) -> dict[str, Any]:
    """What we keep of an event: ids and status only (the full payload carries the payer's email/phone)."""
    payment, refund = _entity(payload, "payment"), _entity(payload, "refund")
    return {"event": event, "order_id": payment.get("order_id") or _entity(payload, "order").get("id"),
            "payment_id": payment.get("id") or refund.get("payment_id"), "refund_id": refund.get("id"),
            "status": payment.get("status") or refund.get("status"), "amount": payment.get("amount")}


@router.post("/payments/razorpay/webhook",
             dependencies=[rate_limit("payment_webhook", per="ip", limit_key="rate_payment_webhook_per_ip")])
async def razorpay_webhook(request: Request, con: Conn) -> dict:
    """Razorpay retries until it gets a 2xx, so verified events we ignore still answer 200. Events may
    repeat or arrive out of order: dedupe on x-razorpay-event-id, and settle_order is idempotent."""
    raw = await request.body()
    if not verify_webhook_signature(raw, request.headers.get("x-razorpay-signature"),
                                    request.app.state.config.razorpay_webhook_secret):
        raise ValidationFailed("signature: webhook could not be verified")
    try:
        payload = json.loads(raw)
    except ValueError as exc:
        raise ValidationFailed("body: invalid JSON") from exc
    if not isinstance(payload, dict):
        raise ValidationFailed("body: invalid event")
    event = str(payload.get("event") or "")
    event_id = request.headers.get("x-razorpay-event-id") or "sha256:" + hashlib.sha256(raw).hexdigest()
    async with con.transaction():  # one unit: a failed handler rolls back the dedupe row, Razorpay retries
        fresh = await con.fetchval(
            """insert into public.payment_events (event_id, event, payload) values ($1, $2, $3)
               on conflict (event_id) do nothing returning event_id""",
            event_id, event, _event_summary(event, payload))
        if fresh is None:
            return {"status": "duplicate"}
        await _handle_event(con, event, payload)
    return {"status": "ok"}
