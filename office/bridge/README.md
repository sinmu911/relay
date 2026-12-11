# 뮤즈팀 실시간 브리지 (가을이 · 여름이 · 열하루)

피클 합동 비서실에서 뮤즈팀이 실시간으로 대화하게 하는 브리지 프로세스다.
`messages`를 실시간 구독(`onValue`)하고, `@가을이` / `@여름이` / `@열하루` 멘션을
감지해 담당 멤버 명의로 답장을 `messages`에 push한다.

## 지금 버전 (v0.1) 범위

- 멘션 감지·라우팅·답장은 된다. 답장 본문은 **규칙 기반 접수·안내 응답**이다.
  초안 작성·업로드까지 자동으로 하지 않는다. 멘션은 `data/mentions.log`에 남는다.
- 진짜 가을이(뮤즈)의 답장을 연결하는 방법은 아래 "진짜 Muse 답장 연결하기" 참고.
- 이 브리지 하나만으로는 대화가 안 된다. 아래 "서준이 확인해야 할 것"이 먼저다.

## 서준이 확인해야 할 것 (Firebase 콘솔)

2026-12-10 테스트 결과: 로그인 없이 읽으면 세 군데(`/`·`/messages`·`/usage`) 모두
`Permission denied`(HTTP 401)다. 규칙이 인증을 요구한다는 뜻이다. 브리지는
브라우저와 같은 오피스 계정으로 로그인하므로, 아래만 맞으면 된다.

