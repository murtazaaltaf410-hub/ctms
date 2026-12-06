"""Fee jobs (ADR-12, plan Phase 3).

fee_dues        every `fee_dues_interval_s`: this month's due for every approved student whose route has
                a fee (idempotent; skipped while payments are disabled).
fee_reminders   every `fee_reminder_interval_s`, only between `fee_reminder_hour_from` and `_to` (campus
                time): one push per unpaid month and stage. Stages (fee_dues.reminder_stage): 1 on the due
                day, 2 `fee_reminder_lead_days` before the grace ends, 3 once it is overdue. A month that is
                already further along gets only its current stage (one push, not three). The tag
                `fee-<period>` makes a later reminder replace the earlier one on the phone.
fee_reconcile   every `fee_reconcile_interval_s`: orders with a Razorpay order id that are `created`,
                `expired` or `failed` and between `fee_reconcile_min_age_s` and `fee_reconcile_max_age_s`
                old are looked up at Razorpay; a captured payment settles the order (a backup for the
                checkout callback and the webhook, and for a payment captured after the order expired or
                a payment on it failed). `created` orders older than `payment_order_ttl_s` with no
                captured payment, or whose lookup fails (a Razorpay outage does not stall expiry; a later
                capture is still found while the order is younger than the max age), ones older than the
                max age, and ones that never got a Razorpay order id, become `expired`.
"""

from __future__ import annotations

import logging
from datetime import date, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from app import clock
from app.integrations.razorpay_api import PaymentApiError, payment_provider_for
from app.jobs import register_job
from app.live.conn import live_conn
from app.modules.buscard.service import local_today
from app.modules.fees.service import (
    FeeRules,
    due_on,
    ensure_dues,
    grace_end,
    load_rules,
    month_start,
    period_label,
    settle_order,
    today_for,
)
from app.push import PushJob, get_push

log = logging.getLogger("ctms.jobs.fees")

OVERDUE_STAGE = 3


async def fee_dues_tick(app: Any) -> int:
    """One pass; returns how many dues were created."""
    async with live_conn(app) as con:
        rules = await load_rules(app.state.settings_store, con)
        if not rules.enabled:
            return 0
        created = await ensure_dues(con, None, month_start(today_for(rules)), rules)
    if created:
        log.info("fee dues created: %d", created)
    return created


def reminder_stage(period: date, rules: FeeRules, approved: date | None, today: date, lead_days: int) -> int:
    end = grace_end(period, rules, approved)
    if today > end:
        return OVERDUE_STAGE
    if today >= end - timedelta(days=lead_days):
        return 2
    if today >= due_on(period, rules, approved):
        return 1
    return 0


def reminder_text(stage: int, period: date, end: date) -> tuple[str, str]:
    label, by = period_label(period), f"{end.day} {end:%b}"
    if stage == 1:
        return "Transport fee due", f"Transport fee for {label} is due. Please pay by {by}."
    if stage == 2:
        return "Transport fee reminder", f"Transport fee for {label} is still unpaid. The grace period ends on {by}."
    return ("Transport fee overdue",
            f"Transport fee for {label} is overdue. Your bus card shows FEE OVERDUE until it is paid.")


