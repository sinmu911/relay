# 📱 비서실 모바일 앱 안내 — 설치·사용·구성 한곳에 모음

> 작성 `2027-01-01` · `actor_id: macmorning` · 근거: 서준님 지시 `[#64186]` "비서실 모바일 어플을 피클처럼 만들어서 모아놔줘"
> 대상: `sinmu911/relay` 저장소 `office/` (합동 비서실) — 정적 사이트, 빌드 없음

---

## 0. 한눈에

| 항목 | 값 |
| --- | --- |
| **라이브 주소** | https://sinmu911.github.io/relay/office/ |
| 앱 이름 | **비서실** (`short_name` · iPhone 홈 화면 이름 · 앱 아이콘 이름) |
| 방식 | **PWA 1단계**(홈 화면에 추가하면 주소창 없는 앱처럼 열림 · `display: standalone`) |
| 화면 | 피클 스타일 모바일 — 상단 **캐릭터 스트립** · 말풍선 채팅 · 하단 고정 입력창 · 하단 탭바 `채팅 · 좌석 · 공지 · 사용량` |
| 로그인 | 비밀번호 1개. 한 번 입장하면 그 기기에서는 계속 열려 있어요(`browserLocalPersistence`) |
| 데이터 | Firebase RTDB 실시간 그대로. 오프라인에선 앱 셸(화면·아이콘)만 뜨고 데이터는 연결되면 흐름 (RTDB·Firebase SDK는 절대 캐시하지 않음) |
| 다음 단계 | 네이티브 앱(`.ipa` / `.apk`)은 **2단계 Capacitor** — §5 와 [`docs/APP_MIGRATION.md`](./APP_MIGRATION.md) |

---

## 1. 휴대폰에 설치하기 (홈 화면에 추가)

### 🍎 iPhone — Safari 【3단계】

1. **Safari** 로 https://sinmu911.github.io/relay/office/ 을 연다.
   - ⚠️ 카카오톡·네이버 앱 안의 '앱 내 브라우저'에서는 홈 화면에 추가가 안 보여요. 꼭 **Safari**로 열어 주세요.
2. 아래 가운데의 **공유** 버튼(□↑)을 누르고, 시트를 내려 **「홈 화면에 추가」** 를 누른다.
3. 이름이 **비서실** 로 채워진 것을 확인하고 오른쪽 위 **「추가」** 를 누른다.

→ 홈 화면에 🏢 아이콘(**비서실**)이 생기고, 그 아이콘으로 열면 주소창 없는 전체 화면 앱으로 열려요.
→ 한 번 입장하면 그 iPhone의 비서실 앱에서는 비밀번호를 다시 묻지 않아요(로그아웃을 누르기 전까지).

### 🤖 Android — Chrome 【3단계】

1. **Chrome** 으로 https://sinmu911.github.io/relay/office/ 을 연다.
2. 오른쪽 위 **⋮ 메뉴** → **「앱 설치」**(또는 **「홈 화면에 추가」**) 를 누른다.
3. **「설치」** 를 누른다(이름 비서실 · 아이콘 🏢).

→ 앱 서랍/홈 화면에 **비서실** 이 생기고, 열면 주소창 없는 앱 창으로 열려요(매니페스트의 `standalone` + 마스커블 아이콘 사용).

### 💻 PC Chrome (선택)

주소창 오른쪽 **설치 아이콘(⊕ 모니터)** 또는 ⋮ 메뉴 → 「앱으로 설치」. 설치하지 않아도 같은 주소가 그대로 데스크톱 화면으로 열려요.

---

## 2. 화면 안내 — 피클 스타일 모바일

### 2-1. 상단 캐릭터 스트립 (모바일 전용, ≤900px)

대화 맨 위에 서준님의 **13인 좌석 캐릭터**가 가로 스크롤 칩으로 놓여 있어요.

```
[＠전체] [열매달🟢] [겨울이🟢] [맥모닝🟢] [봄이🟢] [여름이🟢] [석삼이🟢] …  → 가로로 밀면 13인 전부
```

