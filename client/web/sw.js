'use strict';

// Changing the name deletes the older caches. Those before v3 can hold API
// answers, so never go back to an old name.
const CACHE_NAME = 'meowgram-pwa-v3';

// Core assets to pre-cache during installation
const PRECACHE_ASSETS = [
  './',
  'index.html',
  'manifest.json',
  'favicon.png',
  'icons/Icon-192.png',
  'icons/Icon-512.png',
  'icons/Icon-maskable-192.png',
  'icons/Icon-maskable-512.png',
];

self.addEventListener('install', (event) => {
  self.skipWaiting();
  event.waitUntil(
    caches.open(CACHE_NAME).then((cache) => {
      return cache.addAll(PRECACHE_ASSETS).catch((err) => {
        console.warn('[ServiceWorker] Pre-cache assets warning:', err);
      });
    })
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((cacheNames) => {
      return Promise.all(
        cacheNames
          .filter((name) => name !== CACHE_NAME)
          .map((name) => {
            console.log('[ServiceWorker] Purging stale cache:', name);
            return caches.delete(name);
          })
      );
    }).then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (event) => {
  const request = event.request;
  const url = new URL(request.url);

  // Only the app's own files are ever cached. Everything else, the API above
  // all, goes straight to the network: a cached answer would be out of date, and
  // would leave private messages on the device after sign-out. The server can
  // rename its API paths, so this names what is an app file, not what isn't.
  const isAppFile =
    /\.(js|mjs|json|wasm|png|jpe?g|svg|ico|otf|ttf|woff2?|frag|bin|symbols)$/.test(url.pathname) &&
    (url.origin === self.location.origin || url.hostname === 'www.gstatic.com');
  if (
    request.method !== 'GET' ||
    request.headers.has('Authorization') ||
    (request.mode !== 'navigate' && !isAppFile)
  ) {
    return;
  }

  // Strategy 1: CanvasKit & WebAssembly (Cache-First)
  // Ensures canvaskit.wasm, canvaskit.js, and font binaries load instantly offline
  const isCanvasKitOrWasm =
    url.pathname.includes('/canvaskit/') ||
    url.pathname.endsWith('.wasm') ||
    url.hostname === 'www.gstatic.com';

  const isStaticMedia =
    url.pathname.endsWith('.png') ||
    url.pathname.endsWith('.jpg') ||
    url.pathname.endsWith('.jpeg') ||
    url.pathname.endsWith('.svg') ||
    url.pathname.endsWith('.otf') ||
    url.pathname.endsWith('.ttf') ||
    url.pathname.endsWith('.woff') ||
    url.pathname.endsWith('.woff2');

  if (isCanvasKitOrWasm || isStaticMedia) {
    event.respondWith(
      caches.match(event.request).then((cachedResponse) => {
        if (cachedResponse) {
          return cachedResponse;
        }
        return fetch(event.request).then((networkResponse) => {
          if (networkResponse && networkResponse.status === 200) {
            const responseToCache = networkResponse.clone();
            caches.open(CACHE_NAME).then((cache) => {
              cache.put(event.request, responseToCache);
            });
          }
          return networkResponse;
        });
      })
    );
    return;
  }

  // Strategy 2: Navigation / HTML requests (Network-First with Cache fallback)
  if (event.request.mode === 'navigate') {
    event.respondWith(
      fetch(event.request)
        .then((networkResponse) => {
          const type = networkResponse?.headers.get('Content-Type') ?? '';
          if (networkResponse?.status === 200 && type.startsWith('text/html')) {
            const responseToCache = networkResponse.clone();
            caches.open(CACHE_NAME).then((cache) => {
              // One entry for every address: after sign-in the address holds a
              // one-time code, which must not be kept.
              cache.put('index.html', responseToCache);
            });
          }
          return networkResponse;
        })
        .catch(() => {
          return caches.match('index.html');
        })
    );
    return;
  }

  // Strategy 3: Application JS & other assets (Stale-While-Revalidate)
  event.respondWith(
    caches.match(event.request).then((cachedResponse) => {
      const fetchPromise = fetch(event.request).then((networkResponse) => {
        if (networkResponse && networkResponse.status === 200) {
          const responseToCache = networkResponse.clone();
          caches.open(CACHE_NAME).then((cache) => {
            cache.put(event.request, responseToCache);
          });
        }
        return networkResponse;
      }).catch((err) => {
        // Suppress network errors if offline
        return cachedResponse;
      });

      return cachedResponse || fetchPromise;
    })
  );
});

// ── Web Push (runbook: "Web Push") ───────────────────────────────────────────
// The server sends who wrote, the start of the message, and the chat's id so a
// tap can open it. The payload is encrypted for this device; the push service never
// sees it. Anything unexpected still shows the plain alert: iOS ends a Home
// Screen app's push subscription after pushes that show nothing.
self.addEventListener('push', (event) => {
  let data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch (_) {}
  const chat = typeof data.chat === 'string' ? data.chat : '';
  const title = typeof data.title === 'string' && data.title ? data.title : 'meowGram';
  const body = typeof data.body === 'string' && data.body ? data.body : 'New message';
  event.waitUntil(
    self.registration.showNotification(title, {
      body,
      icon: 'icons/Icon-192.png',
      badge: 'icons/Icon-192.png',
      // One notification per chat: a newer one replaces the older.
      tag: 'meowgram-' + (chat || 'lounge'),
      data: { chat },
    })
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const chat = (event.notification.data && event.notification.data.chat) || '';
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const open = windows.find((client) => new URL(client.url).origin === self.location.origin);
    if (open) {
      await open.focus();
      open.postMessage({ type: 'meowgram-open-chat', chat });
      return;
    }
    // The app reads ?chat= once on start (web_push_platform_web.dart).
    const url = new URL(self.registration.scope);
    url.searchParams.set('chat', chat);
    await self.clients.openWindow(url.toString());
  })());
});
