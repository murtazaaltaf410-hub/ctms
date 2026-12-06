"""Bus in-charge card scanning (plan Amendment A). An in-charge is a driver-role user; admins scan too.

POST /staff/bus-card/scan {token}                driver or admin: verdict plus the student's details and fees
GET  /admin/card-scans?student_id&bus_id&from    admin: the scan (boarding) log, newest first

Works for the on-screen card and a printed QR (same signed token). Every scan is logged in
public.card_scans (student_id null for a fake card); a scan lets that driver load the student's photo
for `card_scan_photo_window_s` (GET /students/{id}/photo). The public GET /bus-card/verify stays minimal.
"""

from __future__ import annotations

from datetime import date, datetime
from typing import Annotated, Literal
from uuid import UUID

import asyncpg
from fastapi import APIRouter, Depends, Query, Request
from pydantic import Field

from app import clock
from app.db import Conn
from app.deps import CurrentUser, require_role
from app.modules.admin.common import AdminUser, Cursor, Limit, decode_cursor, page_limit, paginate
from app.modules.buscard import service
from app.modules.fees.schemas import FeeStatus
from app.modules.fees.service import FeeSnapshot, current_fee_snapshot
from app.ratelimit import rate_limit
from app.schemas import ApiModel, UtcDateTime

router = APIRouter(tags=["bus card"])

Staff = Annotated[CurrentUser, Depends(require_role("driver", "admin"))]
ScanResult = Literal["fake", "not_registered", "expired", "valid"]


class ScanIn(ApiModel):
    token: str = Field(min_length=1, max_length=2048, description="The card's qr_payload")


class ScanOut(ApiModel):
    """`fake` carries nothing else. Every other result describes the student the token was issued to."""

    result: ScanResult
    student_id: UUID | None = None
    name: str | None = None
    enrollment_no: str | None = None
    department: str | None = None
    route_name: str | None = None
    bus_label: str | None = None
    has_photo: bool = False
    registration_status: Literal["pending", "rejected", "deregistered"] | None = None  # not_registered only
    valid_until: date | None = None
    bus_match: bool | None = Field(default=None, description="null when the scanner has no bus")
    fee_status: FeeStatus | None = None
    unpaid_since: date | None = None
    overdue_since: date | None = None  # first overdue day (the day after the grace ends)
    months_unpaid: int | None = None
    outstanding_paise: int | None = None


class CardScanOut(ApiModel):
    id: UUID
    scanned_at: UtcDateTime
    result: ScanResult
    fee_status: FeeStatus | None
    student_id: UUID | None
    student_name: str | None
    enrollment_no: str | None
    bus_id: UUID | None
    bus_label: str | None
    scanned_by: UUID | None
    scanner_name: str | None


class CardScanPage(ApiModel):
    items: list[CardScanOut]
    next_cursor: str | None


_STUDENT_SQL = """
select u.id, u.active, sp.status, coalesce(sp.full_name, u.name) as name, sp.enrollment_no, sp.department,
       coalesce(sp.photo is not null, false) as has_photo, r.name as route_name, b.label as bus_label, sp.bus_id
  from public.users u
  left join public.student_profiles sp on sp.user_id = u.id
  left join public.routes r on r.id = sp.route_id
  left join public.buses b on b.id = sp.bus_id
 where u.id = $1 and u.role = 'student'
"""


async def _log(con: asyncpg.Connection, scanner: UUID, student_id: UUID | None, result: str,
               bus_id: UUID | None, fee_status: str | None) -> None:
    await con.execute(
        """insert into public.card_scans (scanned_by, student_id, result, bus_id, fee_status, scanned_at)
           values ($1, $2, $3, $4, $5, $6)""",
        scanner, student_id, result, bus_id, fee_status, clock.now())


def _claims(payload: dict | None) -> tuple[UUID, date] | None:
    if payload is None:
        return None
    try:
        return UUID(str(payload["sub"])), date.fromisoformat(str(payload["until"]))
    except (KeyError, ValueError):
        return None


