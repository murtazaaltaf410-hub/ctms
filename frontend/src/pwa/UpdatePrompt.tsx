/// <reference types="vite-plugin-pwa/react" />

import { useRegisterSW } from "virtual:pwa-register/react";

export default function UpdatePrompt() {
  const {
    needRefresh: [needRefresh],
    updateServiceWorker,
  } = useRegisterSW();

  if (!needRefresh) return null;

  return (
    <aside aria-label="Update available" role="dialog" className="pwa-prompt pwa-update">
      <strong>An update is ready</strong>
      <p>Refresh to use the latest CTMS version.</p>
      <button onClick={() => void updateServiceWorker(true)} type="button">Refresh now</button>
    </aside>
  );
}
