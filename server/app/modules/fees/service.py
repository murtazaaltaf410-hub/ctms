"""Student fee dues, card fee status and order settlement (ADR-12, docs/v1/plan-student-payments.md).

Dues are rows, one per student per month (`period` = the 1st, campus-local). `ensure_dues` creates
them idempotently from the approval month, with the amount snapshotted from the route fee at that
moment. `settle_order` is the single place that marks dues paid online; the checkout callback, the
webhook and the reconcile job all call it, and whichever arrives first wins.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime, timedelta
from typing import Literal
from uuid import UUID

import asyncpg

from app import clock
from app.audit import write_audit
from app.modules.buscard.service import local_today
from app.settings_store import SettingsStore

CardFeeStatus = Literal["no_fee", "paid", "due", "overdue"]


@dataclass(frozen=True, slots=True)
class FeeRules:
    enabled: bool
    due_day: int
    grace_days: int
    max_months_ahead: int
    currency: str
    timezone: str
    start_period: date | None = None  # no dues before it; None = no dues at all


async def load_rules(store: SettingsStore, con: asyncpg.Connection) -> FeeRules:
    return FeeRules(
        enabled=bool(await store.get("payments_enabled", con)),
        due_day=min(28, max(1, int(store.get_cached("fee_due_day")))),
        grace_days=max(0, int(store.get_cached("fee_grace_days"))),
        max_months_ahead=max(0, int(store.get_cached("fee_max_months_ahead"))),
        currency=str(store.get_cached("fee_currency")),
        timezone=str(store.get_cached("timezone")),
        start_period=_start_period(store.get_cached("fee_start_period")),
    )


def _start_period(value: object) -> date | None:
    try:
        day = date.fromisoformat(str(value)) if value else None
    except ValueError:
        return None
    return day if day is None or day.day == 1 else None


def today_for(rules: FeeRules, now: datetime | None = None) -> date:
    """Today on the campus calendar (settings `timezone`)."""
    return local_today(now or clock.now(), rules.timezone)


def month_start(day: date) -> date:
    return day.replace(day=1)


def add_months(period: date, n: int) -> date:
    months = period.year * 12 + period.month - 1 + n
    return date(months // 12, months % 12 + 1, 1)


def period_label(period: date) -> str:
    return period.strftime("%b %Y")


def due_on(period: date, rules: FeeRules, approved: date | None) -> date:
    """The day a due falls due: `fee_due_day` of its month, or the approval day in the approval month
    when that is later."""
    day = period + timedelta(days=rules.due_day - 1)
    if approved is not None and month_start(approved) == period and approved > day:
        day = approved
    return day


def grace_end(period: date, rules: FeeRules, approved: date | None) -> date:
    """Last day a due may stay unpaid before it is overdue."""
    return due_on(period, rules, approved) + timedelta(days=rules.grace_days)


async def approved_on(con: asyncpg.Connection, student_id: UUID, rules: FeeRules) -> date | None:
    at = await con.fetchval(
        "select coalesce(approved_at, reviewed_at) from public.student_profiles where user_id = $1", student_id)
    return None if at is None else local_today(at, rules.timezone)


async def ensure_dues(con: asyncpg.Connection, student_id: UUID | None, upto_period: date,
                      rules: FeeRules) -> int:
    """Create the missing monthly dues of an approved student (None = every approved student) from the
    approval month (never before `fee_start_period`) up to `upto_period` at the current route fee.
    Nothing while fee_start_period is unset or for a route without a fee; existing rows are never
    changed. Returns how many rows were created."""
    if rules.start_period is None:
        return 0
    status = await con.execute(
        """insert into public.fee_dues (student_id, period, route_id, amount_paise)
           select sp.user_id, gs.period::date, sp.route_id, r.monthly_fee_paise
             from public.student_profiles sp
             join public.routes r on r.id = sp.route_id
             cross join lateral generate_series(
                 greatest(date_trunc('month', coalesce(sp.approved_at, sp.reviewed_at, sp.created_at)
                                     at time zone $3), $4::date::timestamp),
                 $2::date::timestamp, interval '1 month') as gs(period)
            where ($1::uuid is null or sp.user_id = $1) and sp.status = 'approved'
              and r.monthly_fee_paise is not null
           on conflict (student_id, period) do nothing""",
        student_id, upto_period, rules.timezone, rules.start_period)
    return int(status.rsplit(" ", 1)[-1])


async def route_fee(con: asyncpg.Connection, student_id: UUID) -> int | None:
    return await con.fetchval(
        """select r.monthly_fee_paise from public.student_profiles sp
             join public.routes r on r.id = sp.route_id where sp.user_id = $1""", student_id)


@dataclass(frozen=True, slots=True)
class FeeSnapshot:
    """What the bus card and a card scan show about a student's fees."""

    status: CardFeeStatus
    unpaid_since: date | None = None     # the oldest unpaid period
    overdue_since: date | None = None    # first overdue day (day after grace ends) of the oldest overdue due
    months_unpaid: int = 0
    outstanding_paise: int = 0


