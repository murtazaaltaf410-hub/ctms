import { render, screen } from "@testing-library/react";
import { beforeEach, expect, test, vi } from "vitest";
import { MemoryRouter } from "react-router-dom";
import { RequireApproved } from "./Register";
import { useAuth } from "../../auth/authStore";

const client = vi.hoisted(() => ({ get: vi.fn(), listAll: vi.fn().mockResolvedValue([]), put: vi.fn(), putRaw: vi.fn() }));
vi.mock("../../api/client", () => ({ ...client, ApiError: class ApiError extends Error {} }));

beforeEach(() => {
  useAuth.setState({ user: { id: "student", name: "Student", role: "student" }, ready: true });
  client.get.mockReset();
});

test("shows registration form when the student has no registration", async () => {
  client.get.mockResolvedValue(null);
  render(<MemoryRouter><RequireApproved /></MemoryRouter>);
  expect(await screen.findByRole("heading", { name: /student registration/i })).toBeTruthy();
});

test("holds a pending student outside the approved routes", async () => {
  client.get.mockResolvedValue({ status: "pending", admin_note: null });
  render(<MemoryRouter><RequireApproved /></MemoryRouter>);
  expect(await screen.findByRole("heading", { name: /registration pending/i })).toBeTruthy();
  expect(screen.queryByText(/student registration/i)).toBeNull();
});
