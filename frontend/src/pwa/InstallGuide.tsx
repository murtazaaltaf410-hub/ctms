import { useEffect, useState } from "react";

function isIosSafari() {
  const userAgent = navigator.userAgent;
  return /iPad|iPhone|iPod/.test(userAgent) && !/CriOS|FxiOS|OPiOS|EdgiOS/.test(userAgent);
}

function isStandalone() {
  return window.matchMedia("(display-mode: standalone)").matches || (navigator as Navigator & { standalone?: boolean }).standalone === true;
}

export default function InstallGuide() {
  const [visible, setVisible] = useState(false);

  useEffect(() => {
    setVisible(isIosSafari() && !isStandalone());
  }, []);

  if (!visible) return null;

  return (
    <aside aria-label="Install CTMS" role="dialog" className="pwa-prompt">
      <strong>Install CTMS</strong>
      <p>In Safari, tap Share, then choose <strong>Add to Home Screen</strong> for quicker access to live bus updates.</p>
      <button className="ghost" onClick={() => setVisible(false)} type="button">Not now</button>
    </aside>
  );
}
