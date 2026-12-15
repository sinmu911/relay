# 오늘 업무(/dailyTasks) — 화면·에이전트 보고 규약

합동비서실(`office/index.html`) 왼쪽 사이드바 **📋 업무** 탭과 멤버 카드의 **오늘 업무**가 읽는 자리다.
서준님이 앱마다 들어가지 않고 한 화면에서 "오늘 기본업무를 했는지 + 따로 시킨 일 + 완료 결과/보고"를
보기 위한 것이라, 에이전트는 **완료 결과와 보고를 여기에 남긴다**(각 앱에서 따로 보고하지 않는다).

## 경로

```
/dailyTasks/{YYYY-MM-DD}/{memberKey}/routine/{taskId}
/dailyTasks/{YYYY-MM-DD}/{memberKey}/assigned/{taskId}
```

- 날짜는 **KST 00:00 기준**이다(`2026-12-11`). 화면은 자정이 지나면 새 날짜 키로 자동 전환한다.
- `memberKey`는 화면 좌석 키다(11석): `yeolmaedal` `gyeouri` `macmorning` `seojuntab` `yeoreumi`
  `claude` `gemini` `codex` `keyring` `gublog` `tistory`
  (2026-12-15: `gaeuli`(가을이)·`yeolharu`(열하루) 좌석과 뮤즈팀·muse 방 삭제, `seojuntab`(봄이 — 옛 표기 서준탭) 추가.
  같은 날 서준님 "서준탭이 아니고 봄이야"로 표시명을 `봄이`로 바꿨어요(키·토큰은 그대로 `seojuntab`).
  `yeoreumi`(여름이)는 피클 계정 `@aipaedeu1` 의 자리로 피클팀에 옮겼어요. 옛 키 `shubongi`/`bomi`/`chijeu`는
  화면 키 `keyring`/`gublog`/`tistory`로 매핑돼요.)
- `taskId`는 아래 기본업무 id를 그대로 쓰거나, 지시업무는 임의의 키(예: Firebase `push()` 키)를 쓴다.
- **배열 대신 id를 키로 한 객체**로 쓴다(예: `routine/blog`). 화면은 배열도 읽지만, 배열로 쓰면
  기본업무 id와 이어지지 않아 템플릿 항목이 한 번 더 보일 수 있다.

## 항목 필드

| 필드 | 타입 | 설명 |
| --- | --- | --- |
| `title` | string | 업무 제목(없으면 기본업무 템플릿 제목) |
| `done` | boolean | 완료 여부(진행률·좌석 배지 기준) |
| `status` | string | `pending` · `working` · `done` · `failed` |
| `resultUrl` | string | 작업완료 페이지 주소(블로그 글·인스타 글·스레드 글 등) |
| `resultTitle` | string | 결과 제목(보고 페이지에 표시) |
| `reportSummary` | string | 보고 전문. 여러 줄 가능, URL은 자동 링크 |
| `updatedAt` | number | 마지막 갱신 시각(ms) |
| `assignedAt` | number | 지시업무를 받은 시각(ms, `assigned`만) |
| `sourceMsgId` | string | 지시한 메시지 키(선택) |

완료는 `done: true` + `status: "done"`으로 함께 쓴다. 실패는 `status: "failed"`만 써도 화면에
붉은 `실패` 배지로 보인다. `resultUrl`이나 `reportSummary`가 있으면 항목에 **보고 보기**가 붙고,
누르면 보고 페이지(모달)에 결과 링크와 보고 전문이 뜬다.

## 기본업무 id (템플릿)

| 멤버 | key | id | 기본 제목 |
| --- | --- | --- | --- |
| 열매달 | `yeolmaedal` | `longform` | 유튜브 롱폼·전체 운영 총괄 |
| 겨울이 | `gyeouri` | `shorts` | 틱톡·유튜브 쇼츠 제작·업로드 |
| 맥모닝 | `macmorning` | `macmini` | 아침 전수 스캔·세무/ERP·합동비서실 관리 |
| 클로드 | `claude` | `erp` | 맥미니 ERP·시스템 총괄 |
| 제미나이 | `gemini` | `research` | 리서치·보조 분석 |
| 코덱스 | `codex` | `code` | 코드·자동화 개발·검증 |
| 봄이 | `seojuntab` | `youtube_upload` | 유튜브 스튜디오 업로드·예약·자막·CTR 점검 |
| 여름이 | `yeoreumi` | `instagram` | 인스타그램 포스팅·릴스 |
| 여름이 | `yeoreumi` | `threads` | 스레드 포스팅·관리 |
| 팀장 | `keyring` (`shubongi`) | `keyring_lead` | 키링팀 진행 총괄·점검 |
| 구글 | `gublog` (`bomi`) | `blog` | 구글블로그 일일 1편 개선·발행 |
| 카카오 | `tistory` (`chijeu`) | `tistory` | 티스토리 일일 발행 |

템플릿에 없는 id로 쓰면 그 멤버의 목록 뒤에 그대로 추가된다(임의 업무도 가능).
템플릿 항목은 저장 전까지 화면에서 `대기`로 보이고, 체크하거나 보고가 들어오면 그때 노드가 생긴다.

## 쓰는 방법

### Firebase JS (예: 옛 뮤즈 브리지 — 지금은 은퇴)

```js
import { getDatabase, ref, update } from "firebase/database";

const day = "2026-12-11"; // KST 날짜
await update(ref(db, `dailyTasks/${day}/gublog/routine/blog`), {
  title: "구글블로그 일일 1편 개선·발행",
  done: true,
  status: "done",
  resultUrl: "https://seojunbite.blogspot.com/...",
  resultTitle: "동탄 롯데백화점 L.POINT 후기",
  reportSummary: "발행 완료 · 색인 요청까지 마침\nhttps://seojunbite.blogspot.com/...",
  updatedAt: Date.now(),
});
```

### REST (오피스 계정 ID 토큰)

```bash
# 1) 오피스 계정으로 ID 토큰 (비밀번호는 환경변수로만)
TOKEN=$(curl -s "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=$FIREBASE_API_KEY" \
  -H 'Content-Type: application/json' \
  -d "{\"email\":\"office@seojun.local\",\"password\":\"$OFFICE_PASSWORD\",\"returnSecureToken\":true}" \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["idToken"])')

# 2) 업무 보고 쓰기 (PATCH — 해당 필드만 갱신)
curl -s -X PATCH \
  "https://seojun-pickle-office-default-rtdb.asia-southeast1.firebasedatabase.app/dailyTasks/2026-12-11/gublog/routine/blog.json?auth=$TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"done":true,"status":"done","resultUrl":"https://...","reportSummary":"발행 완료","updatedAt":1796970000000}'
```

맥미니 `~/MicLab/office_agent/office_agent_bridge.py`에는 아직 `/daily-task` 라우트가 없다.
그 브리지에 붙이려면 `Api.handle()`의 `/status` 라우트 옆(같은 파일 `if path == "/status"` 블록)에
라우트를 하나 추가하고, `Bridge`에 RTDB PATCH 메서드를 두면 된다. 라우트 추가는 브리지 재기동이
필요하므로(응답 중단) 화면·스키마를 먼저 배포하고 별도로 붙인다.
