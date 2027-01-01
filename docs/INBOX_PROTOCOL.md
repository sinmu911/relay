# 비서실 인박스 v2 규격 (INBOX PROTOCOL)

> 작성 `2027-01-01` · `actor_id: macmorning` · 근거: 서준님 지시 `[#63445]` `[#63472]`
> 정본 화면: `office/index.html` · 정본 카드: `office/agent-card.json`
> 이 문서는 오픈소스 5종의 장점만 발췌해 **우리 비서실(Firebase RTDB + 맥미니 브리지)** 구조에 맞게 재조립한 인박스 v2 규격이다.

---

## 1. 출처별 채택 / 미채택 비교표

| 출처 | 가져온 장점 (채택) | 버린 것 (미채택) |
| --- | --- | --- |
| **`tbonezx11-dev/ai-handoff-relay`** | ① 단일 상태 흐름(`Open → Picked up → Waiting on Owner → Done / Dropped`) ② `claim`(한 명만 맡기) ③ `focus`(좌석별 현재 작업 한 줄) ④ 비밀값 자동 거부 | Cloudflare D1/Worker 강제(우리는 맥미니 + Firebase RTDB 유지) |
| **`agentdispatch/admp`** | ① `SEND / PULL / ACK / NACK / REPLY` 표준 동작 ② **메시지 리스(visibility timeout)** + 미응답 시 자동 재큐 ③ 하트비트 기반 자동 오프라인 판정 | 무거운 Ed25519 키 관리(내부망에서는 토큰 + `actor_id`로 경량 운영) |
| **`0xcuy/AgentHub`** | ① **배달 ≠ 완료 분리**(`deliver` 후 실제 작업 끝나야 `done`) ② `client_msg_id` 멱등키(중복 전송 차단) ③ 실시간 스트림(SSE/RTDB push) | 자체 Postgres/별도 허브 이중화 |
| **`a2aproject/A2A`** | ① 표준 **Agent Card**(`/.well-known/agent-card.json`)로 좌석 역할·능력·엔드포인트 선언 ② 외부 앱 연동 시 표준 JSON-RPC 2.0/HTTP 확장 가능 | 초기부터 복잡한 엔터프라이즈 인증·멀티테넌트 전체 구현 |
| **`MakiDevelop/agent-relay`** | ① **Exchange(질문·결정) vs Execution(실행) 분리** ② `auto-respond policy`(정형 질문은 AI가 즉시 처리, 중요 결정만 서준님께 상승) ③ 모든 응답에 `actor_id` 출처 기록 | 중앙 단일 러너 강제(우리의 분산 피클·보좌팀 구조 유지) |

**우리 구조에서의 해석** — 전송은 이미 RTDB `/messages` 실시간 push(onValue)라 SSE·별도 허브가 필요 없고, 신원은 `TEAM`(13석) · `actor_id` · `agent-card.json`으로 이미 있다. 그래서 v2는 **새 저장소를 만들지 않고 기존 필드(`status`·`senderType`·`mentions`·`replyTo`) 위에 의미를 얹는 것**부터 시작한다(P0). `claim`·리스·멱등키·`/focus` 쓰기 API는 P1이다.

---

## 2. 재조립한 6계층 구조

### ① 신원·발견 (A2A)
- 각 좌석(`yeolmaedal`·`macmorning`·`gyeouri`·`seojuntab`·`yeoreumi`·`claude`·`codex`·`gemini`·`gaeguli`·`seoksam`·`gorani`·`neoguri`·`muse`)을 정적 **`office/agent-card.json`**으로 선언한다(역할·가능 업무·실측 폴링 창 `window_s`·연락 경로).
- 공개 메타데이터만 담는다 — **주소·토큰·비밀값 없음**.
- 실측 폴링 창(2027-01-01 `/direct_line/workers`): 석삼이 `120s` · 오징어 `600s` · 고라니 `2400s` · 너구리 `2400s`. 나머지 좌석은 미실측이며 기본 `120s`로 본다(석삼이 P0-C 실측 스크립트로 채운다).
- 외부 앱(키링·뮤즈·타 AI)도 같은 카드 형식만 맞추면 비서실에 붙는다. A2A 표준 경로 `/.well-known/agent-card.json` 노출은 P1.

### ② 메시지 분류 3종 (MakiDevelop + P0-B)
| kind | 뜻 | `expects_reply` | 화면 표식 | 상태 추적 |
| --- | --- | --- | --- | --- |
| `command` | **실지시** — 서준님 지시 | `true` | `지시` 칩(남색) + 왼쪽 강조 띠 | 한다 |
| `notice` | **자동 보고** — 사용량 체크·완료 통지·GitHub Actions 감시 | `false` | `보고` 칩(회색) + 한 톤 낮춘 말풍선 | **안 한다** (만료 집계 `notice_n`에서 제외) |
| `exchange` | 질문·회신·공유·승인 요청 | `true` | 표식 없음 | `status`가 `pending`/`open`일 때만 |

