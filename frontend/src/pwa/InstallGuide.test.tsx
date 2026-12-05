import { fireEvent, render, screen } from "@testing-library/react";
import { afterEach, expect, test, vi } from "vitest";
import InstallGuide from "./InstallGuide";

const originalUserAgent = navigator.userAgent;

afterEach(() => {
  Object.defineProperty(navigator, "userAgent", { configurable: true, value: originalUserAgent });
  Object.defineProperty(window, "matchMedia", { configurable: true, value: undefined });
});

test("shows Safari on iOS instructions until dismissed", async () => {
  Object.defineProperty(navigator, "userAgent", { configurable: true, value: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) Version/17.0 Mobile/15E148 Safari/604.1" });
  Object.defineProperty(window, "matchMedia", { configurable: true, value: vi.fn(() => ({ matches: false })) });

  render(<InstallGuide />);
  expect(await screen.findByRole("dialog", { name: /install ctms/i })).toBeTruthy();
  expect(screen.getByText(/add to home screen/i)).toBeTruthy();

  fireEvent.click(screen.getByRole("button", { name: /not now/i }));
  expect(screen.queryByRole("dialog")).toBeNull();
});

test("does not show outside iOS Safari", async () => {
  Object.defineProperty(navigator, "userAgent", { configurable: true, value: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120.0" });
  Object.defineProperty(window, "matchMedia", { configurable: true, value: vi.fn(() => ({ matches: false })) });

  render(<InstallGuide />);
  await Promise.resolve();
  expect(screen.queryByRole("dialog")).toBeNull();
});
