/* عامل خدمة منصة المتخصص — الكاش مربوط ببصمة الحزمة app-LUAQV6LV__app-XYFWCGUZ */
const V = 'app-LUAQV6LV__app-XYFWCGUZ';
const SHELL = ["./","index.html","offline.html","app-XYFWCGUZ.css","app-LUAQV6LV.js","config.js","favicon.svg","icon-192.png","icon-512.png","alex-ar-63GOMACS.woff2","alex-la-DBZCQOYS.woff2","baloo-ar-U2PWYYYN.woff2","baloo-la-VLXV3OXE.woff2","cairo-700-ar-AUPFHDUF.woff2","cairo-900-ar-DDL4BPYV.woff2","lalezar-ar-WI6OGJLX.woff2","marhey-ar-VZUGIKRH.woff2","marhey-la-TNBJKHVL.woff2","plex-400-ar-HDFIX7LY.woff2","plex-400-la-W2AG3YJR.woff2","plex-500-ar-AAIACC75.woff2","plex-500-la-5LQDONK7.woff2","plex-600-ar-LS4CIPTS.woff2","plex-700-ar-HXTRD7MG.woff2","plex-700-la-PNVBXMWU.woff2","reemkufi-ar-CX3V3WGF.woff2"];
const MAX_BYTES = 3 * 1024 * 1024;

self.addEventListener('install', (e) => {
  e.waitUntil((async () => {
    const c = await caches.open(V);
    await Promise.all(SHELL.map(async (u) => {
      try { const r = await fetch(new Request(u, { cache: 'reload' })); if (r && r.ok) await c.put(u, r); } catch (_) {}
    }));
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', (e) => {
  e.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter((k) => k !== V).map((k) => caches.delete(k)));
    await self.clients.claim();
  })());
});

self.addEventListener('message', (e) => { if (e.data === 'skip-waiting') self.skipWaiting(); });

// إشعارات Push: العرض والضغط
self.addEventListener('push', (e) => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data && e.data.text ? e.data.text() : '' }; }
  const title = d.title || 'منصة المتخصص';
  e.waitUntil(self.registration.showNotification(title, {
    body: d.body || '',
    icon: 'icon-192.png',
    badge: 'icon-192.png',
    dir: 'rtl',
    lang: 'ar',
    tag: d.tag || undefined,
    data: { url: d.url || './' },
  }));
});

self.addEventListener('notificationclick', (e) => {
  e.notification.close();
  const target = (e.notification.data && e.notification.data.url) || './';
  e.waitUntil((async () => {
    const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of all) {
      try { if ('focus' in c) { await c.focus(); if ('navigate' in c) await c.navigate(target); return; } } catch (_) {}
    }
    await self.clients.openWindow(target);
  })());
});

self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  // طلبات القاعدة وباقي النطاقات: شبكة أولًا ودايمًا، ومفيش كاش للبيانات
  if (url.origin !== self.location.origin) {
    e.respondWith(fetch(req));
    return;
  }
  // فتح صفحة: شبكة، ولو النت مقطوع نرجّع شل التطبيق أو صفحة offline
  if (req.mode === 'navigate') {
    e.respondWith((async () => {
      try {
        const r = await fetch(req);
        const c = await caches.open(V);
        c.put('index.html', r.clone()).catch(() => {});
        return r;
      } catch (_) {
        return (await caches.match('offline.html')) || (await caches.match('index.html')) || Response.error();
      }
    })());
    return;
  }
  // ملفات ثابتة: كاش أولًا ثم شبكة
  e.respondWith((async () => {
    const hit = await caches.match(req);
    if (hit) return hit;
    try {
      const r = await fetch(req);
      if (r && r.ok && r.type === 'basic' && Number(r.headers.get('content-length') || 0) < MAX_BYTES) {
        const c = await caches.open(V);
        c.put(req, r.clone()).catch(() => {});
      }
      return r;
    } catch (_) {
      return (await caches.match('offline.html')) || Response.error();
    }
  })());
});