- 정본은 `kind` 필드다. 필드가 없으면 화면이 다음 순서로 **추론**한다(읽기 전용, RTDB 쓰기 없음):
  1. `expects_reply === false` → `notice`
  2. `kind` ∈ {command, notice, exchange} → 그대로
  3. `senderType === "bot"` → `notice`, `senderType === "user"` → `command`
  4. 답장(`replyTo`/`inReplyTo`)도 없고 `mentions[]`도 없으며 본문이 대괄호(`[`)로 시작 → `notice` (예: `[봄이 완료 보고 …]`, `@열매달 [GitHub Actions · 정책자금 감시 …]`)
  5. 그 밖 → `exchange`
- **P0-B(브리지 쪽)**가 `/messages`에 `kind`·`expects_reply`를 실제로 남기면 추론은 자동으로 꺼진다(필드 우선).

### ③ 상태 기계 + 리스 (ai-handoff-relay + admp + AgentHub)
```
open(queued) ──delivered──▶ claimed(working · lease) ──▶ done
                                  │            │
                                  │            ├─▶ waiting_owner ──▶ done
                                  ├─ lease 만료 ─▶ open(재큐)
                                  └─ hard_ttl 초과 ─▶ expired (또는 dropped)
```
- **배달(delivered) ≠ 완료(done)**. 답장이 달려도 응답이 `status: done`이어야 `Done`이다.
- 화면 배지 표준(영문 라벨 고정):

| 배지 | 뜻 | 지금 데이터에서 붙는 조건 (`office/index.html`) | 색 |
| --- | --- | --- | --- |
| `Open` | 아직 아무도 맡지 않음(배달 전·응답 전) | `status`가 `pending`/`open`/없음 · 답장 없음 · 경과 ≤ 2h | 파랑 |
| `Claimed` | 맡아서 처리 중 | `status` ∈ {`ack`, `claimed`, `delivered`} | 호박 |
| `Waiting on Owner` | 서준님 결정 대기 | `status` ∈ {`waiting_owner`, `waiting-on-owner`} (또는 `waiting_owner_approval`) | 라일락 |
| `Done` | 처리 완료 | `status: done` 또는 `done`인 답장이 달림 | 민트 |
| `Expired` | 응답 없이 만료 | `status` ∈ {`expired`, `dropped`} 또는 답장 없이 `hard_ttl_s`(7200초 = 2h) 경과 | 회색 |
| (기존) `실패` | 응답 실패 | `status: failed` — 기존 실패 배지·필터가 맡는다 | 빨강 |

- `streaming`/`working`은 기존 `작성 중…`/`작업 중…` 배지가 맡고 인박스 배지는 겹쳐 달지 않는다.
- **지금(P0)은 읽기 전용 파생**이다 — RTDB에 새 쓰기 경로·새 필드를 만들지 않는다. `claim`·리스(`lease_s 180`)·자동 재큐·`client_msg_id` 멱등키는 **P1**(브리지·보좌 로직).
- 리스·만료 한계값은 `/direct_line/limits` 실측과 같은 값을 쓴다: `lease_s 180` · `stale_warn_s 1800` · `hard_ttl_s 7200` · `max_turns 6` · `new_per_hour 30` · `dedup_s 600`.

### ④ 생존 판정 단일화 (admp + P0-A)
- `/status` · `/health` · `mirror.agents` **3면 모두 같은 식** `age <= window_s`를 쓴다.
- 비폴링 API 호출(`llm`, `wiki`, `usage`, `status`, `reply`)은 **거짓 `online` 방지**를 위해 생존 증거에서 제외한다.
- 좌석별 실측 창(`p95 × 1.5`, 최소 120s)을 `agent-card.json`의 `window_s`에 적는다.
- 화면의 좌석 상태(`online` / `working` / `idle` / `limit` / `blocked` / `offline` / `unknown`)는 이 판정을 그대로 받아 쓴다.

### ⑤ 보안·감사·루프가드 (ai-handoff-relay + MakiDevelop + `R-EDIT-ACTOR-ID-1229`)
- 비밀값(`token`, `sk-…`, `AIza…`, 긴 hex) 자동 차단 — 메시지·문서·커밋에 남기지 않는다.
- 모든 변경·응답에 `actor_id` 필수(이 작업의 모든 산출물에 `actor_id: macmorning`).
- AI → `@claude` 멘션 허용 시 **자기 자신 제외 + 중복 `msg_id` 차단 + 발신자별 60초 쿨다운 + 시간당 상한**.
- 공개 정적 사이트에는 개인 식별값을 넣지 않는다(`.github/workflows/checks.yml` 검사 통과 필수).

