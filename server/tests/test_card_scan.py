"""Bus in-charge card scanning (plan Amendment A): POST /staff/bus-card/scan verdicts (fake, not_registered,
expired, valid), bus_match, fee fields, the card_scans log and admin list, the scan photo window, the rate
limit, retention, and the fee status on GET /me/bus-card. The public verify response stays minimal."""
# ruff: noqa: F811  (pytest fixtures imported from the helper modules)

from __future__ import annotations

from datetime import UTC, datetime, timedelta
from uuid import UUID

import pytest

from app.jobs.retention import retention_tick
from app.modules.buscard import service
from tests.admin_helpers import admin, err  # noqa: F401
from tests.conftest import bearer
from tests.fees_support import (  # noqa: F401  (fixtures)
    API,
    FEE,
    KEY_ID,
    KEY_SECRET,
    NOW,
    config_overrides,
    frozen,
    provider,
    route,
    student,
)
from tests.tracking_support import live_app  # noqa: F401

NOV_20 = datetime(2026, 11, 20, 5, 0, tzinfo=UTC)
SCAN = f"{API}/staff/bus-card/scan"


@pytest.fixture
def incharge(con, create_user, driver_login, route):
    """`await incharge(n, with_bus=True)` -> (driver_id, headers, bus_id or None)."""

    async def make(n: int = 1, *, with_bus: bool = True) -> tuple[UUID, dict, UUID | None]:
        driver_id = await create_user("driver", name=f"In-charge {n}", userid=f"incharge{n}")
        bus_id = None
        if with_bus:
            bus_id = await con.fetchval(
                """insert into public.buses (label, plate, driver_id, default_route_id, capacity)
                   values ($1, $2, $3, $4, 40) returning id""", f"Bus {n}", f"JK01SC{n:04d}", driver_id, route)
        tokens = await driver_login(f"incharge{n}")
        return driver_id, bearer(tokens["access_token"]), bus_id

    return make


async def card(client, headers) -> dict:
    resp = await client.get(f"{API}/me/bus-card", headers=headers)
    assert resp.status_code == 200, resp.text
    return resp.json()


async def scan(client, headers, token: str):
    return await client.post(SCAN, json={"token": token}, headers=headers)


async def test_valid_scan_with_fees_bus_match_and_log(client, con, student, incharge, admin, provider):
    driver_id, dh, bus = await incharge(1)
    _, other_h, _ = await incharge(2)
    _, admin_h = await admin()
    uid, sh = await student(approved_at=NOV_20)
    await con.execute("update public.student_profiles set bus_id = $2, enrollment_no = 'E-7', department = 'Math'"
                      " where user_id = $1", uid, bus)
    c = await card(client, sh)
    assert c["fee_status"] == "overdue" and c["fee_overdue_since"] == "2026-12-01"

    resp = await scan(client, dh, c["qr_payload"])
    assert resp.status_code == 200, resp.text
    assert resp.json() == {
        "result": "valid", "student_id": str(uid), "name": "Fee Student 1", "enrollment_no": "E-7",
        "department": "Math", "route_name": "Route T", "bus_label": "Bus 1", "has_photo": False,
        "registration_status": None, "valid_until": c["valid_until"], "bus_match": True, "fee_status": "overdue",
        "unpaid_since": "2026-11-01", "overdue_since": "2026-12-01", "months_unpaid": 2,
        "outstanding_paise": 2 * FEE}
    assert (await scan(client, other_h, c["qr_payload"])).json()["bus_match"] is False   # wrong bus
    assert (await scan(client, admin_h, c["qr_payload"])).json()["bus_match"] is None    # no bus to compare

    assert await con.fetchval("select count(*) from public.card_scans") == 3
    row = await con.fetchrow("select student_id, result, bus_id, fee_status, scanned_at from public.card_scans"
                             " where scanned_by = $1", driver_id)
    assert tuple(row) == (uid, "valid", bus, "overdue", NOW)

    # The public verify response is unchanged: no fee details.
    public = (await client.get(f"{API}/bus-card/verify", params={"token": c["qr_payload"]})).json()
    assert set(public) == {"valid", "name", "bus_label", "valid_until"}


