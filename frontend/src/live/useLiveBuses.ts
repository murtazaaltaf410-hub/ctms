import { useEffect } from "react";
import { config } from "../config";
import { get, session } from "../api/client";
import { paths } from "../api/endpoints";
import type { BusFix } from "../api/types";
import { useLive } from "./liveStore";

// Opens /ws/live, sends the auth message first (token never in URL), sends a 25s
// heartbeat, reconnects with backoff + jitter, and polls REST while down.
export function useLiveBuses() {
  useEffect(() => {
    const { upsert, setStatus } = useLive.getState();
    const remove = (useLive.getState() as { remove?: (busId: string) => void }).remove;
    let ws: WebSocket | null = null;
    let stopped = false;
    let tries = 0;
    let retry: number | undefined;
    let poll: number | undefined;
    let heartbeat: number | undefined;
    let syncVersion = 0;
    let syncingSocket: WebSocket | null = null;
    let queued: Record<string, unknown>[] = [];
    type Delay = Pick<BusFix, "delay_seconds" | "delayed_since" | "stop_report">;
    const pendingStatus = new Map<string, { trip_id?: string; status?: string; note?: string | null; hasNote: boolean; delay?: Delay }>();

    // A bus_status message replaces the delay and stop report as a whole.
    const delayOf = (message: Record<string, unknown>): Delay | undefined =>
      message.delay_seconds === undefined && message.delayed_since === undefined && message.stop_report === undefined
        ? undefined
        : {
            delay_seconds: (message.delay_seconds as number | null | undefined) ?? null,
            delayed_since: (message.delayed_since as string | null | undefined) ?? null,
            stop_report: (message.stop_report as BusFix["stop_report"]) ?? null,
          };

    const applyStatus = (busId: string, message: Record<string, unknown>) => {
      const status = message.status === undefined ? undefined : String(message.status);
      const note = message.note === undefined ? undefined : (message.note as string | null);
      const tripId = message.trip_id ? String(message.trip_id) : undefined;
      const delay = delayOf(message);
      const existing = useLive.getState().buses[busId];
      if (existing) {
        upsert({ ...existing, ...delay, trip_id: tripId ?? existing.trip_id, status: status ?? existing.status,
          note: message.note === undefined ? existing.note : note, updated_at: new Date().toISOString() });
        return;
      }
      // The server's connect snapshot has no coordinates. Keep it until a position arrives.
      pendingStatus.set(busId, { trip_id: tripId, status, note, hasNote: message.note !== undefined, delay });
    };

    const snapshot = async () => {
      try {
        const r = await get<{ items: BusFix[] } | BusFix[]>(paths.liveBuses);
        (Array.isArray(r) ? r : r.items).forEach((fix) => {
          const status = pendingStatus.get(fix.bus_id);
          pendingStatus.delete(fix.bus_id);
          upsert({ ...fix, ...status?.delay, trip_id: status?.trip_id ?? fix.trip_id, status: status?.status ?? fix.status,
            note: status?.hasNote ? status.note : fix.note });
        });
      } catch {
        /* shown via status */
      }
    };

    const clearTimer = (timer: number | undefined, clear: (id: number) => void) => {
      if (timer !== undefined) clear(timer);
    };

    const startPolling = () => {
      if (poll === undefined && !document.hidden) poll = window.setInterval(snapshot, config.pollFallbackMs);
    };

    const stopPolling = () => {
      clearTimer(poll, clearInterval);
      poll = undefined;
    };

    const handleMessage = (m: Record<string, unknown>) => {
      const type = m.type as string | undefined;

      if (type === "auth_ok" || type === "ready" || type === "pong") {
        tries = 0;
        setStatus("live");
        stopPolling();
      } else if (type === "bus_position") {
        const busId = String(m.bus_id);
        const status = pendingStatus.get(busId);
        pendingStatus.delete(busId);
        const existing = useLive.getState().buses[busId];
        upsert({
          ...existing,
          ...status?.delay,
          bus_id: busId,
          trip_id: status?.trip_id ?? (m.trip_id ? String(m.trip_id) : existing?.trip_id),
          lat: Number(m.lat),
          lng: Number(m.lng),
          heading: typeof m.heading === "number" ? m.heading : undefined,
          speed: typeof m.speed === "number" ? m.speed : undefined,
          speed_mps: typeof m.speed === "number" ? m.speed : undefined,
          recorded_at: m.recorded_at ? String(m.recorded_at) : undefined,
          updated_at: m.recorded_at ? String(m.recorded_at) : new Date().toISOString(),
          state: "live",
          status: status?.status ?? existing?.status,
          note: status?.hasNote ? status.note : existing?.note,
        });
      } else if (type === "bus_status") {
        applyStatus(String(m.bus_id), m);
      } else if (type === "trip_started") {
        void snapshot();
      } else if (type === "trip_ended") {
        const busId = String(m.bus_id);
        pendingStatus.delete(busId);
        if (remove) {
          remove(busId);
        } else {
          const existing = useLive.getState().buses?.[busId];
          if (existing) upsert({ ...existing, state: "offline", updated_at: new Date().toISOString() });
        }
      }
    };

    const connect = () => {
      if (stopped || document.hidden || ws?.readyState === WebSocket.OPEN || ws?.readyState === WebSocket.CONNECTING) return;
      clearTimer(retry, clearTimeout);
      retry = undefined;
      setStatus("connecting");
      const socket = new WebSocket(config.wsUrl);
      ws = socket;

      socket.onopen = () => {
        if (stopped || socket !== ws) return;
        if (document.hidden) {
          socket.close();
          return;
        }
        socket.send(JSON.stringify({ type: "auth", token: session.access }));
        tries = 0;
        setStatus("live");
        stopPolling();
        heartbeat = window.setInterval(() => {
          if (socket.readyState === WebSocket.OPEN) {
            socket.send(JSON.stringify({ type: "ping" }));
          }
        }, 25_000);

        const version = ++syncVersion;
        syncingSocket = socket;
        queued = [];
        void snapshot().finally(() => {
          if (stopped || socket !== ws || version !== syncVersion) return;
          syncingSocket = null;
          const events = queued;
          queued = [];
          events.forEach(handleMessage);
        });
      };

      socket.onmessage = (ev) => {
        try {
          const m = JSON.parse(ev.data) as Record<string, unknown>;
          if (syncingSocket === socket) queued.push(m);
          else handleMessage(m);
        } catch {
          /* ignore malformed */
        }
      };

      socket.onclose = () => {
        if (socket !== ws) return;
        clearTimer(heartbeat, clearInterval);
        heartbeat = undefined;
        ++syncVersion;
        syncingSocket = null;
        queued = [];
        if (stopped) return;
        setStatus("offline");
        if (document.hidden) return;
        startPolling();
        const delay =
          Math.min(config.ws.backoffBaseMs * 2 ** tries++, config.ws.backoffMaxMs) *
          (0.5 + Math.random() / 2);
        retry = window.setTimeout(connect, delay);
      };
    };

    connect();

    const recover = () => {
      if (stopped || document.hidden) return;
      tries = 0;
      void snapshot();
      connect();
    };
    const vis = () => {
      if (document.hidden) {
        clearTimer(retry, clearTimeout);
        retry = undefined;
        stopPolling();
      } else {
        recover();
      }
    };
    document.addEventListener("visibilitychange", vis);
    window.addEventListener("online", recover);
    window.addEventListener("pageshow", recover);

    return () => {
      stopped = true;
      clearTimer(retry, clearTimeout);
      stopPolling();
      clearTimer(heartbeat, clearInterval);
      document.removeEventListener("visibilitychange", vis);
      window.removeEventListener("online", recover);
      window.removeEventListener("pageshow", recover);
      ws?.close();
    };
  }, []);
}
