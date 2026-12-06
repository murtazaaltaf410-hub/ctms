import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { expect, test, vi } from "vitest";
import Home from "./Home";

const client = vi.hoisted(() => ({ get: vi.fn(), listAll: vi.fn() }));
vi.mock("../../api/client", () => client);
vi.mock("./BusCard", () => ({ default: () => <p>Bus card</p> }));
vi.mock("./FeeBanner", () => ({ default: () => null }));

function renderHome() { return render(<MemoryRouter><Home /></MemoryRouter>); }

test("shows the next departure and route endpoints when no bus is active", async () => {
  client.get.mockImplementation((path: string) => path === "/me/bus" ? Promise.resolve(null) : Promise.resolve({ target: { label: "Science Block", stop_id: "first" }, etas: [], next_scheduled: "2026-11-11T09:30:00Z" }));
  client.listAll.mockResolvedValue([{ id: "route", name: "Hazratbal Loop", stops: [{ id: "first", name: "Science Block" }] }]);
  renderHome();
  expect(await screen.findByRole("heading", { name: /no bus running/i })).toBeTruthy();
  expect(screen.getByText("Science Block")).toBeTruthy();
  expect(screen.getByText(/next departure/i)).toBeTruthy();
});

test("renders ETA in minutes and labels stale data as last seen", async () => {
  client.get.mockImplementation((path: string) => path === "/me/bus" ? Promise.resolve({ label: "NC-01", plate: "JK01" }) : Promise.resolve({ target: { label: "Science Block", stop_id: null }, etas: [{ bus_id: "bus-1", label: "NC-01", state: "stale", status: "on_time", passed: false, eta_seconds: 360, capped: false }], next_scheduled: null }));
  client.listAll.mockResolvedValue([]);
  renderHome();
  expect(await screen.findByText("6 min")).toBeTruthy();
  expect(screen.getAllByText(/last seen/i).length).toBeGreaterThan(0);
  expect(screen.queryByText(/^live$/i)).toBeNull();
});
