import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, expect, test, vi } from "vitest";
import type { MyFees } from "../../api/types";
import Fees from "./Fees";
import { useFees } from "./feesStore";

const client = vi.hoisted(() => ({ get: vi.fn(), post: vi.fn() }));
vi.mock("../../api/client", async (actual) => ({ ...(await actual<typeof import("../../api/client")>()), ...client }));
const rzp = vi.hoisted(() => ({ payOrder: vi.fn() }));
vi.mock("../../lib/razorpay", () => rzp);
const { ApiError } = await import("../../api/client");

const due = (id: string, period: string, status: "due" | "paid" = "due") =>
  ({ id, period, amount_paise: 150000, status, paid_via: status === "paid" ? "razorpay" as const : null, settled_at: null, overdue: false });
const unpaid: MyFees = {
  fee_status: "overdue", currency: "INR", monthly_fee_paise: 150000, due_day: 1, grace_days: 10,
  dues: [due("nov", "2026-11-01"), due("oct", "2026-10-01")],
  payable_periods: [
    { period: "2026-10-01", amount_paise: 150000, required: true },
    { period: "2026-11-01", amount_paise: 150000, required: false },
    { period: "2026-12-01", amount_paise: 150000, required: false },
  ],
};
const paid: MyFees = { ...unpaid, fee_status: "paid", dues: [due("nov", "2026-11-01", "paid"), due("oct", "2026-10-01", "paid")],
  payable_periods: [{ period: "2026-12-01", amount_paise: 150000, required: false }] };
const order = { order_id: "ord-1", provider: "razorpay", key_id: "rzp_test", provider_order_id: "order_1", amount_paise: 300000,
  currency: "INR", name: "CTMS", description: "Transport fee", prefill: { email: null, contact: null } };

function renderFees() {
  return render(<MemoryRouter initialEntries={["/fees"]}><Routes>
    <Route path="/fees" element={<Fees pollIntervalMs={0} pollAttempts={3} />} />
    <Route path="/home" element={<p>Home page</p>} />
  </Routes></MemoryRouter>);
}
const box = (month: RegExp) => screen.getByRole("checkbox", { name: month }) as HTMLInputElement;

beforeEach(() => { useFees.getState().reset(); client.get.mockReset(); client.post.mockReset(); rzp.payOrder.mockReset(); });

test("payments disabled (404) hides the page", async () => {
  client.get.mockRejectedValue(new ApiError(404, "NOT_FOUND", "Not found"));
  renderFees();
  expect(await screen.findByText("Home page")).toBeTruthy();
});

test("selection is an oldest-first prefix with the oldest unpaid month locked", async () => {
  client.get.mockResolvedValue(unpaid);
  renderFees();
  await screen.findByText(/pay ₹3,000/i);
  expect(box(/oct 2026/i).checked).toBe(true);
  expect(box(/oct 2026/i).disabled).toBe(true);
  expect(box(/nov 2026/i).checked).toBe(true);
  expect(box(/dec 2026/i).checked).toBe(false);
  fireEvent.click(box(/dec 2026/i));
  expect(box(/nov 2026/i).checked && box(/dec 2026/i).checked).toBe(true);
  expect(screen.getByRole("button", { name: /pay ₹4,500/i })).toBeTruthy();
  fireEvent.click(box(/nov 2026/i));
  expect(box(/oct 2026/i).checked).toBe(true);
  expect(box(/nov 2026/i).checked || box(/dec 2026/i).checked).toBe(false);
  expect(screen.getByRole("button", { name: /pay ₹1,500/i })).toBeTruthy();
});

test("a payment still being confirmed polls GET /me/fees until settled", async () => {
  client.get.mockResolvedValueOnce(unpaid).mockResolvedValueOnce(unpaid).mockResolvedValue(paid);
  client.post.mockImplementation((path: string) => Promise.resolve(path === "/me/fees/orders" ? order : unpaid));
  rzp.payOrder.mockResolvedValue({ status: "success", payment_id: "pay_1", signature: "sig" });
  renderFees();
  fireEvent.click(await screen.findByRole("button", { name: /pay ₹3,000/i }));
  expect(await screen.findByText(/payment successful/i)).toBeTruthy();
  expect(client.post).toHaveBeenCalledWith("/me/fees/orders", { periods: ["2026-10-01", "2026-11-01"] });
  expect(client.post).toHaveBeenCalledWith("/me/fees/orders/ord-1/verify", { provider_payment_id: "pay_1", signature: "sig" });
  expect(client.get.mock.calls.filter(([p]) => p === "/me/fees").length).toBeGreaterThanOrEqual(3);
  expect(screen.getByText(/oct 2026 · paid online/i)).toBeTruthy();
});

test("a cancelled checkout can be retried", async () => {
  client.get.mockResolvedValue(unpaid);
  client.post.mockResolvedValue(order);
  rzp.payOrder.mockResolvedValue({ status: "cancelled" });
  renderFees();
  fireEvent.click(await screen.findByRole("button", { name: /pay ₹3,000/i }));
  expect(await screen.findByText(/payment cancelled/i)).toBeTruthy();
  await waitFor(() => expect((screen.getByRole("button", { name: /pay ₹3,000/i }) as HTMLButtonElement).disabled).toBe(false));
});

test("paid months open a printable receipt", async () => {
  client.get.mockImplementation((path: string) => Promise.resolve(path === "/me/fees" ? paid : {
    due_id: "oct", student_name: "Ayesha Khan", enrollment_no: "UOK1", route_name: "Hazratbal Loop", period: "2026-10-01",
    amount_paise: 150000, currency: "INR", paid_via: "cash", provider_payment_id: null, cash_receipt_no: "R-77", settled_at: "2026-10-05T06:00:00Z" }));
  renderFees();
  fireEvent.click((await screen.findAllByRole("button", { name: /receipt/i }))[0]);
  expect(await screen.findByRole("heading", { name: /transport fee receipt/i })).toBeTruthy();
  expect(screen.getByText("R-77")).toBeTruthy();
  expect(screen.getByRole("button", { name: /print/i })).toBeTruthy();
});