### ⑥ 사람 화면 — 웹 → 모바일 → 앱 (PWA + Capacitor)
- `office/index.html`에 **상태 배지 · `notice`/`command` 표식 · 좌석 `focus` 한 줄**을 통합(P0, 이번 작업).
- **모바일 하단 탭바(≤900px)**: `채팅 · 좌석 · 공지 · 사용량` 한 손 조작. (별도 미니앱인 '직통 인박스'는 이 화면에 없어 네 번째 자리를 사용량 탭으로 둔다.)
- 아바타는 피드·사용량 카드까지 좌석 캐릭터 SVG로 통일 — 글자 한 자리(`개` 등)를 없앤다.
- **1단계 PWA**: `office/manifest.webmanifest` + `office/sw.js`(앱 셸만 캐시, RTDB·API 미캐시) + 아이콘 192/512 → iPhone/Android 홈 화면 앱 설치.
- **2단계 Capacitor**: iOS/Android 네이티브 빌드 + 푸시 알림. → `docs/APP_MIGRATION.md`

---

## 3. 데이터 계약 (RTDB · 기존 경로만 사용)

| 필드 | 위치 | 값 | 비고 |
| --- | --- | --- | --- |
| `kind` | `/messages/{id}` | `command` \| `notice` \| `exchange` | 선택(P1부터 브리지가 기록) · 없으면 추론 |
| `expects_reply` | `/messages/{id}` | `true` \| `false` | 선택 · `false`면 `notice` |
| `status` | `/messages/{id}` | `pending` \| `ack` \| `working` \| `streaming` \| `done` \| `failed` \| `waiting_owner` \| `claimed` \| `delivered` \| `expired` \| `dropped` | 기존 값 유지 + P1 예약어 |
| `focus` | `/status/{seat}/focus` 또는 `/focus/{seat}` | 한 줄 문자열(≤120자) | 선택 · 없으면 `status.task` → `status.bubble` |
| `actor_id` | 모든 노드 | 좌석 id | 필수 |
| `client_msg_id` | `/messages/{id}` | 보낸 쪽이 만든 uuid | **P1** 멱등키 |
| `claim` | `/messages/{id}/claimedBy` · `leaseUntil` | 좌석 id · epoch ms | **P1** 리스 |

- **읽기 전용 화면**: `office/index.html`은 `/messages`·`/status`·`/usage`·`/notices`·`/decisions`·`/dailyTasks`·`/focus`만 읽는다. 새로 쓰는 코드는 없다(`/focus`는 선택 구독).
- 기존 `/direct_line` 미러(`pairs`·`workers`·`expired_unanswered`)는 손대지 않는다.

---

## 4. 단계별 로드맵 (현재 진행 상태)

- **P0 (진행 중 — 2027-01-01)**
  - [x] `sinmu911/relay`: UI·모바일 고도화 + 상태 배지·`notice`/`command` 분리·`focus` 슬롯 + PWA 1단계 + `agent-card.json` + 이 문서 + `APP_MIGRATION.md` (`actor_id: macmorning`)
  - [ ] 석삼이 `OFFICE-P0-0101`: 생존 판정 3면 통일(A) · `notice`/`command` 분리(B) · 폴링 창 실측(C)
  - [ ] 맥모닝: `llm_api.py` 413 폴백 + `room_wake.py` AI→`@claude` allowlist·루프가드
- **P1 (다음 발주)**
  - `claim`/리스(visibility timeout, `lease_s 180`) + `client_msg_id` 멱등키 + 상태 기계(`open→delivered→claimed→done/dropped/expired`)
  - 좌석 `focus` 한 줄 쓰기 API(`/focus/{seat}`) + `Waiting on Owner` 자동 승격 알림
  - 사용량 보고를 대화에서 `/usage` 전용 엔드포인트로 완전 이관(`notice_n` 분리 집계)
  - `/.well-known/agent-card.json` 별칭 경로 노출(프록시/정적)
- **P2 (안정화·앱 전환)**
  - 5분 주기 읽기 전용 E2E 스모크 게이트 + 배포 전 `pytest` 게이트 + 로그 회전
  - Capacitor 기반 iOS/Android 앱 패키징 및 푸시 알림 연동

---

## 5. 화면 구현 지도 (`office/index.html`)

| 규격 | 구현 |
| --- | --- |
| 분류 추론 `inboxKind()` | `senderType`·`kind`·`expects_reply`·`replyTo`·`mentions` → `command`/`notice`/`exchange` |
| 상태 `inboxStateOf()` · `inboxTracked()` | `status` + `replyKids`(답장 목록) + `INBOX_TTL_MS`(2h) → `open/claimed/waiting_owner/done/expired` |
| 배지 표시 | `buildItem()` → `.f-kind`(지시/보고) · `.f-state`(Open…Expired) · `data-kind`/`data-inbox` |
| `focus` 슬롯 `focusOf()` | 멤버 카드(`#mcardFocus`, `focus` 태그) · 상태 명단 칩(`.asub`) · 좌석 툴팁 |
| 서명 | `msgSig()`에 `kind`·`expects_reply`·답장 상태·2시간 경계를 넣어 바뀐 메시지만 다시 그린다 |
| 모바일 | `#mobTab` 하단 탭바(`mobTabGo`·`mobTabSync`) · 터치 타겟 40px+ |
| PWA | `manifest.webmanifest` · `sw.js`(scope `/relay/office/`) · `icons/` |
