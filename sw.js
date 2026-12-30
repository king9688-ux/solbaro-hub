// 솔바로 소통센터 앱 설치용 서비스 워커
// 화면은 항상 최신본을 먼저 받고, 인터넷이 끊겼을 때만 마지막으로 받아 둔 화면을 보여 줍니다.
// 데이터(Supabase)와 다른 사이트 요청은 건드리지 않습니다.
const CACHE = 'hub-shell-v1';

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil((async () => {
  for (const k of await caches.keys()) if (k !== CACHE) await caches.delete(k);
  await self.clients.claim();
})()));

// 서버가 보낸 새 소식 알림: 앱이 닫혀 있어도 알림을 띄우고 앱 아이콘 숫자를 올린다
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (err) { d = {}; }
  e.waitUntil((async () => {
    await self.registration.showNotification(d.title || '솔바로 소통센터', {
      body: d.body || '새 소식이 있습니다.',
      tag: 'hub-p-' + (d.t || Date.now()),
      icon: 'icons/icon-192.png',
      badge: 'icons/icon-192.png',
      data: { go: d.go || '' }
    });
    try {
      const n = (await self.registration.getNotifications()).length;
      if (self.navigator && self.navigator.setAppBadge) await self.navigator.setAppBadge(n || 1);
    } catch (err) { /* 숫자를 못 올려도 알림은 그대로 둔다 */ }
    // 앱 창이 뒤에라도 열려 있으면 실제 건수로 숫자를 다시 맞추게 한다
    try {
      const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
      all.forEach(c => c.postMessage({ t: 'hub-refresh' }));
    } catch (err) { /* 창이 없으면 위에서 올린 숫자를 그대로 둔다 */ }
  })());
});

// 알림을 누르면 열려 있는 앱 창으로 가고, 없으면 새로 연다
self.addEventListener('notificationclick', e => {
  e.notification.close();
  e.waitUntil((async () => {
    const all = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of all) if ('focus' in c) return c.focus();
    if (self.clients.openWindow) return self.clients.openWindow('./');
  })());
});

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET' || new URL(req.url).origin !== location.origin) return;
  e.respondWith((async () => {
    const cache = await caches.open(CACHE);
    const key = req.mode === 'navigate' ? './' : req;
    try {
      const res = await fetch(req, { cache: 'no-cache' });
      if (res.ok) cache.put(key, res.clone());
      return res;
    } catch (err) {
      const hit = await cache.match(key);
      if (hit) return hit;
      throw err;
    }
  })());
});
