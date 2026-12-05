import { useState, type FormEvent } from "react";
import { FirebaseError } from "firebase/app";
import { signInWithEmailAndPassword, signOut } from "firebase/auth";
import { firebaseAuth } from "./firebase";

function errorMessage(error: unknown): string {
  if (error instanceof FirebaseError) {
    if (["auth/invalid-credential", "auth/user-not-found", "auth/wrong-password"].includes(error.code)) {
      return "Incorrect email or password.";
    }
    if (error.code === "auth/invalid-email") return "Enter a valid email address.";
    if (error.code === "auth/network-request-failed") return "Check your connection and try again.";
  }
  return error instanceof Error ? error.message : "Email sign-in failed. Please try again.";
}

export default function FirebaseEmailSignIn({ onCredential }: { onCredential(idToken: string): Promise<void> }) {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError(null);
    let auth: ReturnType<typeof firebaseAuth> | null = null;
    try {
      auth = firebaseAuth();
      const credential = await signInWithEmailAndPassword(auth, email.trim(), password);
      await credential.user.reload();
      const user = auth.currentUser;
      if (!user?.emailVerified) throw new Error("Verify your email address before signing in.");
      await onCredential(await user.getIdToken());
    } catch (reason) {
      setError(errorMessage(reason));
    } finally {
      if (auth) await signOut(auth).catch(() => undefined);
      setBusy(false);
    }
  }

  return <form className="email-sign-in" onSubmit={submit}>
    <p className="muted">Or sign in with email</p>
    <label>Email address<input type="email" value={email} onChange={(event) => setEmail(event.target.value)} autoComplete="email" required /></label>
    <label>Password<input type="password" value={password} onChange={(event) => setPassword(event.target.value)} autoComplete="current-password" required /></label>
    {error && <p className="error" role="alert">{error}</p>}
    <button disabled={busy}>{busy ? "Signing in..." : "Sign in with email"}</button>
  </form>;
}
