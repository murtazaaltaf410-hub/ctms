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
