import { useEffect, useRef, useState } from "react";
import { Navigate } from "react-router-dom";
import { ApiError, get, post } from "../../api/client";
import { paths } from "../../api/endpoints";
import type { FeeOrder, FeeReceipt, MyFees } from "../../api/types";
import { payOrder } from "../../lib/razorpay";
import { formatPaise, periodLabel, useFees } from "./feesStore";

type Phase = "idle" | "creating" | "checkout" | "verifying" | "pending" | "paid";

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** The months the student can pay are a prefix of `payable_periods` (oldest first): the server rejects
 * gaps, and the oldest unpaid month is mandatory. Unpaid months start selected, months ahead do not. */
function initialCount(fees: MyFees) {
  const unpaid = new Set(fees.dues.filter((d) => d.status === "due").map((d) => d.period));
  let n = 0;
  while (n < fees.payable_periods.length && unpaid.has(fees.payable_periods[n].period)) n++;
  return Math.max(n, minCount(fees));
}
const minCount = (fees: MyFees) => (fees.payable_periods[0]?.required ? 1 : 0);
const settled = (fees: MyFees, periods: string[]) =>
  periods.every((p) => fees.dues.some((d) => d.period === p && d.status !== "due"));

export default function Fees({ pollIntervalMs = 3000, pollAttempts = 5 }: { pollIntervalMs?: number; pollAttempts?: number }) {
  const { state, fees, load, set } = useFees();
  const [count, setCount] = useState(() => (fees ? initialCount(fees) : 0));
  const [phase, setPhase] = useState<Phase>("idle");
  const [message, setMessage] = useState<string | null>(null);
  const [receipt, setReceipt] = useState<FeeReceipt | null>(null);
  const [unconfirmed, setUnconfirmed] = useState(false);
  const alive = useRef(true);

  useEffect(() => {
    alive.current = true;
    load(true).then((f) => { if (f && alive.current) setCount(initialCount(f)); });
    return () => { alive.current = false; };
  }, [load]);

  if (state === "disabled") return <Navigate to="/home" replace />;
  if (state === "error" && !fees) {
    return <main className="page fees-page"><p className="error" role="alert">Fees could not be loaded. Please try again.</p>
      <button onClick={() => load(true).then((f) => f && setCount(initialCount(f)))}>Retry</button></main>;
  }
  if (!fees) return <main className="page fees-page"><p className="muted">Loading your fees…</p></main>;

  const payable = fees.payable_periods;
  const selected = payable.slice(0, count);
  const total = selected.reduce((sum, p) => sum + p.amount_paise, 0);
  const busy = phase === "creating" || phase === "checkout" || phase === "verifying" || phase === "pending";
  const history = fees.dues.filter((d) => d.status !== "due");
  const overdue = new Set(fees.dues.filter((d) => d.overdue).map((d) => d.period));

  function toggle(index: number) {
    if (busy || !fees) return;
    setCount(index < count ? Math.max(index, minCount(fees)) : index + 1);
  }

  async function poll(periods: string[]) {
    setPhase("pending");
    setMessage("Payment received, confirming…");
    for (let i = 0; i < pollAttempts; i++) {
      await sleep(pollIntervalMs);
      if (!alive.current) return;
      const next = await load(true);
      if (!alive.current) return;
      if (next && settled(next, periods)) { done(next); return; }
    }
    setPhase("idle");
    setUnconfirmed(true);
    setMessage("Your payment is still being confirmed. It will show here shortly; you do not need to pay again.");
  }

  function done(next: MyFees) {
    set(next);
    setCount(initialCount(next));
    setPhase("paid");
    setMessage("Payment successful. Thank you!");
  }

  async function pay() {
    const periods = selected.map((p) => p.period);
    if (!periods.length) return;
    setMessage(null);
    setUnconfirmed(false);
    setPhase("creating");
    let order: FeeOrder;
    try {
      order = await post<FeeOrder>(paths.feeOrders, { periods });
    } catch (cause) {
      setPhase("idle");
      setMessage(cause instanceof ApiError ? cause.message : "The payment could not be started. Please try again.");
      if (cause instanceof ApiError && cause.code === "VALIDATION_ERROR") load(true).then((f) => f && setCount(initialCount(f)));
      return;
    }
    if (!alive.current) return;
    setPhase("checkout");
    const result = await payOrder(order);
    if (!alive.current) return;
    if (result.status === "cancelled") { setPhase("idle"); setMessage("Payment cancelled. You can try again."); return; }
    if (result.status === "error") { setPhase("idle"); setMessage(`${result.message} You can try again.`); return; }
    setPhase("verifying");
    try {
      const next = await post<MyFees>(paths.feeVerify(order.order_id), { provider_payment_id: result.payment_id, signature: result.signature });
      if (!alive.current) return;
      if (settled(next, periods)) done(next);
      else { set(next); await poll(periods); }
    } catch (cause) {
      if (!alive.current) return;
      // A rejected signature is final; anything else (network, server) may still settle via the webhook.
      if (cause instanceof ApiError && cause.status >= 400 && cause.status < 500) {
        setPhase("idle");
        setMessage(`${cause.message}. If money was debited, contact the transport office.`);
      } else await poll(periods);
    }
  }

  async function openReceipt(dueId: string) {
    try { setReceipt(await get<FeeReceipt>(paths.feeReceipt(dueId))); }
    catch { setMessage("The receipt could not be loaded. Please try again."); }
  }

  if (receipt) return <ReceiptView receipt={receipt} onClose={() => setReceipt(null)} />;

  return (
    <main className="page fees-page">
      <p className="section-label">TRANSPORT FEES</p>
      <h1>Monthly fees</h1>
      {fees.monthly_fee_paise !== null && <p className="muted">Route fee {formatPaise(fees.monthly_fee_paise)} per month, due on day {fees.due_day} with {fees.grace_days} days' grace.</p>}
      {fees.fee_status === "overdue" && <p className="banner fee-overdue" role="alert">Your fee is overdue. Please pay to keep your bus card valid.</p>}
      {message && <p className={phase === "paid" ? "banner fee-ok" : phase === "pending" || unconfirmed ? "banner" : "error"} role="status">{message}</p>}

      <section className="card" aria-labelledby="pay-title">
        <h2 id="pay-title">Pay now</h2>
        {payable.length === 0 ? <p className="muted">Nothing to pay right now.</p> : (
          <>
            <p className="muted">Months are paid oldest first.</p>
            <ul className="fee-list">
              {payable.map((p, i) => {
                const locked = busy || (i === 0 && p.required);
                return (
                  <li key={p.period}>
                    <label>
                      <input type="checkbox" checked={i < count} disabled={locked} onChange={() => toggle(i)} />
                      <span>{periodLabel(p.period)}{overdue.has(p.period) && <span className="fee-chip overdue"> Overdue</span>}{i === 0 && p.required && <small className="muted"> (required)</small>}</span>
                      <span className="fee-amount">{formatPaise(p.amount_paise)}</span>
                    </label>
                  </li>
                );
              })}
            </ul>
            <div className="bar"><b>Total {formatPaise(total)}</b>
              <button onClick={pay} disabled={busy || count === 0}>{phase === "creating" || phase === "checkout" ? "Opening payment…" : phase === "verifying" ? "Verifying…" : phase === "pending" ? "Confirming…" : `Pay ${formatPaise(total)}`}</button></div>
          </>
        )}
      </section>

      <section className="card" aria-labelledby="history-title">
        <h2 id="history-title">Paid months</h2>
        {history.length === 0 ? <p className="muted">No payments yet.</p> : (
          <ul className="fee-list">
            {history.map((d) => (
              <li key={d.id} className="bar">
                <span>{periodLabel(d.period)} · {d.status === "waived" ? "Waived" : d.paid_via === "cash" ? "Paid in cash" : "Paid online"}</span>
                <span>{formatPaise(d.amount_paise)} {d.status === "paid" && <button className="ghost" onClick={() => openReceipt(d.id)}>Receipt</button>}</span>
              </li>
            ))}
          </ul>
        )}
      </section>
    </main>
  );
}

function ReceiptView({ receipt, onClose }: { receipt: FeeReceipt; onClose(): void }) {
  return (
    <main className="page fees-page">
      <article className="card fee-receipt" aria-labelledby="receipt-title">
        <p className="section-label">CTMS · UNIVERSITY OF KASHMIR</p>
        <h2 id="receipt-title">Transport fee receipt</h2>
        <dl>
          <dt>Student</dt><dd>{receipt.student_name}</dd>
          {receipt.enrollment_no && <><dt>Enrollment no.</dt><dd>{receipt.enrollment_no}</dd></>}
          {receipt.route_name && <><dt>Route</dt><dd>{receipt.route_name}</dd></>}
          <dt>Month</dt><dd>{periodLabel(receipt.period)}</dd>
          <dt>Amount</dt><dd>{formatPaise(receipt.amount_paise)}</dd>
          <dt>Paid</dt><dd>{receipt.paid_via === "cash" ? "In cash" : "Online (Razorpay)"} on {new Date(receipt.settled_at).toLocaleDateString("en-IN", { dateStyle: "medium" })}</dd>
          {receipt.provider_payment_id && <><dt>Payment ID</dt><dd className="card-number">{receipt.provider_payment_id}</dd></>}
          {receipt.cash_receipt_no && <><dt>Receipt no.</dt><dd className="card-number">{receipt.cash_receipt_no}</dd></>}
        </dl>
        <div className="bar no-print"><button className="ghost" onClick={onClose}>Back</button><button onClick={() => window.print()}>Print</button></div>
      </article>
    </main>
  );
}
