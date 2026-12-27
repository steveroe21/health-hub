// Health Hub service worker: network first, cache fallback (works offline, picks up updates when online)
const CACHE = 'healthhub-v8';
const ASSETS = ['./', './index.html', './config.js', './vendor/supabase.js', './fonts/archivo-wdth.woff2', './fonts/inter-wght.woff2', './fonts/alfa-slab.woff2', './manifest.webmanifest', './icons/apple-touch-icon.png', './icons/icon-192.png', './icons/icon-512.png'];
self.addEventListener('install', e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll(ASSETS)).then(() => self.skipWaiting())); });
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim())); });
self.addEventListener('fetch', e => {
  if (e.request.method !== 'GET' || new URL(e.request.url).origin !== location.origin) return;
  // no-cache = always ask GitHub if there's a newer version (cheap 304 when unchanged), fall back to the saved copy offline
  e.respondWith(fetch(e.request, { cache: 'no-cache' }).then(r => { const copy = r.clone(); caches.open(CACHE).then(c => c.put(e.request, copy)); return r; })
    .catch(() => caches.match(e.request).then(r => r || caches.match('./index.html'))));
});
