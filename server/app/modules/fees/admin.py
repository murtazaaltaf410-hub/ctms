"""Admin fee management (ADR-12, plan Phase 3). All 404 while `payments_enabled` is false.

GET  /admin/fees?period&status&route_id      cursor list of dues with student, route and bus
GET  /admin/fees/summary?period               per route: expected, collected online/cash, waived, outstanding;
                                              plus the start month and routes with students but no fee
GET  /admin/students/{id}/fees                one student's dues and card fee status
POST /admin/fees/{due_id}/cash {receipt_no}   paid at the office (409 ALREADY_PAID unless still due)
POST /admin/fees/{due_id}/waive {note}        waived (409 ALREADY_PAID unless still due)
POST /admin/fees/{due_id}/reopen {note}       undo cash or waived; online payments are refunded in Razorpay
GET  /admin/payments?needs_refund&status      orders, e.g. those paid for months already settled
POST /admin/payments/{id}/refund-done         clear the needs_refund flag after refunding in the dashboard

Every change is audited (fee.cash, fee.waive, fee.reopen, fee.refund_done).
"""

from __future__ import annotations

from datetime import date, datetime
from typing import Annotated, Any
from uuid import UUID

import asyncpg
from fastapi import APIRouter, Query, Request

from app import clock
from app.audit import write_audit
from app.db import Conn
from app.errors import AlreadyPaid, NotFound, ValidationFailed
from app.modules.admin.common import AdminUser, Cursor, Limit, decode_cursor, page_limit, paginate
from app.modules.buscard.service import local_today
from app.modules.fees.router import Rules
from app.modules.fees.schemas import (
    AdminDueOut,
    AdminDuePage,
    AdminPaymentOut,
    AdminPaymentPage,
    CashIn,
    DueStatus,
    FeeSummary,
    NoteIn,
    RouteFeeTotals,
    RouteWithoutFee,
    StudentFees,
)
from app.modules.fees.service import (
    FeeRules,
    ensure_dues,
    fee_snapshot,
    grace_end,
    month_start,
    route_fee,
    today_for,
)

router = APIRouter(tags=["admin: fees"])

_DUE_SELECT = """
select d.id, d.student_id, coalesce(sp.full_name, u.name, 'Student') as student_name, sp.enrollment_no,
       d.route_id, r.name as route_name, b.label as bus_label, d.period, d.amount_paise, d.status, d.paid_via,
       d.cash_receipt_no, d.note, d.recorded_by, d.order_id, d.settled_at, d.created_at,
       coalesce(sp.approved_at, sp.reviewed_at) as approved_at
  from public.fee_dues d
  join public.users u on u.id = d.student_id
  left join public.student_profiles sp on sp.user_id = d.student_id
  left join public.routes r on r.id = d.route_id
  left join public.buses b on b.id = sp.bus_id
"""


def _is_overdue(row: Any, rules: FeeRules, today: date) -> bool:
    approved = row["approved_at"]
    approved_day = None if approved is None else local_today(approved, rules.timezone)
    return row["status"] == "due" and today > grace_end(row["period"], rules, approved_day)


def _due_out(row: asyncpg.Record, rules: FeeRules, today: date) -> AdminDueOut:
    data = {k: v for k, v in dict(row).items() if k != "approved_at"}
    return AdminDueOut(**data, overdue=_is_overdue(row, rules, today))


def _period(value: date | None, rules: FeeRules) -> date:
    if value is None:
        return month_start(today_for(rules))
    if value.day != 1:
        raise ValidationFailed("period: must be the 1st of a month")
    return value


def _note(text: str | None) -> str | None:
    return text.strip() or None if text is not None else None


# --- Dues ----------------------------------------------------------------------------------------------

@router.get("/admin/fees", response_model=AdminDuePage)
async def list_dues(
    request: Request, rules: Rules, user: AdminUser, con: Conn, cursor: Cursor = None, limit: Limit = None,
    period: Annotated[date | None, Query(description="1st of a month")] = None,
    status: Annotated[DueStatus | None, Query()] = None,
    route_id: UUID | None = None,
) -> AdminDuePage:
    if period is not None:
        _period(period, rules)
    today = today_for(rules)
    await ensure_dues(con, None, month_start(today), rules)
    n = page_limit(request, limit)
    after = decode_cursor(cursor)
    rows = await con.fetch(
        _DUE_SELECT + """
        where ($1::date is null or d.period = $1) and ($2::text is null or d.status = $2)
          and ($3::uuid is null or d.route_id = $3)
          and ($4::timestamptz is null or (d.created_at, d.id) > ($4, $5))
        order by d.created_at, d.id limit $6""",
        period, status, route_id, after[0] if after else None, after[1] if after else None, n + 1)
    page, next_cursor = paginate(rows, n, "created_at")
    return AdminDuePage(items=[_due_out(r, rules, today) for r in page], next_cursor=next_cursor)


