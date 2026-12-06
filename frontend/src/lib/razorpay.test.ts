import { afterEach, beforeEach, expect, test, vi } from "vitest";
import type { FeeOrder } from "../api/types";
import { payOrder, type RazorpayFailure, type RazorpayOptions } from "./razorpay";

const order: FeeOrder = {
  order_id: "11111111-1111-1111-1111-111111111111", provider: "razorpay", key_id: "rzp_test_abc",
  provider_order_id: "order_123", amount_paise: 150000, currency: "INR", name: "CTMS",
  description: "Transport fee: Dec 2026", prefill: { email: "a@uok.edu.in", contact: null },
};

let options: RazorpayOptions;
let failed: ((r: RazorpayFailure) => void) | undefined;
const open = vi.fn();

beforeEach(() => {
  failed = undefined;
  window.Razorpay = vi.fn(function (this: unknown, o: RazorpayOptions) {
    options = o;
    return { open, on: (_: string, cb: (r: RazorpayFailure) => void) => { failed = cb; } };
  }) as unknown as typeof window.Razorpay;
});
afterEach(() => { delete window.Razorpay; open.mockReset(); });

test("passes the server order to checkout and resolves the payment on success", async () => {
  open.mockImplementation(() => options.handler({ razorpay_payment_id: "pay_1", razorpay_order_id: "order_123", razorpay_signature: "sig" }));
  await expect(payOrder(order)).resolves.toEqual({ status: "success", payment_id: "pay_1", signature: "sig" });
  expect(options).toMatchObject({ key: "rzp_test_abc", order_id: "order_123", amount: 150000, currency: "INR", prefill: { email: "a@uok.edu.in" } });
  expect(options.prefill).not.toHaveProperty("contact");
});

test("closing the modal is a cancel", async () => {
  open.mockImplementation(() => options.modal?.ondismiss?.());
  await expect(payOrder(order)).resolves.toEqual({ status: "cancelled" });
});

test("a failed payment is reported when the modal closes", async () => {
  open.mockImplementation(() => {
    failed?.({ error: { code: "BAD_REQUEST_ERROR", description: "Payment declined by bank" } });
    options.modal?.ondismiss?.();
  });
  await expect(payOrder(order)).resolves.toEqual({ status: "error", message: "Payment declined by bank" });
});

test("a retry inside the modal after a failure still succeeds, once", async () => {
  open.mockImplementation(() => {
    failed?.({ error: { code: "BAD_REQUEST_ERROR", description: "declined" } });
    options.handler({ razorpay_payment_id: "pay_2", razorpay_order_id: "order_123", razorpay_signature: "sig2" });
    options.modal?.ondismiss?.();
  });
  await expect(payOrder(order)).resolves.toEqual({ status: "success", payment_id: "pay_2", signature: "sig2" });
});

test("reports an error when checkout.js cannot load", async () => {
  delete window.Razorpay;
  const appended = vi.spyOn(document.head, "appendChild").mockImplementation((node) => {
    queueMicrotask(() => (node as HTMLScriptElement).onerror?.(new Event("error")));
    return node;
  });
  const result = await payOrder(order);
  expect(result.status).toBe("error");
  expect((appended.mock.calls[0][0] as HTMLScriptElement).src).toBe("https://checkout.razorpay.com/v1/checkout.js");
  appended.mockRestore();
});