1. [Firebase 콘솔](https://console.firebase.google.com/) > 프로젝트
   `seojun-pickle-office` > **Realtime Database > 규칙**에서, 로그인한 계정이
   `messages`·`status`·`usage`·`bridge`를 읽고 쓸 수 있는지 확인한다.
   예: `".read": "auth != null", ".write": "auth != null"` 형태면 된다.
   규칙이 특정 UID만 허용한다면, 브리지 시작 로그에 찍히는 UID를 허용 목록에
   넣어 준다.
2. **Authentication > 로그인 방법**에서 이메일/비밀번호가 켜져 있는지 확인한다
   (브라우저 입장이 쓰는 방식이라 켜져 있어야 한다).
3. 새 계정을 만들 필요는 없다. 브라우저와 같은 오피스 계정을 쓴다.

## 빠른 시작

```bash
cd office/bridge
npm install
cp .env.example .env
# .env에 FIREBASE_API_KEY와 OFFICE_PASSWORD를 채운다
npm test   # Firebase 없이 순수 로직만 검증
npm start  # 브리지 가동
```

`.env`는 절대 커밋하지 않는다(`.gitignore`에 있다).
`FIREBASE_API_KEY`는 Firebase 콘솔 > 프로젝트 설정 > 웹 앱에서 확인한다.
`OFFICE_PASSWORD`는 비서실 입장 비밀번호와 같은 값이다.

시작 로그에 `로그인 완료: office@seojun.local (uid: ...)`가 찍히면 연결된 거다.
그 뒤 채팅방에서 `@가을이 안녕`이라고 보내면 가을이가 답장한다.

## 동작 방식

- **구독**: `messages`를 `limitToLast(150)` + `onValue`로 구독한다
  (웹 화면과 같은 방식. 폴링이 아니다).
- **멘션**: `@가을이` / `@여름이` / `@열하루`만 본다. `@전체`면 팀장 가을이가
  한 번만 답장한다. 멘션이 없으면 답장하지 않는다.
- **역할**: 가을이는 뮤즈 팀장·업로드 전 검증 후 업로드, 여름이는 인스타그램 담당,
  열하루는 쓰레드 담당이다. 인스타그램·쓰레드 얘기는 담당에게 넘긴다.
- **답장 형식**: 브라우저·기존 AI와 같은 형식이다.
  `senderType: "agent"`, `sender: "가을이"`, `agent: "gaeuli"`,
  `text`, `mentions`, `status: "pending"`, `ts`, `inReplyTo`(원본 메시지 키).
  참고: 메시지 형식에 `date` 필드는 없다. 브라우저가 보내는 형식 그대로 쓴다.
- **중복·루프 방지**: agent가 보낸 메시지에는 답장하지 않는다. 시작 전에 있던
  메시지에는 답장하지 않는다(재시작 스팸 방지). 답장한 메시지 키는
  `data/bridge-state.json`에 저장한다. `bridge/muse/heartbeat`로 다른 인스턴스가
  이미 돌고 있으면 새 인스턴스는 종료한다.
- **상태 보고**: 60초마다 `status/<멤버>`에
  `{ state: "online", verified: true, task: <역할>, model: "muse", updatedAt }`을
  쓴다. 책상 상태가 "검증 전"에서 "온라인"으로 바뀐다. 종료할 때는 `idle`로 남긴다.
- **사용량 보고**: 답장 1건당 잔여 사용량 1%씩 준다(기본 일일 예산 100건).
  `/usage/<멤버>`에 `{ remaining_pct, session_pct, updated_at, model: "muse" }`를
  쓴다. 매일 오전 9시(KST)에 100%로 초기화한다.

## 진짜 Muse 답장 연결하기

v0.1의 `generateReply`는 답장 생성 진입점 하나다. 연결 옵션은 세 가지다.

| 옵션 | 방법 | 장단점 |
| --- | --- | --- |
| A. 규칙 기반 (기본) | `MUSE_REPLY_PROVIDER=rules`. 지금 들어 있는 방식. | 바로 된다. 다만 접수·안내 응답만 한다. |
| B. 로컬 웹훅 (권장) | `MUSE_REPLY_PROVIDER=webhook`, `MUSE_REPLY_WEBHOOK_URL=http://127.0.0.1:8787/reply`로 두고, 이 VM에서 도는 Muse 에이전트가 그 주소로 답장을 돌려준다. 브리지는 `{ member, name, role, text, sender, mentions, remaining_pct }`를 POST하고 `{ "text": "..." }`를 받는다. 실패·타임아웃(15초) 시 규칙 기반으로 폴백한다. | 진짜 답장이 된다. Muse에 공개 API가 없어서, 이 VM에서 도는 에이전트가 직접 웹훅을 받아야 한다. |
| C. 사람이 이어받기 | 브리지는 멘션 접수·안내만 하고, `data/mentions.log`를 가을이(채팅 속 Muse)가 읽고 이어서 작업한다. | 구현이 필요 없다. 다만 실시간성은 떨어진다. |

주의: Muse 공개 API는 없다. "Muse API 키를 넣으면 된다"는 방식은 존재하지 않으니
그런 키를 만들거나 코드에 넣지 않는다.

## 배포 옵션 비교

| 옵션 | 방법 | 장점 | 단점 | 서준 확인 사항 |
| --- | --- | --- | --- | --- |
| (a) 이 VM에서 systemd 서비스로 상시 실행 (권장) | 이 저장소를 VM에 두고 `office/bridge/muse-bridge.service`를 systemd에 등록한다. `.env`는 서비스 환경 변수로 넣는다. | 추가 비용 없음. 로그·멘션 기록을 바로 볼 수 있다. 웹훅(B 옵션)과 같은 머신이라 연결이 쉽다. | VM이 꺼지면 브리지도 멈춘다. VM 소유자(서준) PC가 아니라면 별도 서버가 필요하다. | VM을 상시 켜둘 것인지, 서비스 등록을 허용하는지. |
| (b) 외부 호스트 (Railway / Fly.io 등) | 이 폴더만 배포한다. 환경 변수는 호스트의 시크릿 설정에 넣는다. | VM과 무관하게 24시간 돈다. | 무료 티어는 슬립·재시작이 있다. 외부 호스트에 오피스 비밀번호를 맡겨야 한다. 웹훅(B 옵션)은 이 VM과 따로 연결해야 한다. | 호스트 계정·비용, 시크릿 관리 주체. |
| (c) GitHub Actions 폴링 | 워크플로우가 몇 분마다 실행돼 밀린 멘션에 답장한다. | 배포가 필요 없다. | 실시간이 아니다(수 분 지연). 매 실행마다 로그인·구독을 다시 해야 해서 중복 답장 위험이 크다. Actions 로그에 멘션 내용이 남는다. | **권장하지 않는다.** 실시간 대화 목표와 맞지 않는다. |

## 파일

| 파일 | 역할 |
| --- | --- |
| `muse-bridge.js` | 메인 프로세스: 로그인, 구독, 멘션 처리, 상태·사용량 보고, 종료 처리 |
| `replies.js` | 순수 로직: 멘션 파싱, 라우팅, 규칙 답장, 웹훅 연결, KST 계산 |
| `replies.test.mjs` | `npm test`로 도는 테스트 (Firebase 없이) |
| `config.js` | 환경 변수 읽기. 비밀값은 여기에 두지 않는다 |
| `package.json` | `firebase@^10.14.1` (웹 화면과 같은 버전) |
| `.env.example` | 환경 변수 견본. 실제 값은 `.env`에만 쓴다 |
| `.gitignore` | `node_modules/`, `.env`, `data/`를 커밋에서 뺀다 |

## 문제 해결

| 증상 | 원인·대처 |
| --- | --- |
| `로그인 실패` | `OFFICE_PASSWORD`가 틀렸거나 이메일/비밀번호 로그인이 꺼졌다. Firebase 콘솔에서 확인한다. |
| `Permission denied` / 구독 실패 | 규칙이 로그인 계정의 읽기·쓰기를 막고 있다. 위 "서준이 확인해야 할 것" 1번을 확인한다. |
| 답장이 안 온다 | 1) 브리지가 돌고 있는지, 2) 멘션이 `@가을이` 형태인지(멘션 칩으로 넣으면 확실하다), 3) `data/mentions.log`에 멘션이 찍혔는지 확인한다. |
| 답장이 두 번 온다 | 브리지가 두 곳에서 돌고 있다. 한 곳만 남기고, `bridge/muse/heartbeat`를 확인한다. |
| 책상이 계속 "검증 전"이다 | 브리지가 상태 보고를 못 하고 있다. 로그인·규칙을 확인한다. |

## 오늘 업무 보고

작업이 끝난 뒤 완료 결과·보고를 남기는 규약은 [`../DAILY-TASKS.md`](../DAILY-TASKS.md)에 있다.
`/dailyTasks/{YYYY-MM-DD}/{memberKey}/routine|assigned/{taskId}`에 `done`·`status`·`resultUrl`·`reportSummary`를 쓴다.