async def test_fake_and_malformed_tokens(client, con, app, student, incharge):
    _, dh, bus = await incharge()
    _, sh = await student()
    c = await card(client, sh)
    body, sig = c["qr_payload"].split(".")
    for token in ("garbage", c["qr_payload"][:-2] + "AA", f"{body}.{sig}x", body,
                  service.sign(b"wrong-key" * 4, {"v": 1, "sub": "x"})[1]):
        resp = await scan(client, dh, token)
        assert resp.status_code == 200 and resp.json() == {
            "result": "fake", "student_id": None, "name": None, "enrollment_no": None, "department": None,
            "route_name": None, "bus_label": None, "has_photo": False, "registration_status": None,
            "valid_until": None, "bus_match": None, "fee_status": None, "unpaid_since": None,
            "overdue_since": None, "months_unpaid": None, "outstanding_paise": None}, token
    # Authentic signature, but not a card payload (no sub/until): fake too.
    key = service.derive_key(app.state.config.jwt_secret)
    assert (await scan(client, dh, service.sign(key, {"v": 1, "sub": "nope"})[1])).json()["result"] == "fake"
    rows = await con.fetch("select student_id, result, bus_id, fee_status from public.card_scans")
    assert len(rows) == 6 and all(
        (r["student_id"], r["result"], r["bus_id"], r["fee_status"]) == (None, "fake", bus, None) for r in rows)


async def test_expired_and_not_registered(client, con, app, student, incharge, delete_account):
    _, dh, _ = await incharge()
    uid, sh = await student()
    c = await card(client, sh)
    key = service.derive_key(app.state.config.jwt_secret)
    old = {"v": 1, "sub": str(uid), "card_no": c["card_no"], "name": "Fee Student 1", "bus": None,
           "iat": "2025-08-01T00:00:00Z", "until": "2026-07-31"}
    expired = (await scan(client, dh, service.sign(key, old)[1])).json()
    assert expired["result"] == "expired" and expired["name"] == "Fee Student 1" and expired["fee_status"] == "due"

    for status in ("pending", "rejected"):
        await con.execute("update public.student_profiles set status = $2 where user_id = $1", uid, status)
        body = (await scan(client, dh, c["qr_payload"])).json()
        assert (body["result"], body["registration_status"], body["student_id"]) == ("not_registered", status,
                                                                                       str(uid))

    await delete_account(uid)
    gone = (await scan(client, dh, c["qr_payload"])).json()
    assert gone["result"] == "not_registered" and gone["registration_status"] == "deregistered"
    assert gone["name"] == "Fee Student 1" and gone["fee_status"] is None and gone["bus_match"] is False
    results = [r["result"] for r in await con.fetch("select result from public.card_scans order by scanned_at, id")]
    assert results.count("not_registered") >= 1
    assert await con.fetchval("select count(*) from public.card_scans where student_id is null") == 1


@pytest.mark.parametrize("config_overrides", [{"razorpay_key_id": KEY_ID, "razorpay_key_secret": KEY_SECRET,
                                                "fee_start_period": "2026-10-01"}])
async def test_payments_disabled_is_no_fee(client, con, student, incharge):
    _, dh, _ = await incharge()
    _, sh = await student(approved_at=NOV_20)
    c = await card(client, sh)
    assert c["fee_status"] == "no_fee" and c["fee_overdue_since"] is None
    body = (await scan(client, dh, c["qr_payload"])).json()
    assert body["result"] == "valid" and body["fee_status"] == "no_fee"
    assert body["months_unpaid"] == 0 and body["outstanding_paise"] == 0 and body["unpaid_since"] is None
    assert await con.fetchval("select count(*) from public.fee_dues") == 0


