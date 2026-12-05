import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";
import { VitePWA } from "vite-plugin-pwa";
export default defineConfig({
  plugins: [
    react(),
    VitePWA({
      registerType: "prompt",
      manifest: {
        name: "CTMS Campus Bus Tracker",
        short_name: "CTMS",
        description: "University of Kashmir campus bus tracking.",
        start_url: "/",
        scope: "/",
        display: "standalone",
        background_color: "#f3f5f2",
        theme_color: "#14231f",
        icons: [
          { src: "/icons/icon-192.svg", sizes: "192x192", type: "image/svg+xml" },
          { src: "/icons/icon-512.svg", sizes: "512x512", type: "image/svg+xml" },
          { src: "/icons/icon-maskable-512.svg", sizes: "512x512", type: "image/svg+xml", purpose: "maskable" },
        ],
      },
      workbox: {
        globPatterns: ["**/*.{html,js,css,ico,png,svg,webp,woff2}"],
      },
    }),
  ],
  server: { port: 5173 },
  test: { environment: "jsdom", globals: true },
});
