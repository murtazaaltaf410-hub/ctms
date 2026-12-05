import { act, renderHook } from "@testing-library/react";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { useLive } from "./liveStore";
import { useLiveBuses } from "./useLiveBuses";

class FakeWebSocket {
  static readonly CONNECTING = 0;
  static readonly OPEN = 1;
  static readonly CLOSED = 3;
  static instances: FakeWebSocket[] = [];
  readyState = FakeWebSocket.CONNECTING;
  sent: string[] = [];
  onopen: ((event: Event) => void) | null = null;
  onmessage: ((event: MessageEvent) => void) | null = null;
  onclose: ((event: CloseEvent) => void) | null = null;

  constructor(readonly url: string) { FakeWebSocket.instances.push(this); }
  send(data: string) { this.sent.push(data); }
  close() { this.readyState = FakeWebSocket.CLOSED; this.onclose?.(new CloseEvent("close")); }
  open() { this.readyState = FakeWebSocket.OPEN; this.onopen?.(new Event("open")); }
  message(data: object) { this.onmessage?.(new MessageEvent("message", { data: JSON.stringify(data) })); }
  serverClose() { this.readyState = FakeWebSocket.CLOSED; this.onclose?.(new CloseEvent("close")); }
}

const setHidden = (hidden: boolean) => Object.defineProperty(document, "hidden", { configurable: true, value: hidden });
const flush = async () => { await act(async () => { await Promise.resolve(); await Promise.resolve(); }); };

beforeEach(() => {
  vi.useFakeTimers();
  FakeWebSocket.instances = [];
  setHidden(false);
  vi.stubGlobal("WebSocket", FakeWebSocket);
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response(JSON.stringify([]), {
    status: 200, headers: { "Content-Type": "application/json" },
  })));
  useLive.setState({ buses: {}, status: "offline" });
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  setHidden(false);
});

test("reconciles a REST snapshot before applying socket events and retains status-only data", async () => {
  const fetchMock = vi.mocked(fetch);
  fetchMock.mockResolvedValueOnce(new Response(JSON.stringify([{
    bus_id: "bus-1", trip_id: "trip-1", lat: 34.1, lng: 74.8, status: "on_time", updated_at: "2026-01-01T00:00:00Z",
  }]), { status: 200, headers: { "Content-Type": "application/json" } }));
  const { unmount } = renderHook(() => useLiveBuses());
  const socket = FakeWebSocket.instances[0];

  act(() => {
    socket.open();
    socket.message({ type: "bus_status", bus_id: "bus-1", trip_id: "trip-1", status: "delayed", note: "Traffic" });
    socket.message({ type: "bus_status", bus_id: "bus-2", trip_id: "trip-2", status: "breakdown", note: "Awaiting help" });
  });
  await flush();

  expect(socket.sent).toContain(JSON.stringify({ type: "auth", token: null }));
  expect(useLive.getState().buses["bus-1"]).toMatchObject({ status: "delayed", note: "Traffic", lat: 34.1 });
  expect(useLive.getState().buses["bus-2"]).toBeUndefined();

  act(() => socket.message({ type: "bus_position", bus_id: "bus-2", trip_id: "trip-2", lat: 34.2, lng: 74.9, speed: 4 }));
  expect(useLive.getState().buses["bus-2"]).toMatchObject({ status: "breakdown", note: "Awaiting help", lat: 34.2, lng: 74.9 });
  unmount();
});

test("does not reconnect while hidden and reconnects with snapshots on visibility, online, and pageshow", async () => {
  const fetchMock = vi.mocked(fetch);
  const { unmount } = renderHook(() => useLiveBuses());
  const first = FakeWebSocket.instances[0];
  act(() => first.open());
  await flush();
  expect(fetchMock).toHaveBeenCalledTimes(1);

  act(() => first.serverClose());
  setHidden(true);
  act(() => document.dispatchEvent(new Event("visibilitychange")));
  await act(async () => { await vi.advanceTimersByTimeAsync(60_000); });
  expect(FakeWebSocket.instances).toHaveLength(1);

  setHidden(false);
  act(() => document.dispatchEvent(new Event("visibilitychange")));
  expect(FakeWebSocket.instances).toHaveLength(2);
  act(() => FakeWebSocket.instances[1].open());
  await flush();
  expect(fetchMock).toHaveBeenCalledTimes(3);

  act(() => window.dispatchEvent(new Event("online")));
  await flush();
  expect(fetchMock).toHaveBeenCalledTimes(4);
  act(() => window.dispatchEvent(new Event("pageshow")));
  await flush();
  expect(fetchMock).toHaveBeenCalledTimes(5);
  unmount();
});