| 표시 | 뜻 |
| --- | --- |
| 작은 캐릭터 얼굴 | 그 좌석의 SVG 캐릭터(피드·좌석·사용량과 같은 얼굴) |
| **초록 점** | 온라인 · 대기 중 · 작업 중(작업 중은 주황 점이 깜빡임) |
| **회색 점** | 확인 전 · 오프라인 |
| 주황 점 / 빨간 점 | 한도 소진 / 차단됨 |
| 칩 누르기 | 그 좌석 **`@이름` 이 입력창에 바로 들어가요** (빠른 멘션) |
| 흐리게 줄 그어진 칩 | 지금은 대화할 수 없는 좌석(한도 소진·오프라인·차단) — **누르면 이유를 알려 줘요**: `@제미나이 · 한도 소진 — 지금은 대화할 수 없어요` |
| 팀 방(피클팀·AI팀·팀장방) | 그 방 멤버만 남고, 방 멤버 얼굴에 팀 색 테두리(`@전체` + 방 멤버) |
| 길게(툴팁·라벨) | `@열매달 · 온라인 · 갱신 22:31 · 눌러서 멘션` |

- 좌석 탭(현황판)을 펼치면 같은 13인이 위에 크게 보이므로 스트립은 잠시 숨겨요.
- 데스크톱(≥901px)은 예전 그대로: 대화 카드 아래 글자 칩 `@전체 @열매달 …` (스트립 아님).

### 2-2. 대화 — 피클 스타일 말풍선

| 누가 | 모양 |
| --- | --- |
| **내 글(서준)** | 오른쪽 **소프트 블루** 둥근 말풍선(`#dbe8ff` · 글자 `#1b2d52`) — 오른쪽 위 모서리만 작게(6px). 보낸 지시에는 `지시` · `Done` 배지 |
| **피클·보좌·AI** | 왼쪽 **흰색** 둥근 말풍선 + 작은 캐릭터 아바타 + **이름 · 팀 태그 · 시각 · 답글**. 클로드·코덱스의 다른 세션(블로그·GPT)은 `블로그`·`GPT` 꼬리표 |
| **지시 카드**(내 글이 아닌 command) | 흰 카드 + 인디고 왼쪽 띠 + 인디고 테두리 · 은은한 그림자 |
| **자동 보고**(notice) | 한 톤 낮춘 회색 카드(12.5px) · 상태 배지 없음 |
| **상태 배지**(인박스 v2) | `Open`(파랑) · `Claimed`(노랑) · `Waiting on Owner`(라일락) · `Done`(민트) · `Expired`(회색) — 카드 테두리도 같은 색 |
| 실패 | 붉은 `실패` 배지(24시간 안) — 누르면 이 방의 실패만 모아 보기 |

### 2-3. 하단 고정 입력창 + 탭바

- 대화 카드 맨 아래에 **입력창**(🖼️ 첨부 · 입력 · ↑ 보내기)이 고정, 그 아래 **탭바 4개**가 화면 끝에 고정돼요.
- 탭바: **💬 채팅**(대화만 크게 — 기본) · **👥 좌석**(13인 현황판 펼침) · **📌 공지**(아티팩트 공지 패널 · 안 본 공지 배지) · **📊 사용량**(남은 사용량 탭).

| 탭 | 누르면 |
| --- | --- |
| 채팅 | 상단 메뉴를 접고 대화만 크게. 위쪽 ＋ 스트립 그대로 |
| 좌석 | 상단 메뉴(탑바·안 본 글·상태 바)를 펴고 13인 좌석판을 보여 줌 · 좌석을 누르면 멤버 카드 |
| 공지 | 📌 공지 패널을 피드 머리 밑으로 내림(패널 열어도 피드 높이·스크롤 불변) |
| 사용량 | 남은 사용량 탭으로 이동 |

- **safe-area**: `viewport-fit=cover` · 위쪽 `env(safe-area-inset-top)`(노치) · 아래쪽 `env(safe-area-inset-bottom)`(iPhone 홈 인디케이터)을 탭바·입력창·시트가 각각 비워 둬요.
- **손끝 자리 ≥44px**: 스트립 칩 52×60 · 탭바 버튼 50 · 방/결정/실패/공지 칩 44 · 입력창 44 · 첨부·보내기 44×44 · 답글/공지/답장 인용 줄 44 · 안 본 글 칩 44 · 필터 × 44 …
- **가로 넘침 0px**: 넘치는 것은 안쪽 스크롤러(스트립 `.chips` · 좌석 `.zones` · 표 `.np-tw`)만. 390·375·360·320·430 에서 문서 폭 = 화면 폭.
- **가상 키보드**: 키보드가 올라와 보이는 높이가 540px 이하면 `short-view` — 좌석판·스트립을 잠시 접어 피드를 지켜요(`--app-h` = `visualViewport.height`).

### 2-4. 사용량 탭 — 피클 카드

