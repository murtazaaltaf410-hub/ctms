import { render, screen } from "@testing-library/react";
import { expect, test } from "vitest";
import DriverPage from "./DriverPage";

test("driver web page never offers Start trip", () => {
  render(<DriverPage />);

  expect(screen.getByText(/requires the CTMS Android app/i)).toBeTruthy();
  expect(screen.queryByRole("button", { name: /start trip/i })).toBeNull();
});
