import { render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, expect, test, vi } from "vitest";
import FeeBanner from "./FeeBanner";
import { useFees } from "./feesStore";

const client = vi.hoisted(() => ({ get: vi.fn() }));
vi.mock("../../api/client", async (actual) => ({ ...(await actual<typeof import("../../api/client")>()), ...client }));
const { ApiError } = await import("../../api/client");

beforeEach(() => { useFees.getState().reset(); client.get.mockReset(); });
const renderBanner = () => render(<MemoryRouter><FeeBanner /></MemoryRouter>);

test("links to the fees page when the fee is overdue", async () => {
  client.get.mockResolvedValue({ fee_status: "overdue", dues: [], payable_periods: [] });
  renderBanner();
  expect((await screen.findByRole("link", { name: /pay fees/i })).getAttribute("href")).toBe("/fees");
});

test("renders nothing when payments are disabled", async () => {
  client.get.mockRejectedValue(new ApiError(404, "NOT_FOUND", "Not found"));
  const { container } = renderBanner();
  await waitFor(() => expect(useFees.getState().state).toBe("disabled"));
  expect(container.textContent).toBe("");
});