@router.post("/staff/bus-card/scan", response_model=ScanOut,
             dependencies=[rate_limit("bus_scan", per="user", limit_key="rate_bus_scan_per_user")])
async def scan_card(body: ScanIn, request: Request, user: Staff, con: Conn) -> ScanOut:
    store = request.app.state.settings_store
    scanner_bus = await con.fetchval("select id from public.buses where driver_id = $1 and active", user.id)
    payload = service.open_token(service.derive_key(request.app.state.config.jwt_secret), body.token)
    claims = _claims(payload)
    if claims is None:
        await _log(con, user.id, None, "fake", scanner_bus, None)
        return ScanOut(result="fake")
    student_id, until = claims
    row = await con.fetchrow(_STUDENT_SQL, student_id)
    registered = row is not None and row["active"] and row["status"] is not None
    if not registered:
        # Deregistered (the account and its data are deleted) or deactivated: only the card itself is left.
        result: ScanResult = "not_registered"
        out = ScanOut(result=result, student_id=student_id, name=payload.get("name"), bus_label=payload.get("bus"),
                      registration_status="deregistered", valid_until=until,
                      bus_match=None if scanner_bus is None else False)
        await _log(con, user.id, row["id"] if row is not None else None, result, scanner_bus, None)
        return out
    if row["status"] != "approved":
        result = "not_registered"
    else:
        today = service.local_today(clock.now(), str(store.get_cached("timezone")))
        result = "expired" if today > until else "valid"
    fees: FeeSnapshot = await current_fee_snapshot(con, student_id, store)
    await _log(con, user.id, student_id, result, scanner_bus, fees.status)
    return ScanOut(
        result=result, student_id=student_id, name=row["name"] or payload.get("name"),
        enrollment_no=row["enrollment_no"], department=row["department"], route_name=row["route_name"],
        bus_label=row["bus_label"], has_photo=row["has_photo"],
        registration_status=row["status"] if result == "not_registered" else None, valid_until=until,
        bus_match=None if scanner_bus is None else row["bus_id"] == scanner_bus,
        fee_status=fees.status, unpaid_since=fees.unpaid_since, overdue_since=fees.overdue_since,
        months_unpaid=fees.months_unpaid, outstanding_paise=fees.outstanding_paise,
    )


@router.get("/admin/card-scans", response_model=CardScanPage)
async def list_card_scans(
    request: Request, user: AdminUser, con: Conn, cursor: Cursor = None, limit: Limit = None,
    student_id: UUID | None = None, bus_id: UUID | None = None,
    since: Annotated[datetime | None, Query(alias="from", description="Only scans at or after this time")] = None,
) -> CardScanPage:
    n = page_limit(request, limit)
    after = decode_cursor(cursor)
    rows = await con.fetch(
        """select cs.id, cs.scanned_at, cs.result, cs.fee_status, cs.student_id,
                  coalesce(sp.full_name, st.name) as student_name, sp.enrollment_no,
                  cs.bus_id, b.label as bus_label, cs.scanned_by, sc.name as scanner_name
             from public.card_scans cs
             left join public.users st on st.id = cs.student_id
             left join public.student_profiles sp on sp.user_id = cs.student_id
             left join public.buses b on b.id = cs.bus_id
             left join public.users sc on sc.id = cs.scanned_by
            where ($1::uuid is null or cs.student_id = $1) and ($2::uuid is null or cs.bus_id = $2)
              and ($3::timestamptz is null or cs.scanned_at >= $3)
              and ($4::timestamptz is null or (cs.scanned_at, cs.id) < ($4, $5))
            order by cs.scanned_at desc, cs.id desc limit $6""",
        student_id, bus_id, since, after[0] if after else None, after[1] if after else None, n + 1)
    page, next_cursor = paginate(rows, n, "scanned_at")
    return CardScanPage(items=[CardScanOut(**dict(r)) for r in page], next_cursor=next_cursor)