@router.get("/admin/fees/summary", response_model=FeeSummary)
async def fee_summary(rules: Rules, user: AdminUser, con: Conn,
                      period: Annotated[date | None, Query(description="1st of a month; default this month")] = None,
                      ) -> FeeSummary:
    month = _period(period, rules)
    today = today_for(rules)
    await ensure_dues(con, None, month_start(today), rules)
    rows = await con.fetch(
        """select d.route_id, r.name as route_name,
                  coalesce(sum(d.amount_paise), 0) as expected_paise,
                  coalesce(sum(d.amount_paise) filter (where d.status = 'paid' and d.paid_via = 'razorpay'), 0)
                    as collected_online_paise,
                  coalesce(sum(d.amount_paise) filter (where d.status = 'paid' and d.paid_via = 'cash'), 0)
                    as collected_cash_paise,
                  coalesce(sum(d.amount_paise) filter (where d.status = 'waived'), 0) as waived_paise,
                  coalesce(sum(d.amount_paise) filter (where d.status = 'due'), 0) as outstanding_paise
             from public.fee_dues d left join public.routes r on r.id = d.route_id
            where d.period = $1
            group by d.route_id, r.name order by r.name nulls last, d.route_id""", month)
    unpaid = await con.fetch(
        """select d.route_id, d.period, d.status, coalesce(sp.approved_at, sp.reviewed_at) as approved_at
             from public.fee_dues d left join public.student_profiles sp on sp.user_id = d.student_id
            where d.period = $1 and d.status = 'due'""", month)
    overdue: dict[UUID | None, int] = {}
    for row in unpaid:
        if _is_overdue(row, rules, today):
            overdue[row["route_id"]] = overdue.get(row["route_id"], 0) + 1
    routes = [RouteFeeTotals(**dict(r), overdue_count=overdue.get(r["route_id"], 0)) for r in rows]
    sums = {key: sum(getattr(r, key) for r in routes) for key in (
        "expected_paise", "collected_online_paise", "collected_cash_paise", "waived_paise", "outstanding_paise",
        "overdue_count")}
    return FeeSummary(
        period=month, currency=rules.currency, routes=routes,
        totals=RouteFeeTotals(route_id=None, route_name=None, **sums),
        needs_refund_count=await con.fetchval(
            "select count(*) from public.payment_orders where needs_refund"),
        start_period=rules.start_period,
        routes_without_fee=[RouteWithoutFee(**dict(r)) for r in await con.fetch(
            """select r.id as route_id, r.name as route_name, count(*) as student_count
                 from public.student_profiles sp join public.routes r on r.id = sp.route_id
                where sp.status = 'approved' and r.monthly_fee_paise is null
                group by r.id, r.name order by r.name""")],
    )


@router.get("/admin/students/{student_id}/fees", response_model=StudentFees)
async def student_fees(student_id: UUID, rules: Rules, user: AdminUser, con: Conn) -> StudentFees:
    if not await con.fetchval("select exists(select 1 from public.users where id = $1 and role = 'student')",
                              student_id):
        raise NotFound("Student not found")
    today = today_for(rules)
    await ensure_dues(con, student_id, month_start(today), rules)
    snap = await fee_snapshot(con, student_id, today, rules)
    rows = await con.fetch(_DUE_SELECT + " where d.student_id = $1 order by d.period desc", student_id)
    return StudentFees(
        student_id=student_id, fee_status=snap.status, currency=rules.currency,
        monthly_fee_paise=await route_fee(con, student_id), unpaid_since=snap.unpaid_since,
        overdue_since=snap.overdue_since, months_unpaid=snap.months_unpaid,
        outstanding_paise=snap.outstanding_paise, dues=[_due_out(r, rules, today) for r in rows])


async def _lock_due(con: asyncpg.Connection, due_id: UUID) -> asyncpg.Record:
    row = await con.fetchrow(
        "select id, student_id, period, amount_paise, status, paid_via from public.fee_dues where id = $1 for update",
        due_id)
    if row is None:
        raise NotFound("Fee due not found")
    return row


async def _load_due(con: asyncpg.Connection, due_id: UUID, rules: FeeRules) -> AdminDueOut:
    return _due_out(await con.fetchrow(_DUE_SELECT + " where d.id = $1", due_id), rules, today_for(rules))


def _audit_meta(due: asyncpg.Record, **extra: Any) -> dict[str, Any]:
    return {"student_id": str(due["student_id"]), "period": due["period"].isoformat(),
            "amount_paise": due["amount_paise"], **extra}


@router.post("/admin/fees/{due_id}/cash", response_model=AdminDueOut)
async def record_cash(due_id: UUID, body: CashIn, rules: Rules, user: AdminUser, con: Conn) -> AdminDueOut:
    receipt_no = body.receipt_no.strip()
    if not receipt_no:
        raise ValidationFailed("receipt_no: required")
    async with con.transaction():
        due = await _lock_due(con, due_id)
        if due["status"] != "due":
            raise AlreadyPaid()
        await con.execute(
            """update public.fee_dues set status = 'paid', paid_via = 'cash', cash_receipt_no = $2, note = $3,
                                          recorded_by = $4, settled_at = $5
                where id = $1""", due_id, receipt_no, _note(body.note), user.id, clock.now())
        await write_audit(con, actor_id=user.id, action="fee.cash", target_type="fee_due", target_id=due_id,
                          meta=_audit_meta(due, receipt_no=receipt_no))
    return await _load_due(con, due_id, rules)


