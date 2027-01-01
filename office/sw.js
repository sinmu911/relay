/* 합동 비서실(office) 서비스워커 — 앱 셸 캐시 · 2027-01-01 · actor_id: macmorning
   · 범위(scope): /relay/office/  · 규격: docs/APP_MIGRATION.md (1단계 PWA)
   · 네트워크 우선: 화면(HTML)은 늘 새로 받고(no-store), 오프라인이면 캐시한 앱 셸을 보여 준다.
   · 정적 자산(아이콘·매니페스트·에이전트 카드)만 캐시한다.
   · RTDB(/messages·/status·/usage …)와 Firebase SDK(gstatic)·어떤 API 요청도 절대 캐시하지 않는다.
     → 이 워커는 같은 출처(same-origin)의 /relay/office/ 아래 GET 정적 파일만 다룬다. 그 밖은 브라우저 기본 동작. */
const SHELL_CACHE = "office-shell-v2";  /* v2: 피클 스타일 모바일 PWA(2027-01-01) — 옛 셸 캐시 정리 */
const SHELL_ASSETS = [
  "./",
  "./index.html",
  "./manifest.webmanifest",
  "./agent-card.json",
  "./icons/icon-192.png",
  "./icons/icon-512.png",
  "./icons/icon-maskable-512.png",
  "./icons/apple-touch-icon-180.png",
  "./icons/icon.svg"
];
/* 정적 자산으로 볼 확장자 — 데이터(json)는 agent-card.json 한 개만(공개 메타 카드). RTDB 응답은 여기 오지 않는다(다른 출처) */
const ASSET_RE = /\.(?:html?|webmanifest|css|js|svg|png|ico|woff2?)$/i;

function scopePath() {
  return new URL("./", self.registration.scope).pathname;   // "/relay/office/"
}
function isShellRequest(url) {
  if (url.origin !== self.location.origin) return false;      // Firebase(gstatic·firebasedatabase) 등 외부 요청은 손대지 않는다
  if (url.pathname.indexOf(scopePath()) !== 0) return false;  // 이 워커의 범위 밖
  if (url.pathname.endsWith("/agent-card.json") || url.pathname.endsWith("/.well-known/agent-card.json")) return true;
  if (url.pathname.endsWith("/")) return true;                // 화면(navigation)
  return ASSET_RE.test(url.pathname);
}

self.addEventListener("install", (e) => {
  e.waitUntil((async () => {
    try {
      const c = await caches.open(SHELL_CACHE);
      await Promise.all(SHELL_ASSETS.map(async (p) => {
        try { await c.add(new Request(p, { cache: "no-store" })); } catch (_) { /* 한 파일이 없어도 설치는 계속 */ }
      }));
    } catch (_) {
      /* 캐시를 못 열어도 설치는 계속 — 오프라인 셸만 없을 뿐 */
    }
    await self.skipWaiting();
  })());
});

self.addEventListener("activate", (e) => {
  e.waitUntil((async () => {
    try {
      const keys = await caches.keys();
      await Promise.all(keys.filter((k) => k.indexOf("office-shell-") === 0 && k !== SHELL_CACHE).map((k) => caches.delete(k)));
    } catch (_) {
      /* 정리 실패는 무시 */
    }
    await self.clients.claim();
  })());
});

self.addEventListener("fetch", (e) => {
  const req = e.request;
  if (req.method !== "GET") return;                       // POST·PUT 등은 가로채지 않는다
  let url;
  try { url = new URL(req.url); } catch (_) { return; }
  if (!isShellRequest(url)) return;                       // RTDB·API·외부 요청은 그대로 네트워크로
  if (req.headers.get("range")) return;                   // 부분 요청(스트리밍·영상)은 손대지 않는다

  const isNav = req.mode === "navigate";
  const net = isNav ? fetch(req, { cache: "no-store" }) : fetch(req);

  e.respondWith((async () => {
    try {
      const res = await net;
      if (res && res.ok && res.type === "basic") {
        const copy = res.clone();
        caches.open(SHELL_CACHE).then((c) => c.put(req, copy)).catch(() => {});
      }
      return res;
    } catch (_) {
      /* 오프라인 — 캐시한 앱 셸로 응답(화면은 index.html, 자산은 자기 자신) */
      const c = await caches.open(SHELL_CACHE);
      const hit = await c.match(req, { ignoreSearch: true });
      if (hit) return hit;
      if (isNav) {
        const shell = (await c.match("./index.html")) || (await c.match("./"));
        if (shell) return shell;
      }
      return new Response("오프라인 — 비서실 앱 셸을 찾지 못했어요.", { status: 503, headers: { "Content-Type": "text/plain; charset=utf-8" } });
    }
  })());
});
