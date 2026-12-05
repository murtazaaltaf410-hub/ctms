# CTMS web (React + Vite + TS)

    cp .env.example .env
    npm install
    npm run dev               # http://localhost:5173

Server must allow this origin in CORS (see Phase 1). Endpoint paths: src/api/endpoints.ts.
Assumed response shapes: src/api/types.ts. Verify both against docs/v1/server-contract.md.

## Email login

Students and administrators sign in with Firebase email/password, then the browser exchanges the Firebase ID token with `POST /api/v1/auth/firebase`. In the Firebase console, register a Web app and copy its configuration into `.env`:

    VITE_FIREBASE_API_KEY=...
    VITE_FIREBASE_AUTH_DOMAIN=...
    VITE_FIREBASE_PROJECT_ID=...
    VITE_FIREBASE_APP_ID=...

Enable Email/Password in Firebase Authentication and add `localhost` to Authentication → Settings → Authorized domains for local development. The browser origin also needs to be registered on the Google Web OAuth client before Google Sign-In can work.
