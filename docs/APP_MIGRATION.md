# 웹 → 앱 전환 가이드 (PWA 1단계 → Capacitor 2단계)

> 작성 `2027-01-01` · `actor_id: macmorning` · 근거: 서준님 지시 `[#63460]`
> 대상: `office/` (합동 비서실) — 경로 `/relay/office/`

---

## 0. 한눈에

| 단계 | 무엇 | 상태 |
| --- | --- | --- |
| **1단계 PWA** | 홈 화면에 추가하면 주소창 없는 앱처럼 열린다(`display: standalone`) · 오프라인에선 앱 셸만 보이고 데이터는 온라인일 때만 | **이번 작업에서 반영** |
| **2단계 Capacitor** | iOS/Android 네이티브 껍데기로 감싸 앱스토어/테스트플라이트 배포 + 푸시 알림 | 다음 발주(체크리스트 §3) |

---

## 1. 1단계 PWA — 이번에 넣은 것

| 파일 | 역할 |
| --- | --- |
| `office/manifest.webmanifest` | `name: 합동 비서실` · `short_name: 비서실` · `display: standalone` · `start_url/scope: ./` · `theme_color #faf8f3` · `background_color #faf8f3` · 아이콘 4종 |
| `office/sw.js` | 오피스 전용 서비스워커(scope `/relay/office/`). **네트워크 우선**(화면은 `cache: no-store`) + 정적 자산만 앱 셸 캐시. **RTDB·Firebase SDK·API 요청은 절대 캐시하지 않는다** |
| `office/icons/icon-192.png` · `icon-512.png` | `purpose: any` 아이콘 |
| `office/icons/icon-maskable-512.png` | 안전 영역 80% 안에 건물을 줄여 넣은 마스커블 아이콘 |
| `office/icons/apple-touch-icon-180.png` | iOS 홈 화면 아이콘(불투명 배경) |
| `office/icons/icon.svg` | 벡터 원본(512 좌표계) |
| `office/index.html` `<head>` | `viewport-fit=cover`(기존) · `mobile-web-app-capable` · `apple-mobile-web-app-capable` · `apple-mobile-web-app-status-bar-style=default` · `apple-mobile-web-app-title=비서실` · `theme-color` · `manifest` 링크 · `apple-touch-icon` |
| `office/index.html` 등록 스크립트 | `navigator.serviceWorker.register("./sw.js", { scope: "./" })` — 실패하면 예전 루트 `../sw.js`로 폴백 |

### 서비스워커가 캐시하는 것 / 안 하는 것
- **캐시함**: `./`(앱 셸), `index.html`, `manifest.webmanifest`, `agent-card.json`, 아이콘·SVG. 같은 출처·`/relay/office/` 아래 GET만.
- **캐시 안 함**: Firebase RTDB(`*.firebasedatabase.app`), Firebase SDK(`gstatic.com`, 다른 출처라 아예 가로채지 않음), POST/PUT 등 non-GET, `range` 요청.
- 오프라인이면: 화면은 캐시한 `index.html`이 뜨고, RTDB 구독은 실패해 좌석이 `확인 전`·연결 표시가 `연결 중…`으로 남는다(거짓 온라인 없음). 온라인이 되면 그대로 이어서 동작.
- 새 버전 배포: 다음 방문에 네트워크에서 `no-store`로 새 HTML을 받으므로 즉시 반영. 캐시 이름이 바뀌면(`office-shell-v2`) `activate`에서 옛 캐시를 지운다.

### 설치 방법
- **iPhone(iOS Safari)**: `/relay/office/` 열기 → 공유 → **홈 화면에 추가**. 이름은 `비서실`, 아이콘은 `apple-touch-icon-180.png`, 상태 표시줄 기본색, 주소창 없음.
- **Android(Chrome)**: `/relay/office/` 열기 → 메뉴 → **앱 설치**/홈 화면에 추가. `manifest.webmanifest`의 `standalone`·마스커블 아이콘 사용.
- 이미 로그인한 기기면 세션이 그대로 남는다(Firebase `browserLocalPersistence`).

### 검증 체크리스트(1단계)
- [ ] `manifest.webmanifest` 200 · JSON 유효 · `display=standalone` · 아이콘 192/512 존재
- [ ] `/relay/office/sw.js` 200 · 등록 성공 · DevTools Application → Manifest에 오류 없음
- [ ] 오프라인(비행기 모드) 새로고침 → 앱 셸이 뜸(흰 화면 아님) · RTDB 값은 안 뜸
- [ ] 온라인 복귀 → 메시지·좌석·사용량이 다시 흐름 · 콘솔 오류 0
- [ ] 데스크톱 1280×800 · 모바일 390×844 레이아웃 회귀 0(하단 탭바 포함)

---

## 2. 2단계 직전에 정할 것

1. **배포 방식**: (A) Capacitor가 원격 URL을 그대로 열기(가장 빠름 — 서버는 지금처럼 GitHub Pages) vs (B) `www/`에 빌드 산출물을 넣는 번들 방식(오프라인 강함, 대신 화면 변경마다 앱 재빌드).
   - 비서실은 RTDB 실시간이 핵심이고 화면 갱신이 잦으니 **A 권장** — `server.url = /relay/office/`, `androidScheme: https`.