async def test_only_staff_may_scan(client, student):
    _, sh = await student()
    c = await card(client, sh)
    resp = await scan(client, sh, c["qr_payload"])
    assert resp.status_code == 403
    assert (await client.post(SCAN, json={"token": c["qr_payload"]})).status_code == 401


@pytest.mark.parametrize("config_overrides", [{"payments_enabled": True, "fee_start_period": "2026-10-01",
                                                "rate_bus_scan_per_user": 2}])
async def test_scan_rate_limited(client, student, incharge):
    _, dh, _ = await incharge()
    for _ in range(2):
        assert (await scan(client, dh, "x")).status_code == 200
    resp = await scan(client, dh, "x")
    assert resp.status_code == 429 and err(resp) == "RATE_LIMITED" and "Retry-After" in resp.headers


async def test_scan_opens_the_photo_for_a_while(client, con, student, incharge, frozen):
    _, dh, _ = await incharge(1, with_bus=False)   # an in-charge need not have a bus
    uid, sh = await student()
    await con.execute("update public.student_profiles set photo = $2, photo_mime = 'image/jpeg' where user_id = $1",
                      uid, b"\xff\xd8photo")
    photo = f"{API}/students/{uid}/photo"
    assert (await client.get(photo, headers=dh)).status_code == 403
    body = (await scan(client, dh, (await card(client, sh))["qr_payload"])).json()
    assert body["has_photo"] is True and body["bus_match"] is None
    ok = await client.get(photo, headers=dh)
    assert ok.status_code == 200 and ok.content == b"\xff\xd8photo"
    frozen.advance(601)                               # card_scan_photo_window_s = 600
    assert (await client.get(photo, headers=dh)).status_code == 403


async def test_admin_card_scan_log(client, con, student, incharge, admin, frozen):
    _, d1, bus1 = await incharge(1)
    _, d2, bus2 = await incharge(2)
    _, admin_h = await admin()
    s1, h1 = await student(1)
    s2, h2 = await student(2)
    q1, q2 = (await card(client, h1))["qr_payload"], (await card(client, h2))["qr_payload"]
    await scan(client, d1, q1)
    frozen.advance(60)
    await scan(client, d2, q2)
    frozen.advance(60)
    await scan(client, d1, "fake-card")

    url = f"{API}/admin/card-scans"
    assert (await client.get(url, headers=d1)).status_code == 403
    page = (await client.get(url, params={"limit": 2}, headers=admin_h)).json()
    assert [i["result"] for i in page["items"]] == ["fake", "valid"]   # newest first
    assert page["items"][1]["student_name"] == "Fee Student 2" and page["items"][1]["scanner_name"] == "In-charge 2"
    rest = (await client.get(url, params={"cursor": page["next_cursor"]}, headers=admin_h)).json()
    assert [i["student_id"] for i in rest["items"]] == [str(s1)] and rest["next_cursor"] is None
    assert rest["items"][0]["bus_label"] == "Bus 1" and rest["items"][0]["fee_status"] == "due"
    by_student = (await client.get(url, params={"student_id": str(s2)}, headers=admin_h)).json()["items"]
    assert [i["bus_id"] for i in by_student] == [str(bus2)]
    by_bus = (await client.get(url, params={"bus_id": str(bus1)}, headers=admin_h)).json()["items"]
    assert len(by_bus) == 2
    since = (NOW + timedelta(seconds=30)).isoformat()
    assert len((await client.get(url, params={"from": since}, headers=admin_h)).json()["items"]) == 2


async def test_card_scans_retention(live_app, con, student, incharge):
    driver_id, _, _ = await incharge()
    uid, _ = await student()
    now = NOW   # the clock is frozen at NOW (student fixture)
    await con.execute(
        """insert into public.card_scans (scanned_by, student_id, result, scanned_at)
           values ($1, $2, 'valid', $3), ($1, $2, 'valid', $4)""",
        driver_id, uid, now - timedelta(days=181), now - timedelta(days=179))
    counts = await retention_tick(live_app)
    assert counts["card_scans"] == 1
    assert await con.fetchval("select count(*) from public.card_scans") == 1
