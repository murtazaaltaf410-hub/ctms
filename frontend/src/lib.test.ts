import { expect, test } from "vitest";
import { config } from "./config";
import { isStale } from "./lib";

test("isStale is true past the configured threshold", () => {
  const old = new Date(Date.now() - config.staleBusAfterMs - 1000).toISOString();

  expect(isStale(old)).toBe(true);
  expect(isStale(new Date().toISOString())).toBe(false);
});