@router.post("/admin/fees/{due_id}/waive", response_model=AdminDueOut)
async def waive(due_id: UUID, body: NoteIn, rules: Rules, user: AdminUser, con: Conn) -> AdminDueOut:
    note = _note(body.note)
    if note is None:
        raise ValidationFailed("note: required")
    async with con.transaction():
        due = await _lock_due(con, due_id)
        if due["status"] != "due":
            raise AlreadyPaid()
        await con.execute(
            """update public.fee_dues set status = 'waived', paid_via = null, note = $2, recorded_by = $3,
                                          settled_at = $4
                where id = $1""", due_id, note, user.id, clock.now())
        await write_audit(con, actor_id=user.id, action="fee.waive", target_type="fee_due", target_id=due_id,
                          meta=_audit_meta(due))
    return await _load_due(con, due_id, rules)


@router.post("/admin/fees/{due_id}/reopen", response_model=AdminDueOut)
async def reopen(due_id: UUID, body: NoteIn, rules: Rules, user: AdminUser, con: Conn) -> AdminDueOut:
    """Undo a cash payment or a waiver: the month is due again (and reminders start over)."""
    note = _note(body.note)
    if note is None:
        raise ValidationFailed("note: required")
    async with con.transaction():
        due = await _lock_due(con, due_id)
        if due["status"] == "due":
            raise ValidationFailed("due_id: this month is neither paid nor waived")
        if due["paid_via"] == "razorpay":
            raise AlreadyPaid("Paid online: refund it in the Razorpay dashboard; it cannot be reopened here")
        await con.execute(
            """update public.fee_dues set status = 'due', paid_via = null, cash_receipt_no = null, settled_at = null,
                                          note = $2, recorded_by = $3, reminder_stage = 0, reminded_at = null
                where id = $1""", due_id, note, user.id)
        await write_audit(con, actor_id=user.id, action="fee.reopen", target_type="fee_due", target_id=due_id,
                          meta=_audit_meta(due, was=due["status"], paid_via=due["paid_via"]))
    return await _load_due(con, due_id, rules)


# --- Payment orders ------------------------------------------------------------------------------------

_PAYMENT_SELECT = """
select o.id, o.student_id, coalesce(sp.full_name, u.name, 'Student') as student_name, sp.enrollment_no,
       o.amount_paise, o.currency, o.status, o.provider_order_id, o.provider_payment_id, o.needs_refund,
       o.created_at, o.paid_at,
       coalesce((select array_agg(d.period order by d.period) from public.payment_order_dues pod
                   join public.fee_dues d on d.id = pod.due_id where pod.order_id = o.id), '{}') as periods
  from public.payment_orders o
  join public.users u on u.id = o.student_id
  left join public.student_profiles sp on sp.user_id = o.student_id
"""


@router.get("/admin/payments", response_model=AdminPaymentPage)
async def list_payments(
    request: Request, rules: Rules, user: AdminUser, con: Conn, cursor: Cursor = None, limit: Limit = None,
    needs_refund: bool | None = None,
    status: Annotated[str | None, Query(pattern="^(created|paid|failed|expired)$")] = None,
    student_id: UUID | None = None,
) -> AdminPaymentPage:
    n = page_limit(request, limit)
    after: tuple[datetime, UUID] | None = decode_cursor(cursor)
    rows = await con.fetch(
        _PAYMENT_SELECT + """
        where ($1::bool is null or o.needs_refund = $1) and ($2::text is null or o.status = $2)
          and ($3::uuid is null or o.student_id = $3)
          and ($4::timestamptz is null or (o.created_at, o.id) > ($4, $5))
        order by o.created_at, o.id limit $6""",
        needs_refund, status, student_id, after[0] if after else None, after[1] if after else None, n + 1)
    page, next_cursor = paginate(rows, n, "created_at")
    return AdminPaymentPage(items=[AdminPaymentOut(**dict(r)) for r in page], next_cursor=next_cursor)


@router.post("/admin/payments/{order_id}/refund-done", response_model=AdminPaymentOut)
async def refund_done(order_id: UUID, rules: Rules, user: AdminUser, con: Conn) -> AdminPaymentOut:
    async with con.transaction():
        order = await con.fetchrow(
            "select id, student_id, amount_paise, needs_refund from public.payment_orders where id = $1 for update",
            order_id)
        if order is None:
            raise NotFound("Payment not found")
        if not order["needs_refund"]:
            raise ValidationFailed("order_id: this payment is not flagged for a refund")
        await con.execute("update public.payment_orders set needs_refund = false where id = $1", order_id)
        await write_audit(con, actor_id=user.id, action="fee.refund_done", target_type="payment_order",
                          target_id=order_id,
                          meta={"student_id": str(order["student_id"]), "amount_paise": order["amount_paise"]})
    return AdminPaymentOut(**dict(await con.fetchrow(_PAYMENT_SELECT + " where o.id = $1", order_id)))
