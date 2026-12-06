-- Student monthly transport fees via Razorpay (ADR-12) and bus in-charge card scans (plan Amendment A).
-- Additive and idempotent. Money is integer paise everywhere.

-- Per-route monthly fee. Null = the route has no fee and payment is not required.
alter table public.routes add column if not exists monthly_fee_paise integer
  check (monthly_fee_paise is null or monthly_fee_paise >= 100);

-- When the registration was approved. Not reviewed_at: that is also set on reject. Dues start in the
-- approval month, and that month's grace period runs from this time.
alter table public.student_profiles add column if not exists approved_at timestamptz;
update public.student_profiles set approved_at = reviewed_at
 where status = 'approved' and approved_at is null and reviewed_at is not null;

-- One Razorpay order per checkout. Our id is the API id; provider_order_id is Razorpay's `order_...`.
create table if not exists public.payment_orders (
  id                  uuid primary key default gen_random_uuid(),
  student_id          uuid not null references public.users (id) on delete cascade,
  provider            text not null default 'razorpay',
  provider_order_id   text unique,
  amount_paise        integer not null check (amount_paise >= 100),
  currency            text not null default 'INR',
  status              text not null check (status in ('created', 'paid', 'failed', 'expired')),
  provider_payment_id text unique,
  needs_refund        boolean not null default false,  -- paid online for a due already settled
  created_at          timestamptz not null default now(),
  paid_at             timestamptz
);
create index if not exists payment_orders_student_idx on public.payment_orders (student_id, created_at desc);
create index if not exists payment_orders_status_idx on public.payment_orders (status, created_at);
comment on table public.payment_orders is
  'Razorpay orders (ADR-12). Amounts in paise. Financial records: kept indefinitely (no retention job).';

-- One row per student per month. amount_paise is a snapshot of the route fee when the row was created.
create table if not exists public.fee_dues (
  id              uuid primary key default gen_random_uuid(),
  student_id      uuid not null references public.users (id) on delete cascade,
  period          date not null check (extract(day from period) = 1),
  route_id        uuid references public.routes (id) on delete set null,
  amount_paise    integer not null check (amount_paise >= 0),
  status          text not null default 'due' check (status in ('due', 'paid', 'waived')),
  paid_via        text check (paid_via in ('razorpay', 'cash')),
  order_id        uuid references public.payment_orders (id) on delete set null,
  cash_receipt_no text,
  note            text,
  recorded_by     uuid references public.users (id) on delete set null,
  settled_at      timestamptz,
  reminded_at     timestamptz,
  reminder_stage  smallint not null default 0,  -- 0 none, 1 due day, 2 grace ending, 3 overdue
  created_at      timestamptz not null default now(),
  unique (student_id, period)
);
create index if not exists fee_dues_status_period_idx on public.fee_dues (status, period);
comment on table public.fee_dues is
  'Monthly transport fee dues (ADR-12). status due|paid|waived; paid_via razorpay|cash. Kept indefinitely.';

-- One order can pay several months.
create table if not exists public.payment_order_dues (
  order_id uuid not null references public.payment_orders (id) on delete cascade,
  due_id   uuid not null references public.fee_dues (id) on delete cascade,
  primary key (order_id, due_id)
);
create index if not exists payment_order_dues_due_idx on public.payment_order_dues (due_id);

-- Razorpay webhook dedupe on x-razorpay-event-id.
create table if not exists public.payment_events (
  event_id    text primary key,
  event       text,
  payload     jsonb,
  received_at timestamptz not null default now()
);

-- Bus in-charge card scans (Amendment A): a boarding log. student_id is null for a fake card.
create table if not exists public.card_scans (
  id         uuid primary key default gen_random_uuid(),
  scanned_by uuid references public.users (id) on delete set null,
  student_id uuid references public.users (id) on delete cascade,
  result     text not null check (result in ('valid', 'expired', 'not_registered', 'fake')),
  bus_id     uuid references public.buses (id) on delete set null,
  fee_status text check (fee_status is null or fee_status in ('no_fee', 'paid', 'due', 'overdue')),
  scanned_at timestamptz not null default now()
);
create index if not exists card_scans_student_idx on public.card_scans (student_id, scanned_at desc);
create index if not exists card_scans_scanned_at_idx on public.card_scans (scanned_at);

-- Thresholds are config (ADR-6). payments_enabled is NOT seeded: PAYMENTS_ENABLED (default false) is the
-- fallback until an admin sets it in PUT /admin/settings.
insert into public.settings (key, value) values
  ('fee_due_day',            '1'),
  ('fee_grace_days',         '10'),
  ('fee_max_months_ahead',   '1'),
  ('fee_reminder_lead_days', '3')
on conflict (key) do nothing;

-- Same second layer as 0002_rls.sql: RLS on, no policies, so PostgREST roles see nothing.
alter table public.payment_orders enable row level security;
alter table public.fee_dues enable row level security;
alter table public.payment_order_dues enable row level security;
alter table public.payment_events enable row level security;
alter table public.card_scans enable row level security;
