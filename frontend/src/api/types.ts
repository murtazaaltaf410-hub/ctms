// Matched to CTMS V1 API specification & server-contract.md.
export type Role = "student" | "driver" | "admin";

export interface User {
  id: string;
  name: string;
  role: Role;
  email?: string | null;
  phone?: string | null;
}

export interface TokenPair {
  access_token: string;
  refresh_token: string;
}

export interface LoginResponse extends TokenPair {
  user: User;
  must_change_password?: boolean;
}

export interface Page<T> {
  items: T[];
  next_cursor: string | null;
}

export interface Stop {
  id: string;
  name: string;
  lat: number;
  lng: number;
  route_id?: string;
  sequence?: number;
}

export interface RouteDto {
  id: string;
  name: string;
  active?: boolean;
  stop_count?: number;
  stops?: Stop[];
  polyline?: string | { lat: number; lng: number }[] | null;
}

export interface MyBus {
  bus_id: string;
  label: string;
  plate: string;
  capacity: number | null;
  driver: { id: string; name: string; phone: string | null; has_photo: boolean } | null;
}

/** Where and why a bus is standing still; null while it moves. */
export interface StopReport {
  started_at: string;
  reason: string | null;
  note: string | null;
  lat: number | null;
  lng: number | null;
  nearest_stop_name: string | null;
  reported_at: string | null;
}

export interface BusEta {
  bus_id: string;
  trip_id: string;
  label: string;
  state: "live" | "stopped" | "stale" | "offline" | string;
  status: string;
  note: string | null;
  /** Seconds since the trip left on time; null when on time. */
  delay_seconds?: number | null;
  /** When the trip left on time, so the minutes keep counting. */
  delayed_since?: string | null;
  passed: boolean;
  eta_seconds: number | null;
  capped: boolean;
  distance_m: number | null;
}

export interface MyEta {
  target: { type: "pickup" | "first_stop"; lat?: number; lng?: number; label: string | null; stop_id: string | null } | null;
  etas: BusEta[];
  next_scheduled: string | null;
}

export interface BusCard {
  card_no: string;
  name: string;
  enrollment_no: string | null;
  department: string | null;
  route_name: string | null;
  bus_label: string | null;
  plate: string | null;
  has_photo: boolean;
  issued_at: string;
  valid_until: string;
  signature: string;
  qr_payload: string;
  fee_status: FeeStatus;
  fee_overdue_since: string | null;
}

// Student monthly fees (ADR-12). Money is integer paise; `period` is the 1st of a month (YYYY-MM-01).
export type FeeStatus = "no_fee" | "paid" | "due" | "overdue";

export interface FeeDue {
  id: string;
  period: string;
  amount_paise: number;
  status: "due" | "paid" | "waived";
  paid_via: "razorpay" | "cash" | null;
  settled_at: string | null;
  overdue: boolean;
}

export interface PayablePeriod {
  period: string;
  amount_paise: number;
  required: boolean;
}

export interface MyFees {
  fee_status: FeeStatus;
  currency: string;
  monthly_fee_paise: number | null;
  due_day: number;
  grace_days: number;
  dues: FeeDue[];
  payable_periods: PayablePeriod[];
}

export interface FeeOrder {
  order_id: string;
  provider: "razorpay";
  key_id: string;
  provider_order_id: string;
  amount_paise: number;
  currency: string;
  name: string;
  description: string;
  prefill: { email: string | null; contact: string | null };
}

export interface FeeReceipt {
  due_id: string;
  student_name: string;
  enrollment_no: string | null;
  route_name: string | null;
  period: string;
  amount_paise: number;
  currency: string;
  paid_via: "razorpay" | "cash";
  provider_payment_id: string | null;
  cash_receipt_no: string | null;
  settled_at: string;
}

export interface Registration {
  status: "pending" | "approved" | "rejected";
  full_name: string;
  phone: string | null;
  department: string | null;
  enrollment_no: string | null;
  home_address: string | null;
  route_id: string | null;
  route_name: string | null;
  requested_bus_label: string | null;
  claims_registered: boolean;
  has_photo: boolean;
  complete: boolean;
  bus_id: string | null;
  bus_label: string | null;
  admin_note: string | null;
  reviewed_at: string | null;
  created_at: string;
  updated_at: string;
}

export interface RegistrationInput {
  full_name: string;
  phone: string;
  department: string;
  enrollment_no: string;
  home_address: string;
  route_id: string;
  requested_bus_label: string | null;
  claims_registered: boolean;
}

export interface BusFix {
  bus_id: string;
  trip_id?: string;
  label?: string;
  route_id?: string;
  lat: number;
  lng: number;
  speed?: number;
  speed_mps?: number;
  heading?: number;
  status?: "on_time" | "delayed" | "breakdown" | string;
  note?: string | null;
  delay_seconds?: number | null;
  delayed_since?: string | null;
  stop_report?: StopReport | null;
  state?: "live" | "stale" | "offline" | string;
  last_fix_at?: string;
  recorded_at?: string;
  updated_at: string;
}


export interface BusDto {
  id: string;
  label: string;
  plate: string;
  capacity?: number | null;
  active: boolean;
}

export interface DriverDto {
  id: string;
  name: string;
  userid?: string | null;
  phone?: string | null;
  email?: string | null;
  bus_id?: string | null;
  active: boolean;
  must_change_password?: boolean;
  locked?: boolean;
  temporary_password?: string;
}

export interface TripReportDto {
  id: string;
  bus_label?: string;
  driver_name?: string;
  route_name?: string;
  type?: "scheduled" | "ad_hoc";
  direction?: "to_campus" | "from_campus";
  status?: string;
  started_at: string;
  moved_at?: string | null;
  arrived_at?: string | null;
  ended_at?: string | null;
  closed_by?: "driver" | "auto" | "arrival" | null;
  distance_m?: number;
  avg_speed_mps?: number;
}