async def fee_reminders_tick(app: Any) -> int:
    """One pass; returns how many reminders were queued."""
    store = app.state.settings_store
    now = clock.now()
    sent = 0
    async with live_conn(app) as con:
        rules = await load_rules(store, con)
        if not rules.enabled or rules.start_period is None:
            return 0
        hour = now.astimezone(ZoneInfo(rules.timezone)).hour
        if not int(store.get_cached("fee_reminder_hour_from")) <= hour < int(store.get_cached("fee_reminder_hour_to")):
            return 0
        today = today_for(rules, now)
        lead_days = max(0, int(store.get_cached("fee_reminder_lead_days")))
        rows = await con.fetch(
            """select d.id, d.student_id, d.period, d.reminder_stage,
                      coalesce(sp.approved_at, sp.reviewed_at) as approved_at
                 from public.fee_dues d
                 join public.student_profiles sp on sp.user_id = d.student_id and sp.status = 'approved'
                 join public.users u on u.id = d.student_id and u.active
                where d.status = 'due' and d.period between $1 and $2 and d.reminder_stage < $3
                order by d.period, d.id""",
            rules.start_period, month_start(today), OVERDUE_STAGE)
        for row in rows:
            approved = None if row["approved_at"] is None else local_today(row["approved_at"], rules.timezone)
            stage = reminder_stage(row["period"], rules, approved, today, lead_days)
            if stage <= row["reminder_stage"]:
                continue
            claimed = await con.fetchval(
                """update public.fee_dues set reminder_stage = $2, reminded_at = $3
                    where id = $1 and status = 'due' and reminder_stage < $2 returning id""",
                row["id"], stage, now)
            if claimed is None:
                continue
            title, body = reminder_text(stage, row["period"], grace_end(row["period"], rules, approved))
            tag = f"fee-{row['period'].isoformat()}"
            get_push(app).submit(PushJob(
                title=title, body=body, tag=tag, user_ids=(row["student_id"],),
                data={"type": "fee_reminder", "period": row["period"].isoformat(), "stage": str(stage)}))
            sent += 1
    return sent


async def fee_reconcile_tick(app: Any) -> dict[str, int]:
    """One pass; returns {"settled": n, "expired": n}."""
    store = app.state.settings_store
    now = clock.now()
    ttl = timedelta(seconds=int(store.get_cached("payment_order_ttl_s")))
    min_age = timedelta(seconds=int(store.get_cached("fee_reconcile_min_age_s")))
    max_age = timedelta(seconds=int(store.get_cached("fee_reconcile_max_age_s")))
    counts = {"settled": 0, "expired": 0}

    async def expire(con: Any, order_id: Any) -> None:
        status = await con.execute(
            "update public.payment_orders set status = 'expired' where id = $1 and status = 'created'", order_id)
        counts["expired"] += int(status.rsplit(" ", 1)[-1])

    async with live_conn(app) as con:
        # Never got a Razorpay order id (the process stopped mid-call): nothing to ask Razorpay about.
        status = await con.execute(
            """update public.payment_orders set status = 'expired'
                where status = 'created' and provider_order_id is null and created_at < $1""", now - ttl)
        counts["expired"] += int(status.rsplit(" ", 1)[-1])
        # Expired and failed orders are re-checked too: the student can still complete (or retry) a payment
        # on the Razorpay order after we gave up on it. settle_order marks it paid; needs_refund if the
        # months were settled another way meanwhile.
        orders = await con.fetch(
            """select id, status, provider_order_id, created_at from public.payment_orders
                where provider_order_id is not null and created_at < $1
                  and (status = 'created' or (status in ('expired', 'failed') and created_at >= $2))
                order by created_at""", now - min_age, now - max_age)
        provider = payment_provider_for(app) if orders else None
        for order in orders:
            age = now - order["created_at"]
            open_order = order["status"] == "created"
            if open_order and age > max_age:
                await expire(con, order["id"])
                continue
            try:
                payments = await provider.order_payments(order["provider_order_id"])
            except PaymentApiError as exc:
                log.warning("reconcile: razorpay order_payments failed: %s", exc.kind)
                if open_order and age > ttl:
                    await expire(con, order["id"])
                continue
            captured = next((p for p in payments if p.status == "captured"), None)
            if captured is not None:
                if await settle_order(con, order["id"], captured.id, source="reconcile"):
                    counts["settled"] += 1
            elif open_order and age > ttl:
                await expire(con, order["id"])
    if any(counts.values()):
        log.info("fee reconcile: %s", counts)
    return counts


register_job("fee_dues", fee_dues_tick,
             interval_s=lambda app: float(app.state.settings_store.get_cached("fee_dues_interval_s")))
register_job("fee_reminders", fee_reminders_tick,
             interval_s=lambda app: float(app.state.settings_store.get_cached("fee_reminder_interval_s")))
register_job("fee_reconcile", fee_reconcile_tick,
             interval_s=lambda app: float(app.state.settings_store.get_cached("fee_reconcile_interval_s")))
