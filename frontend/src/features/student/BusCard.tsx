import { useEffect, useState } from "react";
import QRCode from "qrcode";
import { get } from "../../api/client";
import { paths } from "../../api/endpoints";
import type { BusCard } from "../../api/types";
import { dayLabel } from "./feesStore";

export default function BusCard() {
  const [card, setCard] = useState<BusCard | null>(null);
  const [error, setError] = useState(false);
  const [qr, setQr] = useState<string | null>(null);

  useEffect(() => {
    get<BusCard>(paths.busCard).then(setCard).catch(() => setError(true));
  }, []);

  useEffect(() => {
    if (!card) return;
    // qrcode can throw synchronously in non-canvas environments such as tests.
    Promise.resolve().then(() => QRCode.toDataURL(card.qr_payload, { width: 168, margin: 1, errorCorrectionLevel: "M" }))
      .then(setQr)
      .catch(() => setQr(null));
  }, [card]);

  if (error) return <p className="muted">Your bus card is unavailable right now.</p>;
  if (!card) return <p className="muted">Loading your bus card…</p>;

  return (
    <article className="card bus-card" aria-labelledby="bus-card-title">
      <div><span className="section-label">CTMS STUDENT PASS</span><h2 id="bus-card-title">Your bus card</h2></div>
      <div className="bus-card-body"><div><p><b>{card.name}</b><br /><span className="card-number">{card.card_no}</span></p>
        <p className="muted">{card.route_name ?? "Route not assigned"}<br />{card.bus_label ?? "Bus not assigned"}</p>
        <small>Valid until {card.valid_until}</small>
        {(card.fee_status === "due" || card.fee_status === "overdue") && (
          <p className={`fee-ribbon ${card.fee_status}`} role="status">
            {card.fee_status === "overdue" ? `FEE OVERDUE${card.fee_overdue_since ? ` since ${dayLabel(card.fee_overdue_since)}` : ""}` : "FEE DUE"}
          </p>
        )}</div>
        {qr && <img className="bus-qr" src={qr} alt="Bus card verification code" width="84" height="84" />}</div>
    </article>
  );
}