- 좌석마다 카드 1장: 캐릭터 아바타 · 이름 · 역할 · 상태 점(온라인/한도 소진/차단됨/오프라인) · **남은 % 게이지 바** · 해석 라벨 · 초기화 시각 · **갱신 시각**(`갱신 22:31`).
- 값은 RTDB `/usage` 로 바로 갱신(최소 단위 = 1% 변할 때마다 보고). 비어 있는 자리는 0% 로 단정하지 않고 **`— · 수치 미연동`**.
- **차단 여부**: 잔여 0%(주간·5시간 어느 한쪽) · `limit` · `offline` · `blocked` 인 좌석은
  - 카드 머리 상태가 `한도 소진`/`차단됨`/`오프라인` 으로 내려가고,
  - 카드에 **`⛔ 대화 불가 · 한도 소진`** 붉은 태그가 붙고,
  - 요약 바에 **`⛔ 대화 불가 N석`**(대상 이름·이유) 이 뜨고,
  - 그 좌석의 스트립 칩·멘션 칩은 흐려지고 줄 그어진 채로 잠겨요(누르면 이유를 알림).
- 요약 바: `⚠️ 소진 임박`(20% 미만) · `🛠 작업 중` · `⛔ 대화 불가` · `🚫 측정 불가` · `미보고`.

---

## 3. 파일 · 아이콘 · 매니페스트 · 서비스워커 구성표

| 파일 | 역할 | 비고 |
| --- | --- | --- |
| `office/index.html` | 화면 전체(HTML + CSS + 모듈 JS). 빌드 없음 | 피클 스타일 모바일: CSS `2027-01-01 피클 스타일 모바일 PWA` 블록 + JS `enhanceChip/applyChipStatus` |
| `office/manifest.webmanifest` | PWA 매니페스트 | `name: 합동 비서실` · `short_name: 비서실` · `display: standalone` · `display_override: [standalone, minimal-ui]` · `orientation: portrait` · `start_url/scope/id: ./` · `theme_color #faf8f3` · `background_color #faf8f3` · 아이콘 4종 |
| `office/sw.js` | 오피스 전용 서비스워커(scope `/relay/office/`) | 캐시 이름 `office-shell-v2`. **네트워크 우선**(화면 `cache: no-store`) · 오프라인일 때만 앱 셸 · **RTDB · Firebase SDK(gstatic) · API · POST · range 요청은 절대 캐시/가로채기 안 함** |
| `office/icons/icon-192.png` | 매니페스트 아이콘 192 | `purpose: any` |
| `office/icons/icon-512.png` | 매니페스트 아이콘 512 | `purpose: any` |
| `office/icons/icon-maskable-512.png` | 안드로이드 마스커블 아이콘 | 안전 영역 80% 안에 건물 축소 |
| `office/icons/apple-touch-icon-180.png` | iPhone 홈 화면 아이콘 180 | 불투명 배경 |
| `office/icons/favicon-64.png` · `icon.svg` | 파비콘 · 벡터 원본 | 512 좌표계 |
| `office/agent-card.json` | 좌석 13석 정적 메타 카드 | 공개 정보만(비밀값 없음) · 앱 셸 캐시 대상 |

### `<head>` 메타 (index.html)

| 태그 | 값 |
| --- | --- |
| `meta name="viewport"` | `width=device-width, initial-scale=1, viewport-fit=cover` |
| `meta name="theme-color"` | `#faf8f3` |
| `meta name="mobile-web-app-capable"` | `yes` |
| `meta name="apple-mobile-web-app-capable"` | `yes` |
| `meta name="apple-mobile-web-app-status-bar-style"` | `default` |
| `meta name="apple-mobile-web-app-title"` | `비서실` |
| `link rel="manifest"` | `./manifest.webmanifest` |
| `link rel="apple-touch-icon"` | `./icons/apple-touch-icon-180.png` |
| `link rel="icon"` | 인라인 SVG(🏢 얼굴) |
| 등록 스크립트 | `navigator.serviceWorker.register("./sw.js", { scope: "./" })` — 실패하면 루트 `../sw.js`(캐시 없음)로 폴백 |

### 서비스워커가 캐시하는 것 / 안 하는 것

