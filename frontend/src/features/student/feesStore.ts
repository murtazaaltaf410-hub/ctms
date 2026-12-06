import { create } from "zustand";
import { ApiError, get } from "../../api/client";
import { paths } from "../../api/endpoints";
import type { MyFees } from "../../api/types";

// One fetch of GET /me/fees shared by the nav link, the Home banner and the Fees page. A 404 means
// payments are disabled (`payments_enabled` false); any other failure keeps the last good data.
type FeesState = {
  state: "unknown" | "loading" | "disabled" | "error" | "ready";
  fees: MyFees | null;
  load(force?: boolean): Promise<MyFees | null>;
  set(fees: MyFees): void;
  reset(): void;
};

export const useFees = create<FeesState>((set, getState) => ({
  state: "unknown",
  fees: null,
  async load(force = false) {
    const current = getState();
    if (!force && (current.state === "ready" || current.state === "disabled" || current.state === "loading")) return current.fees;
    set({ state: "loading" });
    try {
      const fees = await get<MyFees>(paths.fees);
      set({ state: "ready", fees });
      return fees;
    } catch (cause) {
      const disabled = cause instanceof ApiError && cause.status === 404;
      set({ state: disabled ? "disabled" : "error", fees: disabled ? null : getState().fees });
      return null;
    }
  },
  set: (fees) => set({ state: "ready", fees }),
  reset: () => set({ state: "unknown", fees: null }),
}));

const inr = new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR" });

/** Integer paise -> "₹1,500.00". Money stays integer until display. */
export const formatPaise = (paise: number) => inr.format(paise / 100);

/** "2026-12-01" -> "Dec 2026". UTC so a negative-offset browser never shows the previous month. */
export const periodLabel = (period: string) =>
  new Date(`${period.slice(0, 10)}T00:00:00Z`).toLocaleDateString("en-IN", { month: "short", year: "numeric", timeZone: "UTC" });

/** "2026-12-11" -> "11 Dec 2026". */
export const dayLabel = (day: string) =>
  new Date(`${day.slice(0, 10)}T00:00:00Z`).toLocaleDateString("en-IN", { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
