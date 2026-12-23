// LOLA service worker. Caches the app shell only. It NEVER caches Supabase/API traffic,
// and it never sends anything: SMS submission always happens online from the app after you confirm.
const V = 'lola-v5';
const SHELL = ['./', './index.html', './manifest.webmanifest', './icon-192.png', './icon-512.png', './logo-96.png', './favicon-32.png', './vendor/supabase-js-2.45.4.min.js', './vendor/chart-4.4.1.umd.min.js', './vendor/xlsx-0.18.5.full.min.js'];
const CDN = [];                                                          // no third-party scripts: everything is served from this site
self.addEventListener('install', e => { e.waitUntil(caches.open(V).then(c => c.addAll(SHELL)).then(() => self.skipWaiting())); });
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(k => Promise.all(k.filter(x => x !== V).map(x => caches.delete(x)))).then(() => self.clients.claim())); });
self.addEventListener('fetch', e => {
  const r = e.request; if (r.method !== 'GET') return;
  const u = new URL(r.url);
  if (u.hostname.endsWith('supabase.co')) return;                       // never cache data or functions
  if (u.origin === location.origin && (u.pathname.startsWith('/join') || u.pathname === '/setup.html')) return; // public registration + setup pages are not part of the app shell
  if (r.mode === 'navigate') { e.respondWith(fetch(r).then(res => { if (res.ok && (u.pathname === '/' || u.pathname === '/index.html')) { const cp = res.clone(); caches.open(V).then(c => c.put('./index.html', cp)); } return res; }).catch(() => caches.match('./index.html'))); return; }
  if (u.origin === location.origin || CDN.includes(u.hostname)) {          // app files + pinned libraries
    e.respondWith(caches.match(r).then(hit => { const net = fetch(r).then(res => { if (res.ok) { const cp = res.clone(); caches.open(V).then(c => c.put(r, cp)); } return res; }).catch(() => hit); return hit || net; }));
  }
});
