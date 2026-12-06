// Razorpay Standard Checkout for the PWA (ADR-12, allowed-apis "Web (PWA)"). Only the public key_id
// ever reaches the browser; the server verifies the signature against its own stored order.
import type { FeeOrder } from "../api/types";

const CHECKOUT_SRC = "https://checkout.razorpay.com/v1/checkout.js";

export interface RazorpaySuccess { razorpay_payment_id: string; razorpay_order_id: string; razorpay_signature: string }
export interface RazorpayFailure { error: { code: string; description: string; reason?: string; metadata?: { order_id?: string; payment_id?: string } } }

export interface RazorpayOptions {
  key: string;
  amount: number;
  currency: string;
  name: string;
  description: string;
  order_id: string;
  handler: (response: RazorpaySuccess) => void;
  prefill?: { email?: string; contact?: string };
  notes?: Record<string, string>;
  theme?: { color?: string };
  modal?: { ondismiss?: () => void };
}

export interface RazorpayInstance {
  open(): void;
  on(event: "payment.failed", cb: (response: RazorpayFailure) => void): void;
}

declare global {
  interface Window { Razorpay?: new (options: RazorpayOptions) => RazorpayInstance }
}

export type PayResult =
  | { status: "success"; payment_id: string; signature: string }
  | { status: "cancelled" }
  | { status: "error"; message: string };

let loading: Promise<void> | null = null;

/** Injects checkout.js once; resolves when `window.Razorpay` is available. */
export function loadCheckout(): Promise<void> {
  if (window.Razorpay) return Promise.resolve();
  loading ??= new Promise<void>((resolve, reject) => {
    const script = document.createElement("script");
    script.src = CHECKOUT_SRC;
    script.async = true;
    script.onload = () => resolve();
    script.onerror = () => { loading = null; script.remove(); reject(new Error("Payment page could not be loaded")); };
    document.head.appendChild(script);
  });
  return loading;
}

/** Opens checkout for a server-created order and settles exactly once. After `payment.failed` the modal
 * stays open so the student can retry there: a later success still wins, and closing the modal reports
 * the last failure instead of a plain cancel. */
export async function payOrder(order: FeeOrder, themeColor = "#5c7d1f"): Promise<PayResult> {
  try {
    await loadCheckout();
  } catch {
    return { status: "error", message: "The payment page could not be loaded. Check your connection and try again." };
  }
  const Razorpay = window.Razorpay;
  if (!Razorpay) return { status: "error", message: "The payment page could not be loaded." };
  return new Promise<PayResult>((resolve) => {
    let done = false;
    let failure: string | null = null;
    const settle = (result: PayResult) => { if (!done) { done = true; resolve(result); } };
    const prefill: RazorpayOptions["prefill"] = {};
    if (order.prefill.email) prefill.email = order.prefill.email;
    if (order.prefill.contact) prefill.contact = order.prefill.contact;
    const rzp = new Razorpay({
      key: order.key_id,
      amount: order.amount_paise,
      currency: order.currency,
      name: order.name,
      description: order.description,
      order_id: order.provider_order_id,
      prefill,
      theme: { color: themeColor },
      handler: (r) => settle({ status: "success", payment_id: r.razorpay_payment_id, signature: r.razorpay_signature }),
      modal: { ondismiss: () => settle(failure ? { status: "error", message: failure } : { status: "cancelled" }) },
    });
    rzp.on("payment.failed", (r) => { failure = r.error?.description || "The payment failed."; });
    rzp.open();
  });
}
