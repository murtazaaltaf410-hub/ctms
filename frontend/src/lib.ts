import { config } from "./config";
export const kmh = (mps = 0) => Math.round(mps * 3.6);
export const ago = (iso: string) => {
  const s = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 1000));
  return s < 60 ? `${s}s ago` : `${Math.round(s / 60)} min ago`;
};
export const isStale = (iso: string) => Date.now() - new Date(iso).getTime() > config.staleBusAfterMs;
const statusLabels: Record<string, string> = { on_time: "On time", delayed: "Delayed", breakdown: "Breakdown" };

/** "On time", "Delayed · 7 min". Counts from `delayed_since` so the minutes keep moving between
 *  messages, falling back to `delay_seconds`. */
export function statusText(
  status: string | undefined,
  delay: { delay_seconds?: number | null; delayed_since?: string | null } = {},
  now = Date.now(),
): string {
  const label = statusLabels[status ?? ""] ?? (status ?? "").replaceAll("_", " ");
  if (!status || status === "on_time") return label;
  const seconds = delay.delayed_since
    ? Math.max(0, (now - new Date(delay.delayed_since).getTime()) / 1000)
    : delay.delay_seconds ?? null;
  if (seconds === null) return label;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 1) return `${label} · <1 min`;
  if (minutes < 60) return `${label} · ${minutes} min`;
  const rest = minutes % 60;
  return `${label} · ${Math.floor(minutes / 60)} h${rest ? ` ${rest} min` : ""}`;
}

export const localTime = (iso: string) =>
  new Date(iso).toLocaleTimeString("en-IN", { timeZone: config.timezone, hour: "2-digit", minute: "2-digit" });
