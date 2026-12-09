// muse-android service worker: when the server cannot be reached (usually because
// Tailscale is off on this phone), show an offline page instead of a blank error.
const CACHE = 'muse-android-offline-v1';
const OFFLINE = '/pwa/offline.html';
const TIMEOUT_MS = 6000;

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll([OFFLINE, '/pwa/icon-192.png'])).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys()
    .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
    .then(() => self.clients.claim()));
});

self.addEventListener('fetch', (e) => {
  if (e.request.mode !== 'navigate') {
    // the offline page's icon comes from the cache; everything else (and WebSockets) goes straight through
    if (new URL(e.request.url).pathname === '/pwa/icon-192.png') {
      e.respondWith(fetch(e.request).catch(() => caches.match('/pwa/icon-192.png')));
    }
    return;
  }
  e.respondWith(new Promise((resolve) => {
    let done = false;
    const offline = () => { if (!done) { done = true; caches.match(OFFLINE).then(resolve); } };
    const timer = setTimeout(offline, TIMEOUT_MS);
    fetch(e.request).then((r) => { clearTimeout(timer); if (!done) { done = true; resolve(r); } }, offline);
  }));
});
