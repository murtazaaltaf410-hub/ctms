import { expect, test, vi } from "vitest";
import { putRaw } from "./client";

test("putRaw sends the photo as an image request body", async () => {
  const fetchMock = vi.fn().mockResolvedValue(new Response(JSON.stringify({ ok: true }), { status: 200 }));
  vi.stubGlobal("fetch", fetchMock);

  await putRaw("/me/registration/photo", new Blob(["image"], { type: "image/jpeg" }), "image/jpeg");

  const [, init] = fetchMock.mock.calls[0] as [string, RequestInit];
  expect(init.method).toBe("PUT");
  expect(new Headers(init.headers).get("Content-Type")).toBe("image/jpeg");
  expect(init.body).toBeInstanceOf(Blob);
  vi.unstubAllGlobals();
});