2. **푸시 알림**: 서준님께 중요한 것만 — ① `Waiting on Owner` 승격 ② `실패` 응답 ③ 새 `지시`가 5분 넘게 `Open`.
   - Firebase Cloud Messaging(웹 푸시)은 iOS 16.4+ PWA에서만 지원 → 네이티브 래핑 후 `@capacitor/push-notifications`(APNs/FCM)로 가는 것이 안전하다.
   - 알림 권한은 기능이 실제로 있을 때만 묻는다. 지금은 권한 요청 코드 없음.
3. **딥링크**: `capacitor://` 대신 `https://` Universal Link / App Link로 `/relay/office/?room=pickle` 같은 방 바로 열기를 열어 둔다.

---

## 3. 2단계 Capacitor 빌드 체크리스트

### 3.1 공통 준비
- [ ] Node 20+ · `npm i -D @capacitor/cli@latest` · `npm i @capacitor/core@latest`
- [ ] 앱 껍데기 폴더(예: `office-app/`)를 만든다 — **`office/` 정적 사이트는 건드리지 않는다**
- [ ] `npx cap init "합동 비서실" com.miclab.office --web-dir=www` (번들 방식일 때만 `www/`; 원격 URL 방식이면 빈 `www/index.html` 하나로 충분)
- [ ] 앱 id는 기존 맥미니 에이전트(`com.miclab.office-agent`·`com.miclab.rtdb-backup`)와 겹치지 않게 새 이름을 쓴다
- [ ] `capacitor.config.ts`:
  ```ts
  {
    appId: "com.miclab.office",
    appName: "합동 비서실",
    webDir: "www",
    server: { url: "https://sinmu911.github.io/relay/office/", cleartext: false, androidScheme: "https" },
    ios: { contentInset: "always", allowsLinkPreview: false },
    android: { allowMixedContent: false }
  }
  ```
  ※ `server.url`을 쓰면 원격 페이지가 앱 웹뷰에서 열린다. `office/sw.js`는 웹뷰에서도 등록되지만, 원격 URL 방식에서는 앱 내장 캐시(웹뷰 HTTP 캐시)와 겹치지 않게 `clearCache` 정책만 확인.
- [ ] `npx cap add ios` · `npx cap add android`

### 3.2 iOS
- [ ] Xcode 15+ · `Info.plist`: `ITSAppUsesNonExemptEncryption=false` · `UISupportedInterfaceOrientations` 세로 고정
- [ ] `App.entitlements`: Associated Domains(`applinks:sinmu911.github.io`) — 딥링크 쓸 때만
- [ ] APNs 키 → Firebase 프로젝트에 업로드, `GoogleService-Info.plist` 추가 → `@capacitor/push-notifications`
- [ ] `AppDelegate`에서 `UNUserNotificationCenter` delegate 등록 · 포그라운드 알림 표시 정책
- [ ] `WKWebView` `allowsBackForwardNavigationGestures`: 방 전환은 SPA state라 뒤로가기가 앱을 닫지 않는지 확인
- [ ] TestFlight 내부 배포 → 실기기에서 홈 화면 PWA와 동작 비교

### 3.3 Android
- [ ] `minSdk 24` · targetSdk 최신 · `AndroidManifest.xml`에 `INTERNET`, `POST_NOTIFICATIONS`
- [ ] `google-services.json` 추가 → FCM · `@capacitor/push-notifications`
- [ ] `assetlinks.json`(Digital Asset Links)을 `sinmu911.github.io/.well-known/`에 둘 수 있는지 확인 — 안 되면 Android는 커스텀 스킴(`com.miclab.office://office`) 딥링크로
- [ ] WebView setJavaScriptEnabled(기본) · 쿠키/저장소 유지 확인(로그인 1회 유지)
- [ ] `./gradlew assembleDebug` → 실기기(ADB) 설치 → RTDB 실시간 수신 확인

### 3.4 푸시 알림 연동 포인트(규격)
- 트리거(서버: 맥미니 브리지/`direct_line`)
  - `status`가 `waiting_owner`로 바뀜 → 토픽 `owner-decision`
  - `status: failed` 신규 → 토픽 `agent-fail`
  - `command`가 5분 넘게 `Open` → 토픽 `inbox-stale`
- 페이로드: `{ title, body, tag: msg_id, url: "/relay/office/?msg=<id>", sticky?: false }` — 기존 루트 `sw.js` push 형식과 같은 모양으로 맞춘다.
- 권한: 앱 첫 실행 시 바로 묻지 않고, 설정 화면의 「알림 켜기」 버튼에서만 요청.
- 중복 방지: `tag = msg_id`로 같은 메시지 알림을 하나로 합친다.

### 3.5 앱 전환 후에도 지키는 것
- RTDB 구조·`actor_id` 규칙·비밀값 금지·`office/` 정적 사이트가 단일 정본(앱은 껍데기).
- 앱이 붙어도 웹·PWA는 계속 동작해야 한다(같은 URL·같은 서비스워커).

---

## 4. 롤백
- PWA 1단계만 되돌리려면: `office/index.html`의 `manifest`/`apple-*` 메타와 `./sw.js` 등록 줄을 지우고, `office/manifest.webmanifest`·`office/sw.js`·`office/icons/`를 삭제하면 이전 상태(루트 `../sw.js`)로 돌아간다. RTDB·데이터 변화 없음.
- 2단계는 별도 껍데기 폴더라 웹 배포와 무관하게 되돌릴 수 있다.
