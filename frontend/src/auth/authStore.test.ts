import { afterEach, expect, test, vi } from "vitest";
import { session } from "../api/client";
import { useAuth } from "./authStore";

afterEach(() => {
  session.clear();
  useAuth.setState({ user: null, ready: false, notice: null });
  vi.unstubAllGlobals();
});

test("googleLogin sends the Google ID token to the Google auth endpoint", async () => {
  const fetchMock = vi.fn().mockResolvedValue(new Response(JSON.stringify({
    access_token: "access-token",
    refresh_token: "refresh-token",
    user: { id: "student-id", name: "Student", role: "student" },
  }), { status: 200, headers: { "Content-Type": "application/json" } }));
  vi.stubGlobal("fetch", fetchMock);

  await useAuth.getState().googleLogin("google-id-token");

  expect(fetchMock).toHaveBeenCalledWith("http://localhost:8000/api/v1/auth/google", expect.objectContaining({
    method: "POST",
    body: JSON.stringify({ id_token: "google-id-token" }),
  }));
  expect(useAuth.getState().user).toMatchObject({ id: "student-id", role: "student" });
});

test("firebaseLogin sends the Firebase ID token to the Firebase auth endpoint", async () => {
  const fetchMock = vi.fn().mockResolvedValue(new Response(JSON.stringify({
    access_token: "access-token",
    refresh_token: "refresh-token",
    user: { id: "student-id", name: "Student", role: "student" },
  }), { status: 200, headers: { "Content-Type": "application/json" } }));
  vi.stubGlobal("fetch", fetchMock);

  await useAuth.getState().firebaseLogin("firebase-id-token");

  expect(fetchMock).toHaveBeenCalledWith("http://localhost:8000/api/v1/auth/firebase", expect.objectContaining({
    method: "POST",
    body: JSON.stringify({ id_token: "firebase-id-token" }),
  }));
  expect(useAuth.getState().user).toMatchObject({ id: "student-id", role: "student" });
});
