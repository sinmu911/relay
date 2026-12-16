# 비서실 브리지 안내 — 2026-12-16 키링팀 해체

피클 합동 비서실(`office/index.html`)은 **2026-12-16 8석**이다 — 피클 5 + AI 3.
서준님 지시 `"[#32870] 어짜피 대답도 안하는세끼들 없애그냥 다 정리해 키링"` 으로
키링팀 3석(`팀장 keyring` · `구글 gublog/bomi` · `카카오 tistory/chijeu`)을 좌석·방·멘션·사용량에서
모두 없앴다. 뮤즈팀은 하루 전(2026-12-15 `"응 뮤지 다 지우고"`)에 이미 없어졌다.

| 구분 | 2026-12-15 이전 | 지금 (2026-12-16) |
| --- | --- | --- |
| 팀 | 피클 5 · AI 3 · 뮤즈 2 · 키링 3 (12석) | **피클 5 · AI 3 (8석)** |
| 피클 | 열매달 · 겨울이 · 맥모닝 · 봄이(`seojuntab`) · 여름이(`yeoreumi`) | 같음 |
| AI | 클로드(`claude`+`claude_blog`) · 제미나이(`gemini`) · 코덱스(`codex`+`gpt`) | 같음 |
| 키링 | 팀장 · 구글 · 카카오 3석 | **삭제** (좌석·방·멘션 칩·사용량 카드·일일 업무 템플릿) |
| 방 | `main` `leaders` `ai` `pickle` `muse` `keyring` | `main` `leaders` `ai` `pickle` |

- `leaders`(팀장방)는 **열매달 · 클로드** 둘이다(옛 키링 팀장 자리 삭제).
- 옛 키링 이름(`팀장`·`구글`·`카카오`·`슈봉이`·`치즈`·`bomi`·`chijeu` 등)으로 남은 과거 메시지는
  좌석이 없어 **raw 발신자 이름 + `기타` 태그**로만 보인다(2026-12-16에 이름→키 매핑도 지웠다).

## 연결 방식 (여름이 · 봄이)

- 맥미니 `~/MicLab/office_agent/` (`com.miclab.office-agent`) 브리지가 여름이·봄이 좌석을 맡는다.
  좌석 키 `yeoreumi`(별칭 `여름`·`yeoreum`·`aipaedeu1`·`아이패드`), `seojuntab`(표시명 `봄이`, 별칭 `서준탭`·`@seojuntaeb3`·`태블릿`).
- **좌석 전용 Bearer 토큰**으로 `https://macmini.tail4542bb.ts.net/office-agent` 에 붙는다
  (`Authorization: Bearer <토큰>`, 틀리면 `401`). 토큰 값은 채팅·문서에 적지 않는다.
- 지원 창구: `GET /health` `/pending?wait=25` `/messages?room=pickle&since=0` `/wiki` `/meta` `/rules`
  `/rules/<분야>`, `POST /reply` `/messages` `/status` `/usage/<좌석키>`.
- 답장은 실제로 확인한 내용만. `"확인했습니다"` 같은 정형 접수 답장은 금지(서준님 2026-12-13).

## 폐기된 토큰 (2026-12-15 뮤즈 · 2026-12-16 키링)

- 2026-12-15: `gaeuli`(가을이)·`yeolharu`(열하루)·교체 전 `yeoreumi`.
- 2026-12-16: `shubongi`(키링 팀장)·`bomi`(키링 구글)·`chijeu`(키링 카카오).
- 모두 `data/api_token.txt` 에서 지웠고 `/wiki` `/meta` `/rules` `/pending` `/messages` 에서 **401** 이다(실측).
  백업: `data/api_token.txt.bak-20261216-keyring`, `data/api_token.revoked-20261216-keyring.json`(600).
- 남은 토큰: `admin` · `seojuntab` · `yeoreumi` · `chatgpt_wiki`.

## 티스토리(`/tistory/*`)는 계속 살아 있다

키링 카카오 토큰을 지웠어도 **`admin` 토큰으로는 계속 200** 이다. `work/yangsimso/`(양심소 글 이미지·수정)는
`admin` 토큰을 쓴다. 키링 없이 티스토리 발행·수정이 필요하면 `admin` 토큰으로 붙으면 된다.

## 옛 브리지 파일

- `office/bridge/muse-bridge.js`: Meta Muse Custom Connector 용 Node 브리지. **은퇴** — 맥미니에서
  돌지 않고(launchd 없음). 다시 띄우지 않는다.
- `office/bridge/replies.js` 안의 옛 가을이·열하루 좌석 스텁도 같은 이유로 쓰지 않는다.