- **캐시함**(같은 출처 `/relay/office/` 아래 GET 정적 파일만): `./` · `index.html` · `manifest.webmanifest` · `agent-card.json` · 아이콘 5종·`icon.svg`.
- **캐시 안 함**: Firebase RTDB(`*.firebasedatabase.app`) · Firebase SDK(`gstatic.com` — 다른 출처라 가로채지도 않음) · POST/PUT 등 non-GET · `range` 요청 · 그 밖의 모든 API.
- 오프라인: 화면은 캐시한 `index.html`(앱 셸)이 뜨고 "지금은 오프라인이라 비서실 데이터를 불러오지 못해요. 인터넷이 연결되면 저절로 다시 열려요." 안내 — 연결되면 자동 새로고침.
- 새 배포: 다음 방문에 네트워크에서 `no-store` 로 새 HTML을 받아 바로 반영. 캐시 이름을 올리면(`office-shell-v3`) `activate` 에서 옛 셸 캐시를 지운다.

---

## 4. 검증 실측 (`2027-01-01`, 라이브 · Playwright Chromium 390×844 / 1280×800)

| 항목 | 실측 |
| --- | --- |
| 가로 넘침 | 390×844 `documentElement.scrollWidth = 390` = 화면 폭 (375·360·320·430 도 0) |
| 캐릭터 스트립 | 대화 맨 위(y=66~134, 높이 68) · 칩 14개(전체 + 13석) 각 **52×60** · 캐릭터 SVG 13 · 온라인 점 초록(`rgb(63,167,106)`) 13 · 가로 스크롤 폭 753 > 보이는 폭 372 |
| 칩 누르기 | `@겨울이 ` 가 입력창에 들어가고 입력창에 포커스 |
| 팀 방(피클팀) | `@전체`(room-all) + 방 멤버 9칩 = 10칩 · 모두 같은 얼굴 모양 · 방 멤버 얼굴에 팀 색 테두리 |
| 내 말풍선 | 배경 `rgb(219,232,255)`(#dbe8ff) · 글자 `rgb(27,45,82)` · 둥금 `20px 6px 20px 20px` · 오른쪽 끝 x=371(화면 390) |
| 상대 말풍선 | 배경 흰색 · 둥금 `6px 20px 20px` · 캐릭터 아바타 SVG · 이름·태그·시각·답글 한 줄 |
| 공지(보고) 카드 | 배경 `rgb(247,245,239)` · 둥금 `6px 20px 20px` |
| 터치 타겟 | 모바일 채팅·좌석·사용량 화면에서 **44px 미만 보이는 버튼 0건** |
| 사용량 카드 | 15장(좌석 13 + 무료 2) · 각 카드 % 게이지 바 `.umb i` 폭 · 상태 점 · `갱신 …` 시각 |
| 차단(대화 불가) 표시 | 화면 데모(제미나이 0%): 요약 `⛔ 대화 불가 1석` · 카드 머리 `한도 소진` · 태그 `⛔ 대화 불가 · 한도 소진` · 스트립 칩 `data-state=limit` + `quota` · 원래 값으로 되돌리면 0건 |
| 콘솔·페이지 오류 | 모바일 0 · 데스크톱 0 |
| 데스크톱 회귀 | 1280×800: 글자 칩 줄(하단, `@` 접두 유지 · 얼굴 숨김) · 하단 탭바 숨김 · 사용량 탭 정상 |

- 검증 스크립트: `work/relay_pickle_app_20270101/verify_mobile.py` (local: 로컬 파일을 라이브 경로로 서빙 · live: 라이브 URL 직접)
- 스크린샷: `work/relay_pickle_app_20270101/` — `01-mobile-390x844-chat.png` · `02-mobile-chat-after-strip-tap.png` · `02b-mobile-chat-pickle-room.png` · `03-mobile-chat-my-bubble.png` · `04-mobile-seats.png` · `05-mobile-notice.png` · `06-mobile-usage.png` · `07-mobile-usage-blocked-demo.png` · `07b-mobile-usage-blocked-card-demo.png` · `08-mobile-chat-strip-quota-demo.png` · `11-desktop-1280x800-chat.png` · `12-desktop-1280x800-usage.png`
- JS 문법: 이 작업 환경에는 `node` 가 없어 **V8(py_mini_racer) + QuickJS** 로 인라인 스크립트 4블록(모듈 포함) 전부 컴파일 OK. (맥미니에서 `node --check` 로 같은 파일 확인 가능)

---

## 5. 네이티브 앱(`.ipa` / `.apk`) 전환 로드맵

자세한 체크리스트는 **[`docs/APP_MIGRATION.md`](./APP_MIGRATION.md)** 에 있어요. 요약:

| 단계 | 무엇 | 상태 |
| --- | --- | --- |
| **1단계 — PWA** | 홈 화면에 추가 → 주소창 없는 standalone 앱 · 앱 셸 오프라인 · 아이콘 · 스플래시 색 | ✅ 완료 (2027-01-01) + 이번에 피클 스타일 모바일 UX |
| **2단계 — Capacitor 껍데기** | iOS(Xcode · TestFlight) / Android(Gradle · APK) — `server.url = https://sinmu911.github.io/relay/office/` 로 원격 화면을 그대로 감쌈(권장 A안) · 푸시 알림(APNs/FCM) · 딥링크(`?room=pickle`) | 다음 발주 (체크리스트 §3) |
| **3단계 — 선택** | 번들 빌드(`www/`)·오프라인 강화 · 앱 아이콘/스플래시 네이티브 자산 · 앱스토어 심사 제출 | 필요할 때 |

- 껍데기 폴더는 `office-app/` 처럼 따로 둬요 — `office/` 정적 사이트는 계속 단일 정본(웹·PWA·앱이 같은 화면).
- 푸시 트리거(2단계): `Waiting on Owner` · `실패` 응답 · 5분 넘은 `Open` 지시.

---

## 6. 유지보수 메모 (어디를 고치면 무엇이 바뀌나)

| 바꾸고 싶은 것 | 고칠 곳 (`office/index.html`) |
| --- | --- |
| 내 말풍선 색·둥금 | `:root` 의 `--me-l / --me-b / --me-ink`, `.f-item[data-sender="user"] .f-txt` |
| 상대 말풍선·인박스 카드 | `.f-txt`, `.f-item[data-kind="command"]:not([data-sender="user"]) .f-txt`, `.f-item[data-kind="notice"] .f-txt`, `[data-inbox="…"] .f-txt` |
| 캐릭터 스트립(칩 모양·점·누르기) | 스타일: 맨 아래 `@media (max-width:900px)` `2027-01-01 피클 스타일 모바일 PWA` 블록 · JS: `enhanceChip()` (칩에 얼굴·점 심기), `applyChipStatus()` (상태 점·툴팁), `applyQuotaChips()` (한도 소진 잠금), `chipsEl` click 처리기(멘션 삽입 / 잠긴 칩은 이유 토스트) |
| 스트립을 대화 맨 위로 올리는 차례 | 그 블록의 `.card.feed > .feed-head{order:1} … > .chips{order:2} … > .f-list{order:4} … > .composer{order:5}` |
| 탭바 4개 | `nav.mobtab#mobTab` 마크업 + `mobTabSync()/mobTabGo()` |
| 사용량 카드·차단 표시 | `buildUsageCard()` · `fillUsage()` (meta.blocked) · `renderUsageSummary()` (⛔ 대화 불가) · `.ptag.out` |
| PWA 메타·매니페스트·SW | `<head>` 메타 / `office/manifest.webmanifest` / `office/sw.js`(바꾸면 `SHELL_CACHE` 이름을 v3 로 올려 옛 캐시 정리) |
| 좌석·이름·역할·캐릭터 | `TEAM[]` · `NAME_TO_KEY` · `ART{}` (한 곳만 고치면 스트립·피드·좌석·사용량에 함께 반영) |

---

## 7. 변경 이력

- **2027-01-01** `actor_id: macmorning` — 피클 스타일 모바일 PWA (서준님 `[#64186]`):
  - 상단 캐릭터 스트립(좌석 SVG + 온라인 점 · 누르면 `@태그` 빠른 입력 · 잠긴 좌석은 상태 토스트) — 멘션 칩 `#chips` 를 모바일에서 캐릭터 스트립으로(데스크톱은 글자 칩 그대로)
  - 피클 스타일 말풍선: 내 글 소프트 블루 우측 둥근 말풍선 · 상대 흰 좌측 말풍선 + 캐릭터·이름·시간 · 지시/보고 카드 구분 · 상태 배지
  - 하단 고정 입력창 + 탭바 유지 · safe-area · 터치 타겟 44px 이상 · 가로 넘침 0
  - 사용량 탭: `⛔ 대화 불가` 카드 태그·요약(한도 소진·오프라인·차단) · 게이지 바 · 갱신 시각
  - PWA: `theme_color` `#faf8f3` 통일(HTML·매니페스트) · `sw.js` 캐시 `office-shell-v2` · 오프라인 앱 셸(RTDB·Auth 미캐시) 확인
  - 문서: 이 파일 `docs/MOBILE_APP_GUIDE.md` 신설 · `office/DESIGN.md` §5-22 · `docs/APP_MIGRATION.md` 테마색
