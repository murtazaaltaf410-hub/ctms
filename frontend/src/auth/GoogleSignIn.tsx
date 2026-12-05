import { useEffect, useRef, useState } from "react";
import { config } from "../config";

interface GoogleCredentialResponse {
  credential?: string;
}

interface GoogleIdentity {
  initialize(options: { client_id: string; callback: (response: GoogleCredentialResponse) => void }): void;
  renderButton(parent: HTMLElement, options: { theme: string; size: string; width?: number }): void;
}

declare global {
  interface Window {
    google?: { accounts: { id: GoogleIdentity } };
  }
}

const GIS_URL = "https://accounts.google.com/gsi/client";
let googleScript: Promise<void> | null = null;

function loadGoogleIdentity(): Promise<void> {
  if (window.google?.accounts.id) return Promise.resolve();
  if (googleScript) return googleScript;

  googleScript = new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = GIS_URL;
    script.async = true;
    script.onload = () => window.google?.accounts.id
      ? resolve()
      : reject(new Error("Google sign-in did not load."));
    script.onerror = () => reject(new Error("Google sign-in could not be loaded. Check your connection and try again."));
    document.head.append(script);
  });
  return googleScript;
}

export default function GoogleSignIn({ onCredential }: { onCredential(idToken: string): Promise<void> }) {
  const button = useRef<HTMLDivElement>(null);
  const credentialHandler = useRef(onCredential);
  const initialized = useRef(false);
  const [status, setStatus] = useState<"loading" | "ready" | "error">("loading");
  const [error, setError] = useState<string | null>(null);
  const [signingIn, setSigningIn] = useState(false);

  credentialHandler.current = onCredential;

  useEffect(() => {
    let active = true;
    if (!config.googleClientId) {
      setError("Google sign-in is not configured.");
      setStatus("error");
      return;
    }

    loadGoogleIdentity().then(() => {
      if (!active || !button.current || initialized.current) return;
      window.google!.accounts.id.initialize({
        client_id: config.googleClientId,
        callback: async ({ credential }) => {
          if (!credential) {
            setError("Google did not return a sign-in token. Please try again.");
            return;
          }
          setSigningIn(true);
          setError(null);
          try {
            await credentialHandler.current(credential);
          } catch {
            setError("Google sign-in failed. Please try again.");
          } finally {
            setSigningIn(false);
          }
        },
      });
      window.google!.accounts.id.renderButton(button.current, { theme: "outline", size: "large", width: 320 });
      initialized.current = true;
      setStatus("ready");
    }).catch((reason: unknown) => {
      if (!active) return;
      setError(reason instanceof Error ? reason.message : "Google sign-in could not be loaded.");
      setStatus("error");
    });

    return () => { active = false; };
  }, []);

  return (
    <div aria-busy={status === "loading" || signingIn}>
      {status === "loading" && <p className="muted">Loading Google sign-in…</p>}
      <div ref={button} hidden={status !== "ready" || signingIn} />
      {signingIn && <p className="muted">Signing in with Google…</p>}
      {error && <p className="error" role="alert">{error}</p>}
    </div>
  );
}
