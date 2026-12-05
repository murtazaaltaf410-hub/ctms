import { getApp, getApps, initializeApp } from "firebase/app";
import { getAuth } from "firebase/auth";
import { config } from "../config";

export function firebaseAuth() {
  const { apiKey, authDomain, projectId, appId } = config.firebase;
  if (!apiKey || !authDomain || !projectId || !appId) {
    throw new Error("Email sign-in is not configured.");
  }
  const app = getApps().length ? getApp() : initializeApp({ apiKey, authDomain, projectId, appId });
  return getAuth(app);
}
