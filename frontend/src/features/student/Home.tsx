import { useEffect, useState } from "react";
import { Link } from "react-router-dom";
import { get, listAll } from "../../api/client";
import { paths } from "../../api/endpoints";
import type { BusEta, MyBus, MyEta, RouteDto } from "../../api/types";
import { ago, isStale, localTime, statusText } from "../../lib";
import { useLive } from "../../live/liveStore";
import BusCard from "./BusCard";
import FeeBanner from "./FeeBanner";

function etaMinutes(eta: BusEta) {
  if (eta.eta_seconds === null || eta.passed) return "Passed";
  if (eta.capped) return "30+ min";
  return `${Math.max(1, Math.ceil(eta.eta_seconds / 60))} min`;
}

export default function Home() {
  const buses = useLive((state) => state.buses);
  const [myBus, setMyBus] = useState<MyBus | null>(null);
  const [eta, setEta] = useState<MyEta | null>(null);
  const [route, setRoute] = useState<RouteDto | null>(null);
  const [error, setError] = useState(false);
  const [now, setNow] = useState(() => Date.now());
  // Keeps "Delayed · N min" counting between updates.
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 30_000); return () => clearInterval(t); }, []);

  useEffect(() => {
    let active = true;
    Promise.all([get<MyBus | null>(paths.myBus), get<MyEta>(paths.myEta), listAll<RouteDto>(paths.routes)])
      .then(async ([bus, nextEta, routes]) => {
        let detail = nextEta.target?.stop_id
          ? routes.find((item) => item.id === nextEta.target?.stop_id || item.stops?.some((stop) => stop.id === nextEta.target?.stop_id))
          : undefined;
        if (!detail && nextEta.target?.stop_id) {
          const details = await Promise.all(routes.map((item) => get<RouteDto>(paths.routeById(item.id)).catch(() => null)));
          detail = details.find((item): item is RouteDto => item !== null && Boolean(item.stops?.some((stop) => stop.id === nextEta.target?.stop_id)));
        }
        if (active) { setMyBus(bus); setEta(nextEta); setRoute(detail ?? null); }
      })
      .catch(() => { if (active) setError(true); });
    return () => { active = false; };
  }, []);

  const next = eta?.etas.find((item) => !item.passed) ?? null;
  const liveFix = next ? buses[next.bus_id] : undefined;
  const stale = next?.state === "stale" || next?.state === "offline" || (liveFix ? isStale(liveFix.updated_at) : false);
  const stops = route?.stops ?? [];
  const firstStop = stops[0]?.name ?? eta?.target?.label;
  const lastStop = stops.length > 1 ? stops[stops.length - 1]?.name : undefined;

  return (
    <main className="page student-home">
      <p className="section-label">NORTH CAMPUS · LIVE</p>
      <h1>Your next bus</h1>
      <FeeBanner />
      {error && <p className="error" role="alert">Bus information could not be loaded. Please try again.</p>}
      {!eta && !error && <p className="muted">Loading your route…</p>}
      {eta && !next && (
        <section className="card journey-card" aria-labelledby="no-bus-title">
          <h2 id="no-bus-title">No bus running</h2>
          <p className="muted">There is no active bus heading to your stop right now.</p>
          {firstStop && <p>First stop: <b>{firstStop}</b></p>}
          {lastStop && <p>Last stop: <b>{lastStop}</b></p>}
          {eta.next_scheduled && <p>Next departure: <b>{localTime(eta.next_scheduled)}</b></p>}
        </section>
      )}
      {eta && next && (
        <section className="card journey-card" aria-labelledby="next-bus-title">
          <div className="bar"><h2 id="next-bus-title">{next.label}</h2><span className={`status-chip ${stale ? "stale" : "live"}`}>{stale ? "Last seen" : "Live"}</span></div>
          <p className="journey-stop">{eta.target?.label ? `Your stop · ${eta.target.label}` : "Your route"}</p>
          <div className="eta-panel" aria-live="polite"><span>Arriving in</span><strong>{etaMinutes(next)}</strong></div>
          <p className="muted">{stale ? `Last seen ${liveFix ? ago(liveFix.updated_at) : "recently"}` : statusText(liveFix?.status ?? next.status, liveFix?.status ? liveFix : next, now)}</p>
          <Link to="/map">View live map</Link>
        </section>
      )}
      {myBus && <p className="muted">Assigned bus: {myBus.label} · {myBus.plate}</p>}
      <BusCard />
    </main>
  );
}
