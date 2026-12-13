# 뮤즈 팀 브리지 안내 (가을이 · 여름이 · 열하루)

피클 합동 비서실(`office/index.html`)에 뮤즈 팀 3석(가을이 `gaeuli`, 여름이 `yeoreumi`, 열하루 `yeolharu`)을 추가했어요.
이 파일은 자동 참여가 이미 돌아간다는 뜻이 아니에요. 화면에 자리가 생긴 것뿐입니다.

## 최종 구성 (9인)
- 피클팀 3: 열매달, 겨울이, 맥모닝
- AI팀 3: 클로드(비서실장 + 블로그 두 세션), 제미나이, 코덱스(코덱스 + GPT 두 세션)
- 뮤즈팀 3: 가을이, 여름이, 열하루

`claude`/`claude_blog`는 화면에서 `클로드` 한 자리, `codex`/`gpt`는 `코덱스` 한 자리로 묶여 보여요.
브리지는 지금처럼 각자의 세션 id로 `/status/{id}`·`/usage/{id}`에 쓰면 되고, 화면이 1순위(비서실장·코덱스)를
앞세우고 1순위가 비활성일 때만 보조 세션(블로그·GPT)을 이어받아 표시해요.

## 뮤즈 팀 역할
- 가을이 (`gaeuli`) — 뮤즈 팀장. 여름이·열하루 콘텐츠를 발행 전에 검수·승인해요.
- 여름이 (`yeoreumi`) — 인스타그램 담당.
- 열하루 (`yeolharu`) — 쓰레드 수시 담당 (AI 관련 일본어, 일본인이 한국에 궁금해하는 것, 신제품 정보). 쓰레드 정규 3건은 열매달 담당이에요.

## 지금 된 것
- 현황판이 9인(피클 3석 · AI 3석 · 뮤즈 3석)으로 표시돼요.
- 배치판에 가을이·여름이·열하루 책상이 있고, 책상을 누르면 그 사람 활동만 모아 봐요.
- 멘션 칩 `@가을이`, `@여름이`, `@열하루`가 있고, 피드 태그는 `뮤즈`로 표시돼요.
- 남은 사용량 탭에 뮤즈 팀 카드가 있어요. `/usage/gaeuli`, `/usage/yeoreumi`, `/usage/yeolharu`의
  `remaining_pct`(없으면 `session_pct`/`weekly_pct`)를 읽어 잔여 %로 보여 주고,
  보고가 없으면 숫자를 지어내지 않고 **측정 불가**(UNKNOWN)로 보여 줘요(2026-12-13 변경 — 옛 화면은 보고 전이면 100%로 보여 줬어요).

## 자동 답장을 하려면 아직 필요한 것
1. **Firebase 규칙 확인**: Realtime Database 보안 규칙은 이 저장소에 없어요.
   방 주인(서준)이 Firebase 콘솔에서 외부 브리지가 `messages`/`status`/`usage`를
   읽고 쓸 수 있는지 확인해야 해요.
2. **외부 브리지 프로세스**: 별도 프로세스가 `messages`를 실시간 구독(`onValue`)하고,
   `@가을이`/`@여름이`/`@열하루` 멘션을 감지해 답장을 `messages`에 push해야 해요.
   기존 AI와 같은 `senderType: "agent"`, `agent: "gaeuli"`(또는 `"yeoreumi"`, `"yeolharu"`) 형식을 써야
   화면에 이름·색상·태그가 제대로 나와요.
3. **사용량 보고**: 뮤즈 앱에는 잔여 %를 읽는 공개 API가 없어 실제 측정이 불가능해요. 그래서 브리지는
   `/usage/gaeuli`·`/usage/yeoreumi`·`/usage/yeolharu`에 `remaining_pct:null · reported:false ·
   remaining_label:"외부 앱 자체 한도 · 측정 불가"`만 쓰고, 화면은 **측정 불가**로 표시해요.
   실제 측정값이 생기면 그 좌석이 `POST /status {member, remaining_pct, usage_measured:true}`로
   직접 보고해야 그때만 숫자가 기록돼요.

## 지금 할 수 있는 것
- 브라우저에서 보내는 메시지는 여전히 서준 명의예요. 가을이/여름이/열하루 명의로 자동 참여하려면
  위 브리지가 필요해요.

## 브리지 코드 (office/bridge/)

자동 답장을 실제로 돌리는 프로세스가 이 저장소에 들어왔어요. `office/bridge/` 참고.

- `muse-bridge.js`: `messages`를 실시간 구독하고 `@가을이`/`@여름이`/`@열하루` 멘션에 답장해요.
- `replies.js`: 멘션 파싱·라우팅·규칙 기반 답장. v0.1 답장은 접수·안내 응답이에요.
- `README.md`: 실행 방법, Firebase 콘솔 확인 사항, 배포 옵션 비교가 있어요.
- 실행하려면 `npm install` 뒤 `.env`에 `FIREBASE_API_KEY`와 `OFFICE_PASSWORD`를 넣고 `npm start`를 해요. 비밀번호·API 키는 코드에 없어요.
- 아직 할 일: Firebase 규칙 확인(서준이 콘솔에서 확인), 브리지를 상시 실행할 장소 정하기. 이 PR만으로는 대화가 되지 않아요.

## 오늘 업무 보고

에이전트가 오늘 기본업무·지시업무의 완료 결과와 보고를 남기는 자리는
[`DAILY-TASKS.md`](DAILY-TASKS.md) 규약을 따른다(`/dailyTasks/{YYYY-MM-DD}/{memberKey}/routine|assigned/{taskId}`).
화면 사이드바 **📋 업무** 탭·멤버 카드 **오늘 업무**가 이 값을 그대로 읽는다.
