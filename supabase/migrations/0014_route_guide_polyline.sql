-- Admin route search: the road an admin picked from the suggested routes. Additive and idempotent.

-- Google encoded polyline (precision 1e5) of the chosen suggestion. While every active stop lies on
-- it in order, the route's polyline is cut from it instead of being re-routed through the stops, so
-- later stop edits keep the chosen road. Null = route through the stops (the default behaviour).
alter table public.routes add column if not exists guide_polyline text;
