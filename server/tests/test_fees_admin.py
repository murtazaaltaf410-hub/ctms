"""Admin fees (ADR-12, plan Phase 3): route fee field, dues list, summary arithmetic, cash / waive / reopen
with audit rows and 409s, a student's fees, and the needs_refund payment list."""
# ruff: noqa: F811  (pytest fixtures imported from the helper modules)

from __future__ import annotations

from datetime import UTC, datetime
from uuid import UUID

import pytest

from tests.admin_helpers import admin, err, fake_routes, insert_route  # noqa: F401
from tests.fees_support import (  # noqa: F401  (fixtures)
    API,
    DEC,
    FEE,
    NOV,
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

NOV_20 = datetime(2026, 11, 20, 5, 0, tzinfo=UTC)


async def due_id(con, student_id: UUID, period=DEC) -> UUID:
    return await con.fetchval("select id from public.fee_dues where student_id = $1 and period = $2",
                              student_id, period)


async def audits(con, action: str) -> list:
    return await con.fetch("select actor_id, target_id, meta from public.audit_log where action = $1", action)


# --- Route fee -------------------------------------------------------------------------------------

async def test_route_fee_create_patch_clear(client, con, admin, fake_routes):
    _, headers = await admin()
    resp = await client.post(f"{API}/admin/routes", json={"name": "Fee Route", "monthly_fee_paise": FEE},
                             headers=headers)
    assert resp.status_code == 201, resp.text
    route_id = resp.json()["id"]
    assert resp.json()["monthly_fee_paise"] == FEE
    for bad in (99, 0, -5):
        resp = await client.patch(f"{API}/admin/routes/{route_id}", json={"monthly_fee_paise": bad}, headers=headers)
        assert resp.status_code == 400 and err(resp) == "VALIDATION_ERROR", bad
    resp = await client.patch(f"{API}/admin/routes/{route_id}", json={"monthly_fee_paise": 60000}, headers=headers)
    assert resp.status_code == 200 and resp.json()["monthly_fee_paise"] == 60000
    listed = (await client.get(f"{API}/admin/routes", headers=headers)).json()["items"]
    assert [r["monthly_fee_paise"] for r in listed if r["id"] == route_id] == [60000]
    resp = await client.patch(f"{API}/admin/routes/{route_id}", json={"monthly_fee_paise": None}, headers=headers)
    assert resp.status_code == 200 and resp.json()["monthly_fee_paise"] is None
    assert await con.fetchval("select monthly_fee_paise from public.routes where id = $1", UUID(route_id)) is None
    metas = [a["meta"] for a in await audits(con, "route.update")]
    assert {"fields": ["monthly_fee_paise"], "monthly_fee_paise": None} in metas
    assert (await client.post(f"{API}/admin/routes", json={"name": "No Fee"}, headers=headers)
            ).json()["monthly_fee_paise"] is None


# --- Gating ----------------------------------------------------------------------------------------

@pytest.mark.parametrize("config_overrides", [{}])
async def test_admin_fees_404_while_payments_disabled(client, admin):
    _, headers = await admin()
    for url in ("/admin/fees", "/admin/fees/summary", "/admin/payments"):
        resp = await client.get(f"{API}{url}", headers=headers)
        assert resp.status_code == 404 and err(resp) == "NOT_FOUND", url


async def test_admin_fees_need_admin(client, student):
    _, headers = await student()
    for url in ("/admin/fees", "/admin/fees/summary", "/admin/payments"):
        assert (await client.get(f"{API}{url}", headers=headers)).status_code == 403, url


# --- Cash, waive, reopen --------------------------------------------------------------------------------

async def test_cash_waive_reopen_and_audit(client, con, admin, student):
    admin_id, headers = await admin()
    uid, _ = await student(approved_at=NOV_20)
    resp = await client.get(f"{API}/admin/students/{uid}/fees", headers=headers)  # creates Nov + Dec dues
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["fee_status"] == "overdue" and body["months_unpaid"] == 2 and body["outstanding_paise"] == 2 * FEE
    assert body["unpaid_since"] == "2026-11-01" and body["overdue_since"] == "2026-12-01"
    assert [(d["period"], d["overdue"]) for d in body["dues"]] == [("2026-12-01", False), ("2026-11-01", True)]
    nov, dec = await due_id(con, uid, NOV), await due_id(con, uid, DEC)

    resp = await client.post(f"{API}/admin/fees/{nov}/cash", json={"receipt_no": " R-101 ", "note": "Office"},
                             headers=headers)
    assert resp.status_code == 200, resp.text
    paid = resp.json()
    assert paid["status"] == "paid" and paid["paid_via"] == "cash" and paid["cash_receipt_no"] == "R-101"
    assert paid["recorded_by"] == str(admin_id) and paid["settled_at"] and paid["overdue"] is False
    again = await client.post(f"{API}/admin/fees/{nov}/cash", json={"receipt_no": "R-102"}, headers=headers)
    assert again.status_code == 409 and err(again) == "ALREADY_PAID"
    assert (await client.post(f"{API}/admin/fees/{nov}/waive", json={"note": "x"}, headers=headers)
            ).status_code == 409
    assert (await client.post(f"{API}/admin/fees/{dec}/cash", json={"receipt_no": "  "}, headers=headers)
            ).status_code == 400

    assert (await client.post(f"{API}/admin/fees/{dec}/waive", json={"note": " "}, headers=headers)
            ).status_code == 400
    waived = await client.post(f"{API}/admin/fees/{dec}/waive", json={"note": "Hardship"}, headers=headers)
    assert waived.status_code == 200 and waived.json()["status"] == "waived" and waived.json()["paid_via"] is None
    assert (await client.get(f"{API}/admin/students/{uid}/fees", headers=headers)).json()["fee_status"] == "paid"

    await con.execute("update public.fee_dues set reminder_stage = 3 where id = $1", nov)
    reopened = await client.post(f"{API}/admin/fees/{nov}/reopen", json={"note": "Receipt was void"},
                                 headers=headers)
    assert reopened.status_code == 200, reopened.text
    r = reopened.json()
    assert r["status"] == "due" and r["paid_via"] is None and r["cash_receipt_no"] is None and r["settled_at"] is None
    assert r["note"] == "Receipt was void" and r["overdue"] is True
    assert await con.fetchval("select reminder_stage from public.fee_dues where id = $1", nov) == 0
    not_settled = await client.post(f"{API}/admin/fees/{nov}/reopen", json={"note": "again"}, headers=headers)
    assert not_settled.status_code == 400 and err(not_settled) == "VALIDATION_ERROR"
    assert (await client.post(f"{API}/admin/fees/{dec}/reopen", json={"note": "Not eligible"}, headers=headers)
            ).json()["status"] == "due"

    [cash] = await audits(con, "fee.cash")
    assert cash["actor_id"] == admin_id and cash["target_id"] == str(nov)
    assert cash["meta"] == {"student_id": str(uid), "period": "2026-11-01", "amount_paise": FEE, "receipt_no": "R-101"}
    assert len(await audits(con, "fee.waive")) == 1
    reopens = [a["meta"] for a in await audits(con, "fee.reopen")]
    assert {(m["was"], m["paid_via"]) for m in reopens} == {("paid", "cash"), ("waived", None)}

    missing = await client.post(f"{API}/admin/fees/{UUID(int=5)}/cash", json={"receipt_no": "R"}, headers=headers)
    assert missing.status_code == 404
    assert (await client.get(f"{API}/admin/students/{UUID(int=5)}/fees", headers=headers)).status_code == 404


async def test_reopen_refuses_online_payment(client, con, admin, student, provider):
    _, headers = await admin()
    uid, student_headers = await student()
    placed = (await order(client, student_headers, [DEC])).json()
    assert (await post_webhook(client, paid_event(placed["provider_order_id"], "pay_r"))).status_code == 200
    resp = await client.post(f"{API}/admin/fees/{await due_id(con, uid)}/reopen", json={"note": "x"},
                             headers=headers)
    assert resp.status_code == 409 and err(resp) == "ALREADY_PAID" and "Razorpay" in resp.json()["error"]["message"]


# --- List and summary --------------------------------------------------------------------------------

async def test_list_and_summary_arithmetic(client, con, admin, student, provider):
    _, headers = await admin()
    s1, _ = await student(1, approved_at=NOV_20)
    s2, _ = await student(2, approved_at=NOV_20)
    s3, h3 = await student(3, approved_at=NOV_20)
    s4, _ = await student(4)  # approved 2 Dec, moved to a dearer route
    route2 = await insert_route(con, name="Route Two")
    await con.execute("update public.routes set monthly_fee_paise = 70000 where id = $1", route2)
    await con.execute("update public.student_profiles set route_id = $2 where user_id = $1", s4, route2)

    nov = (await client.get(f"{API}/admin/fees/summary", params={"period": "2026-11-01"}, headers=headers)).json()
    [r1] = nov["routes"]
    assert (r1["expected_paise"], r1["outstanding_paise"], r1["overdue_count"]) == (3 * FEE, 3 * FEE, 3)

    await client.post(f"{API}/admin/fees/{await due_id(con, s1)}/cash", json={"receipt_no": "R-1"}, headers=headers)
    await client.post(f"{API}/admin/fees/{await due_id(con, s2)}/waive", json={"note": "Staff ward"},
                      headers=headers)
    await client.post(f"{API}/admin/fees/{await due_id(con, s3, NOV)}/cash", json={"receipt_no": "R-3"},
                      headers=headers)
    placed = (await order(client, h3, [DEC])).json()
    assert (await post_webhook(client, paid_event(placed["provider_order_id"], "pay_s3"))).status_code == 200

    resp = await client.get(f"{API}/admin/fees/summary", headers=headers)  # default: this month (Dec)
    assert resp.status_code == 200, resp.text
    dec = resp.json()
    assert dec["period"] == "2026-12-01" and dec["currency"] == "INR" and dec["needs_refund_count"] == 0
    by_name = {r["route_name"]: r for r in dec["routes"]}
    assert by_name["Route T"] == {
        "route_id": by_name["Route T"]["route_id"], "route_name": "Route T", "expected_paise": 3 * FEE,
        "collected_online_paise": FEE, "collected_cash_paise": FEE, "waived_paise": FEE, "outstanding_paise": 0,
        "overdue_count": 0}
    assert (by_name["Route Two"]["expected_paise"], by_name["Route Two"]["outstanding_paise"]) == (70000, 70000)
    totals = dec["totals"]
    assert totals["route_id"] is None and totals["expected_paise"] == 3 * FEE + 70000
    assert totals["outstanding_paise"] == 70000 and totals["collected_online_paise"] == FEE
    assert (await client.get(f"{API}/admin/fees/summary", params={"period": "2026-12-02"},
                             headers=headers)).status_code == 400

    resp = await client.get(f"{API}/admin/fees", params={"period": "2026-12-01", "limit": 2}, headers=headers)
    page = resp.json()
    assert resp.status_code == 200 and len(page["items"]) == 2 and page["next_cursor"]
    rest = (await client.get(f"{API}/admin/fees", params={"period": "2026-12-01", "cursor": page["next_cursor"]},
                             headers=headers)).json()
    items = page["items"] + rest["items"]
    assert len(items) == 4 and rest["next_cursor"] is None
    assert {i["student_name"] for i in items} == {f"Fee Student {n}" for n in range(1, 5)}
    due = (await client.get(f"{API}/admin/fees", params={"status": "due"}, headers=headers)).json()["items"]
    assert sorted((i["student_id"], i["period"], i["overdue"]) for i in due) == sorted(
        [(str(s1), "2026-11-01", True), (str(s2), "2026-11-01", True), (str(s4), "2026-12-01", False)])
    on_route2 = (await client.get(f"{API}/admin/fees", params={"route_id": str(route2)}, headers=headers)).json()
    assert [i["amount_paise"] for i in on_route2["items"]] == [70000]


# --- Payments needing a refund ------------------------------------------------------------------------

async def test_needs_refund_list_and_refund_done(client, con, admin, student, provider):
    admin_id, headers = await admin()
    uid, student_headers = await student()
    placed = (await order(client, student_headers, [DEC])).json()
    await client.post(f"{API}/admin/fees/{await due_id(con, uid)}/cash", json={"receipt_no": "R-9"}, headers=headers)
    provider.pay(placed["provider_order_id"], "pay_dbl", FEE)
    verify = await client.post(f"{API}/me/fees/orders/{placed['order_id']}/verify", headers=student_headers,
                               json={"provider_payment_id": "pay_dbl",
                                     "signature": checkout_sig(placed["provider_order_id"], "pay_dbl")})
    assert verify.status_code == 200
    summary = (await client.get(f"{API}/admin/fees/summary", headers=headers)).json()
    assert summary["needs_refund_count"] == 1

    flagged = (await client.get(f"{API}/admin/payments", params={"needs_refund": "true"}, headers=headers)).json()
    [item] = flagged["items"]
    assert item["id"] == placed["order_id"] and item["status"] == "paid" and item["periods"] == ["2026-12-01"]
    assert item["provider_payment_id"] == "pay_dbl" and item["amount_paise"] == FEE
    assert item["student_name"] == "Fee Student 1"

    resp = await client.post(f"{API}/admin/payments/{placed['order_id']}/refund-done", headers=headers)
    assert resp.status_code == 200 and resp.json()["needs_refund"] is False
    again = await client.post(f"{API}/admin/payments/{placed['order_id']}/refund-done", headers=headers)
    assert again.status_code == 400 and err(again) == "VALIDATION_ERROR"
    assert (await client.get(f"{API}/admin/payments", params={"needs_refund": "true"}, headers=headers)
            ).json()["items"] == []
    [audit] = await audits(con, "fee.refund_done")
    assert audit["actor_id"] == admin_id and audit["target_id"] == placed["order_id"]
    assert (await client.post(f"{API}/admin/payments/{UUID(int=9)}/refund-done", headers=headers)).status_code == 404


async def test_summary_flags_routes_with_students_but_no_fee(client, con, admin, student):
    """Dues are only created on routes with a fee, so a fee-less route is otherwise silent: no dues, no
    students in the list, no fee card for its students."""
    _, headers = await admin()
    s1, _ = await student(1)
    await student(2)
    no_fee = await insert_route(con, name="No Fee Route")
    await con.execute("update public.student_profiles set route_id = $2 where user_id = $1", s1, no_fee)
    pending, _ = await student(3, profile="pending")
    await con.execute("update public.student_profiles set route_id = $2 where user_id = $1", pending, no_fee)

    dec = (await client.get(f"{API}/admin/fees/summary", headers=headers)).json()
    assert dec["routes_without_fee"] == [
        {"route_id": str(no_fee), "route_name": "No Fee Route", "student_count": 1}]  # approved students only
    assert dec["start_period"] == "2026-10-01"


@pytest.mark.parametrize("config_overrides", [{"payments_enabled": True}])  # fee_start_period unset
async def test_summary_reports_unset_start_period(client, admin, student):
    _, headers = await admin()
    await student(1)
    dec = (await client.get(f"{API}/admin/fees/summary", headers=headers)).json()
    assert dec["start_period"] is None and dec["routes"] == [] and dec["routes_without_fee"] == []
