"""Fee jobs (ADR-12, plan Phase 3): fee_dues idempotency, reminder stages (once each, only inside the allowed
hours, campus time) and reconcile (settles captured payments, expires stale orders). Ticks are called
directly with the per-test connection (`live_app`) and the fake push sender."""
# ruff: noqa: F811  (pytest fixtures imported from the helper modules)

from __future__ import annotations

from datetime import UTC, datetime, timedelta

import pytest

from app.integrations.razorpay_api import PaymentApiError
from app.jobs.fees import fee_dues_tick, fee_reconcile_tick, fee_reminders_tick, reminder_stage
from app.push import get_push
from tests.admin_helpers import insert_route
from tests.alerts_support import push  # noqa: F401
from tests.fees_support import (  # noqa: F401  (fixtures)
    DEC,
    FEE,
    NOV,
    NOW,
    RULES,
    config_overrides,
    frozen,
    order,
    provider,
    route,
    student,
)
from tests.tracking_support import live_app  # noqa: F401

NOV_20 = datetime(2026, 11, 20, 5, 0, tzinfo=UTC)


def ist(day: int, hour: int, minute: int = 0, month: int = 12) -> datetime:
    """A campus (IST, UTC+5:30) time in Dec 2026 as UTC."""
    return datetime(2026, month, day, hour, minute, tzinfo=UTC) - timedelta(hours=5, minutes=30)


# --- fee_dues --------------------------------------------------------------------------------------

async def test_fee_dues_job_is_idempotent(live_app, con, student):
    s1, _ = await student(1, approved_at=NOV_20)
    s2, _ = await student(2)
    await student(3, profile="pending")
    free_route = await insert_route(con, name="Free")
    s4, _ = await student(4)
    await con.execute("update public.student_profiles set route_id = $2 where user_id = $1", s4, free_route)

    assert await fee_dues_tick(live_app) == 3   # s1: Nov + Dec, s2: Dec
    assert await fee_dues_tick(live_app) == 0
    rows = await con.fetch("select student_id, period from public.fee_dues order by student_id, period")
    assert sorted((r["student_id"], r["period"]) for r in rows) == sorted([(s1, NOV), (s1, DEC), (s2, DEC)])


@pytest.mark.parametrize("config_overrides", [{"fee_start_period": "2026-10-01"}])
async def test_fee_dues_job_skipped_while_disabled(live_app, con, student):
    await student()
    assert await fee_dues_tick(live_app) == 0
    assert await con.fetchval("select count(*) from public.fee_dues") == 0


# --- fee_reminders ---------------------------------------------------------------------------------------

def test_reminder_stage_boundaries():
    # Dec due: due on 1 Dec, grace to 11 Dec, "grace ending" 3 days before.
    stages = [reminder_stage(DEC, RULES, None, DEC.replace(day=d), 3) for d in (1, 7, 8, 11, 12)]
    assert stages == [1, 1, 2, 2, 3]
    assert reminder_stage(DEC, RULES, DEC.replace(day=4), DEC.replace(day=3), 3) == 0  # approved 4 Dec


async def test_reminder_stages_fire_once_each(live_app, con, student, push, frozen):
    uid, _ = await student(approved_at=NOV_20)
    await con.execute("insert into public.push_tokens (user_id, token, platform) values ($1, 'stu-tok', 'android')",
                      uid)
    dispatcher = get_push(live_app)
    assert await fee_dues_tick(live_app) == 2   # the reminder job only reminds; dues come from fee_dues

    async def tick() -> list:
        before = len(push.sent)
        await fee_reminders_tick(live_app)
        await dispatcher.drain(live_app)
        return push.sent[before:]

    # 5 Dec 11:30: Nov is past its grace (one "overdue" push, not three); Dec is on its due day.
    first = await tick()
    assert sorted((m.tag, m.data["stage"]) for m in first) == [("fee-2026-11-01", "3"), ("fee-2026-12-01", "1")]
    assert all(m.token == "stu-tok" and m.data["type"] == "fee_reminder" for m in first)
    nov_msg = next(m for m in first if m.tag == "fee-2026-11-01")
    assert nov_msg.title == "Transport fee overdue" and "Nov 2026" in nov_msg.body
    dec_msg = next(m for m in first if m.tag == "fee-2026-12-01")
    assert dec_msg.body == "Transport fee for Dec 2026 is due. Please pay by 11 Dec."
    assert await tick() == []
    stages = dict(await con.fetch("select period, reminder_stage from public.fee_dues where student_id = $1", uid))
    assert stages == {NOV: 3, DEC: 1}
    assert await con.fetchval("select reminded_at from public.fee_dues where period = $1", DEC) == NOW

    frozen.current = ist(8, 10)          # 3 days before the grace ends (11 Dec)
    [ending] = await tick()
    assert (ending.tag, ending.data["stage"], ending.title) == ("fee-2026-12-01", "2", "Transport fee reminder")
    assert await tick() == []

    frozen.current = ist(12, 21)         # overdue, but 21:00 is outside the allowed hours
    assert await tick() == []
    frozen.current = ist(13, 8, 59)
    assert await tick() == []
    frozen.current = ist(13, 9)
    [overdue] = await tick()
    assert (overdue.tag, overdue.data["stage"]) == ("fee-2026-12-01", "3")
    assert await tick() == []


