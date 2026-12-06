import { render, screen } from "@testing-library/react";
import { expect, test, vi } from "vitest";
import BusCard from "./BusCard";

const client = vi.hoisted(() => ({ get: vi.fn() }));
vi.mock("../../api/client", () => client);

test("renders the essential bus-card details", async () => {
  client.get.mockResolvedValue({ card_no: "UOK-2026-1a2b3c4d", name: "Ayesha Khan", route_name: "Hazratbal Loop", bus_label: "NC-01", valid_until: "2027-07-31" });
  render(<BusCard />);
  expect(await screen.findByText("Ayesha Khan")).toBeTruthy();
  expect(screen.getByText(/valid until 2027-07-31/i)).toBeTruthy();
});

test("shows the overdue fee ribbon with its start date", async () => {
  client.get.mockResolvedValue({ card_no: "UOK-1", name: "Ayesha Khan", route_name: null, bus_label: null, valid_until: "2027-07-31", fee_status: "overdue", fee_overdue_since: "2026-12-11" });
  render(<BusCard />);
  expect(await screen.findByText(/fee overdue since 11 dec 2026/i)).toBeTruthy();
});

test("no fee ribbon when paid or payments are disabled", async () => {
  client.get.mockResolvedValue({ card_no: "UOK-1", name: "Ayesha Khan", route_name: null, bus_label: null, valid_until: "2027-07-31", fee_status: "no_fee", fee_overdue_since: null });
  render(<BusCard />);
  await screen.findByText("Ayesha Khan");
  expect(screen.queryByText(/fee (due|overdue)/i)).toBeNull();
});
