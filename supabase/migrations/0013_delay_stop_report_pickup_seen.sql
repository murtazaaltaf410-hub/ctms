-- Delay minutes, where the bus stopped, and "driver received your pickup". Additive and idempotent.

-- When the trip last left `on_time` (driver status, stop reason or the automatic "Stopped").
-- delay_seconds = now - delayed_since while the status is delayed or breakdown; null once on_time again.
alter table public.trips add column if not exists delayed_since timestamptz;

-- Where the bus stood when the stop episode opened (or the reason was given), and when the driver
-- gave the reason. Shown to admins as the bus's stop report.
alter table public.stop_events add column if not exists lat double precision;
alter table public.stop_events add column if not exists lng double precision;
alter table public.stop_events add column if not exists reported_at timestamptz;

-- First time a driver on the pin's route and leg loaded the waiting list containing the pin.
alter table public.pickup_requests add column if not exists seen_at timestamptz;
