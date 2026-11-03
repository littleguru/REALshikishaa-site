/* Network-only service worker. It exists so the app can be installed, and it deletes any caches an older
   version left behind, so nobody is ever stuck on a stale copy. */
self.addEventListener('install',()=>self.skipWaiting());
self.addEventListener('activate',e=>e.waitUntil((async()=>{for(const k of await caches.keys())await caches.delete(k);await self.clients.claim()})()));
self.addEventListener('fetch',()=>{});
