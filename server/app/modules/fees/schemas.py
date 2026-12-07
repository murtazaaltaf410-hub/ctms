"""Request/response bodies for the student fee endpoints (ADR-12). Money is integer paise."""

from __future__ import annotations

from datetime import date
from typing import Literal
from uuid import UUID

from pydantic import Field

from app.schemas import ApiModel, UtcDateTime

FeeStatus = Literal["no_fee", "paid", "due", "overdue"]
DueStatus = Literal["due", "paid", "waived"]
PaidVia = Literal["razorpay", "cash"]


class FeeDueOut(ApiModel):
    id: UUID
    period: date
    amount_paise: int
    status: DueStatus
    paid_via: PaidVia | None = None
    settled_at: UtcDateTime | None = None
    overdue: bool


class PayablePeriod(ApiModel):
    period: date
    amount_paise: int
    required: bool  # the oldest unpaid month must be in every order


class MyFees(ApiModel):
    fee_status: FeeStatus
    currency: str
    monthly_fee_paise: int | None
    due_day: int
    grace_days: int
    dues: list[FeeDueOut]
    payable_periods: list[PayablePeriod]


class OrderIn(ApiModel):
    periods: list[date] = Field(min_length=1, description="1st of each month to pay, e.g. 2026-12-01")


class Prefill(ApiModel):
    email: str | None = None
    contact: str | None = None


class OrderOut(ApiModel):
    order_id: UUID
    provider: Literal["razorpay"] = "razorpay"
    key_id: str
    provider_order_id: str
    amount_paise: int
    currency: str
    name: str
    description: str
    prefill: Prefill


class VerifyIn(ApiModel):
    provider_payment_id: str = Field(min_length=1, max_length=100)
    signature: str = Field(min_length=1, max_length=200)


class FeeReceipt(ApiModel):
    due_id: UUID
    student_name: str
    enrollment_no: str | None
    route_name: str | None
    period: date
    amount_paise: int
    currency: str
    paid_via: PaidVia
    provider_payment_id: str | None
    cash_receipt_no: str | None
    settled_at: UtcDateTime


# --- Admin (plan Phase 3) ---------------------------------------------------------------------------

class AdminDueOut(ApiModel):
    id: UUID
    student_id: UUID
    student_name: str
    enrollment_no: str | None
    route_id: UUID | None
    route_name: str | None
    bus_label: str | None
    period: date
    amount_paise: int
    status: DueStatus
    paid_via: PaidVia | None
    overdue: bool
    cash_receipt_no: str | None
    note: str | None
    recorded_by: UUID | None
    order_id: UUID | None
    settled_at: UtcDateTime | None
    created_at: UtcDateTime


class AdminDuePage(ApiModel):
    items: list[AdminDueOut]
    next_cursor: str | None


class RouteFeeTotals(ApiModel):
    route_id: UUID | None  # null in `totals`, and for dues whose route was deleted
    route_name: str | None
    expected_paise: int
    collected_online_paise: int
    collected_cash_paise: int
    waived_paise: int
    outstanding_paise: int
    overdue_count: int


class RouteWithoutFee(ApiModel):
    route_id: UUID
    route_name: str
    student_count: int  # approved students on it: no dues are created for them until a fee is set


class FeeSummary(ApiModel):
    period: date
    currency: str
    routes: list[RouteFeeTotals]
    totals: RouteFeeTotals
    needs_refund_count: int  # paid orders flagged for a refund in the Razorpay dashboard (all periods)
    start_period: date | None  # fee_start_period; null = no dues are created at all
    routes_without_fee: list[RouteWithoutFee]  # routes with approved students but no monthly fee


class StudentFees(ApiModel):
    student_id: UUID
    fee_status: FeeStatus
    currency: str
    monthly_fee_paise: int | None
    unpaid_since: date | None
    overdue_since: date | None  # first overdue day (the day after the grace ends)
    months_unpaid: int
    outstanding_paise: int
    dues: list[AdminDueOut]


class CashIn(ApiModel):
    receipt_no: str = Field(min_length=1, max_length=60)
    note: str | None = Field(default=None, max_length=500)


class NoteIn(ApiModel):
    note: str = Field(min_length=1, max_length=500)


class AdminPaymentOut(ApiModel):
    id: UUID
    student_id: UUID
    student_name: str
    enrollment_no: str | None
    amount_paise: int
    currency: str
    status: Literal["created", "paid", "failed", "expired"]
    provider_order_id: str | None
    provider_payment_id: str | None
    needs_refund: bool
    periods: list[date]
    created_at: UtcDateTime
    paid_at: UtcDateTime | None


class AdminPaymentPage(ApiModel):
    items: list[AdminPaymentOut]
    next_cursor: str | None
