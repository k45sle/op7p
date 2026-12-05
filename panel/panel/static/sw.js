// Minimal service worker so Chrome treats the panel as an installable app.
// Only page loads go through it; if the phone can't be reached it shows a short offline note.
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));
self.addEventListener("fetch", e => {
  if (e.request.mode !== "navigate") return;
  e.respondWith(fetch(e.request).catch(() => new Response(
    '<!doctype html><meta name="viewport" content="width=device-width"><body style="background:#040E0A;color:#F2E6D3;font:16px system-ui;padding:24px">Panel not reachable. Check that Tailscale is on, then reload.',
    { headers: { "Content-Type": "text/html; charset=utf-8" } })));
});