async def test_no_reminder_for_paid_or_disabled(live_app, con, student, push, frozen):
    uid, _ = await student()
    await con.execute("insert into public.push_tokens (user_id, token, platform) values ($1, 'stu-tok', 'android')",
                      uid)
    await fee_dues_tick(live_app)
    await con.execute("update public.fee_dues set status = 'paid', paid_via = 'cash' where student_id = $1", uid)
    assert await fee_reminders_tick(live_app) == 0
    await con.execute("update public.fee_dues set status = 'due', paid_via = null where student_id = $1", uid)
    await con.execute("insert into public.settings (key, value) values ('payments_enabled', 'false')")
    live_app.state.settings_store.invalidate()
    assert await fee_reminders_tick(live_app) == 0
    await get_push(live_app).drain(live_app)
    assert push.sent == []


# --- fee_reconcile -------------------------------------------------------------------------------------

async def order_status(con, order_id) -> str:
    return await con.fetchval("select status from public.payment_orders where id = $1", order_id)


async def test_reconcile_settles_captured_and_expires_stale(live_app, client, con, student, provider, frozen):
    _, h1 = await student(1)
    _, h2 = await student(2)
    paid = (await order(client, h1, [DEC])).json()
    stale = (await order(client, h2, [DEC])).json()
    provider.pay(paid["provider_order_id"], "pay_rec", FEE)

    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 0}
    assert provider.lookups == []                   # younger than fee_reconcile_min_age_s: not asked yet
    frozen.advance(180)
    assert await fee_reconcile_tick(live_app) == {"settled": 1, "expired": 0}
    assert await order_status(con, paid["order_id"]) == "paid"
    assert await order_status(con, stale["order_id"]) == "created"   # unpaid but within the TTL
    assert await con.fetchval(
        "select meta ->> 'source' from public.audit_log where action = 'fee.paid'") == "reconcile"
    dues = dict(await con.fetch("select d.student_id, d.status from public.fee_dues d"))
    assert sorted(dues.values()) == ["due", "paid"]

    frozen.advance(1800)
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 1}
    assert await order_status(con, stale["order_id"]) == "expired"


async def test_reconcile_expires_past_ttl_while_razorpay_is_down(live_app, client, con, student, provider, frozen):
    _, headers = await student()
    placed = (await order(client, headers, [DEC])).json()
    provider.fail = PaymentApiError("timeout", "Razorpay timed out")
    frozen.advance(600)
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 0}   # within the TTL: try later
    assert await order_status(con, placed["order_id"]) == "created"
    frozen.advance(1500)
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 1}   # an outage does not stall expiry
    assert await order_status(con, placed["order_id"]) == "expired"


async def test_reconcile_settles_late_capture_on_expired_or_failed_order(live_app, client, con, student, provider,
                                                                          frozen):
    s1, h1 = await student(1)
    s2, h2 = await student(2)
    s3, h3 = await student(3)
    expired = (await order(client, h1, [DEC])).json()
    failed = (await order(client, h2, [DEC])).json()
    cash = (await order(client, h3, [DEC])).json()
    frozen.advance(2000)
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 3}
    await con.execute("update public.payment_orders set status = 'failed' where id = $1", failed["order_id"])
    await con.execute("update public.fee_dues set status = 'paid', paid_via = 'cash' where student_id = $1", s3)
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 0}   # nothing captured: stay put

    for placed, pay_id in ((expired, "pay_late1"), (failed, "pay_late2"), (cash, "pay_late3")):
        provider.pay(placed["provider_order_id"], pay_id, FEE)
    assert await fee_reconcile_tick(live_app) == {"settled": 3, "expired": 0}
    flags = dict(await con.fetch("select id, needs_refund from public.payment_orders where status = 'paid'"))
    assert {str(k): v for k, v in flags.items()} == {
        expired["order_id"]: False, failed["order_id"]: False, cash["order_id"]: True}  # cash came first
    dues = dict(await con.fetch("select student_id, paid_via from public.fee_dues"))
    assert dues == {s1: "razorpay", s2: "razorpay", s3: "cash"}
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 0}   # paid orders are not asked again


async def test_reconcile_ignores_expired_orders_past_max_age(live_app, client, con, student, provider, frozen):
    _, headers = await student()
    placed = (await order(client, headers, [DEC])).json()
    await con.execute("update public.payment_orders set status = 'expired', created_at = $2 where id = $1",
                      placed["order_id"], NOW - timedelta(days=2))
    provider.pay(placed["provider_order_id"], "pay_ancient", FEE)
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 0}
    assert provider.lookups == []
    assert await order_status(con, placed["order_id"]) == "expired"


async def test_reconcile_expires_orders_without_razorpay_id_or_too_old(live_app, client, con, student, provider,
                                                                         frozen):
    uid, headers = await student()
    orphan = await con.fetchval(
        """insert into public.payment_orders (student_id, amount_paise, status, created_at)
           values ($1, $2, 'created', $3) returning id""", uid, FEE, NOW - timedelta(seconds=1801))
    young_orphan = await con.fetchval(
        """insert into public.payment_orders (student_id, amount_paise, status, created_at)
           values ($1, $2, 'created', $3) returning id""", uid, FEE, NOW - timedelta(seconds=600))
    ancient = (await order(client, headers, [DEC])).json()
    await con.execute("update public.payment_orders set created_at = $2 where id = $1",
                      ancient["order_id"], NOW - timedelta(days=2))
    assert await fee_reconcile_tick(live_app) == {"settled": 0, "expired": 2}
    assert await order_status(con, orphan) == "expired"
    assert await order_status(con, young_orphan) == "created"
    assert await order_status(con, ancient["order_id"]) == "expired"
    assert provider.lookups == []                   # none of them needed Razorpay