async def fee_snapshot(con: asyncpg.Connection, student_id: UUID, today: date, rules: FeeRules) -> FeeSnapshot:
    """Card fee status: no_fee (payments off, fee_start_period unset, or no fee and nothing owed) | paid |
    due (every unpaid due inside its grace) | overdue. Only dues from fee_start_period up to this month
    count; months paid ahead are not owed yet."""
    if not rules.enabled or rules.start_period is None:
        return FeeSnapshot("no_fee")
    unpaid = await con.fetch(
        """select period, amount_paise from public.fee_dues
            where student_id = $1 and status = 'due' and period between $3 and $2 order by period""",
        student_id, month_start(today), rules.start_period)
    if not unpaid:
        return FeeSnapshot("paid" if await route_fee(con, student_id) is not None else "no_fee")
    approved = await approved_on(con, student_id, rules)
    overdue = [row["period"] for row in unpaid if today > grace_end(row["period"], rules, approved)]
    return FeeSnapshot(
        status="overdue" if overdue else "due",
        unpaid_since=unpaid[0]["period"],
        overdue_since=grace_end(overdue[0], rules, approved) + timedelta(days=1) if overdue else None,
        months_unpaid=len(unpaid),
        outstanding_paise=sum(row["amount_paise"] for row in unpaid),
    )


async def card_fee_status(con: asyncpg.Connection, student_id: UUID, today: date,
                          rules: FeeRules) -> CardFeeStatus:
    return (await fee_snapshot(con, student_id, today, rules)).status


async def settle_order(con: asyncpg.Connection, order_id: UUID, provider_payment_id: str, *, source: str,
                       actor_id: UUID | None = None) -> bool:
    """Mark an order paid (paid_via razorpay) and its still-unpaid dues paid. `source` (checkout, webhook,
    reconcile) is only audited. Idempotent: False when it was already paid.
    A linked due that was already paid or waived (e.g. cash recorded meanwhile) flags needs_refund."""
    async with con.transaction():
        order = await con.fetchrow(
            "select id, student_id, status, amount_paise from public.payment_orders where id = $1 for update",
            order_id)
        if order is None or order["status"] == "paid":
            return False
        now = clock.now()
        linked = [r["due_id"] for r in await con.fetch(
            "select due_id from public.payment_order_dues where order_id = $1 order by due_id", order_id)]
        await con.execute("select id from public.fee_dues where id = any($1::uuid[]) order by id for update", linked)
        settled = await con.fetch(
            """update public.fee_dues set status = 'paid', paid_via = 'razorpay', order_id = $2, settled_at = $3
                where id = any($1::uuid[]) and status = 'due' returning id""",
            linked, order_id, now)
        needs_refund = len(settled) < len(linked)
        await con.execute(
            """update public.payment_orders
                  set status = 'paid', provider_payment_id = $2, paid_at = $3, needs_refund = $4
                where id = $1""",
            order_id, provider_payment_id, now, needs_refund)
        await write_audit(con, actor_id=actor_id, action="fee.paid", target_type="payment_order",
                          target_id=order_id,
                          meta={"student_id": str(order["student_id"]), "source": source,
                                "amount_paise": order["amount_paise"], "dues": len(linked),
                                "settled": len(settled), "needs_refund": needs_refund})
    return True


async def current_fee_snapshot(con: asyncpg.Connection, student_id: UUID, store: SettingsStore) -> FeeSnapshot:
    """The student's fee snapshot today, after creating any missing dues (the hourly job may not have
    reached this student yet). no_fee while payments are disabled."""
    rules = await load_rules(store, con)
    if not rules.enabled:
        return FeeSnapshot("no_fee")
    today = today_for(rules)
    await ensure_dues(con, student_id, month_start(today), rules)
    return await fee_snapshot(con, student_id, today, rules)
