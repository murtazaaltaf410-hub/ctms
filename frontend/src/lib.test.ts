import { expect, test } from "vitest";
import { config } from "./config";
import { isStale, statusText } from "./lib";

test("isStale is true past the configured threshold", () => {
  const old = new Date(Date.now() - config.staleBusAfterMs - 1000).toISOString();

  expect(isStale(old)).toBe(true);
  expect(isStale(new Date().toISOString())).toBe(false);
});

test("statusText shows delay minutes, counting from delayed_since", () => {
  const now = Date.parse("2026-11-09T04:00:00Z");
  expect(statusText("on_time", {}, now)).toBe("On time");
  expect(statusText("delayed", {}, now)).toBe("Delayed");
  expect(statusText("delayed", { delayed_since: "2026-11-09T03:53:00Z", delay_seconds: 60 }, now)).toBe("Delayed · 7 min");
  expect(statusText("delayed", { delay_seconds: 420 }, now)).toBe("Delayed · 7 min");
  expect(statusText("breakdown", { delay_seconds: 3900 }, now)).toBe("Breakdown · 1 h 5 min");
});
