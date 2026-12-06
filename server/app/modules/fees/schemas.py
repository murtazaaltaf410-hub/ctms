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
