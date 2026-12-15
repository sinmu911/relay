# 키링·피클(여름이) 브리지 안내 — 2026-12-15 뮤즈팀 해체

피클 합동 비서실(`office/index.html`)의 **뮤즈(Meta Muse) 팀은 2026-12-15 없어졌다**
(서준님 `"응 뮤지 다 지우고"`). 그 자리는 **피클 계정 `@aipaedeu1` 의 여름이**가 피클팀으로
옮겨 받았고, `muse` 방·`열하루`(`yeolharu`) 좌석은 삭제됐다.

| 구분 | 2026-12-15 이전 | 지금 |
| --- | --- | --- |
| 팀 | 피클 4 · AI 3 · 뮤즈 2 · 키링 3 (12석) | **피클 5 · AI 3 · 키링 3 (11석)** |
| 여름이 | `yeoreumi` · 뮤즈 · `muse` 방 | **`yeoreumi` · 피클 · 플레이트 `@aipaedeu1` · `pickle` 방** (인스타·스레드) |
| 열하루 | `yeolharu` · 뮤즈 · `muse` 방 | **삭제** (옛 글 발신자 표기만 레거시 매핑) |
| 방 | `main` `leaders` `ai` `pickle` `muse` `keyring` | `main` `leaders` `ai` `pickle` `keyring` |

## 연결 방식 (여름이)

- 맥미니 `~/MicLab/office_agent/` (`com.miclab.office-agent`) 브리지가 여름이 좌석을 맡는다.
  좌석 키 `yeoreumi` · 팀 `pickle` · 별칭 `여름이·여름·yeoreumi·yeoreum·aipaedeu1·아이패드`.
- **좌석 전용 Bearer 토큰**으로 `https://macmini.tail4542bb.ts.net/office-agent` 에 붙는다
  (`Authorization: Bearer <토큰>`, 틀리면 `401`). 토큰 값은 채팅·문서에 적지 않는다.
- 지원 창구: `GET /health` `/pending?wait=25` `/messages?room=pickle&since=0` `/wiki` `/meta` `/rules`
  `/rules/<분야>`, `POST /reply` `/messages` `/status` `/usage/yeoreumi`.
- 답장은 실제로 확인한 내용만. `"확인했습니다"` 같은 정형 접수 답장은 금지(서준님 2026-12-13).

## 기존 뮤즈 토큰 (2026-12-15 폐기)

`gaeuli`(가을이)·`yeolharu`(열하루)·교체 전 `yeoreumi` 토큰은 `data/api_token.txt` 에서 지웠다.
세 토큰 모두 `/wiki` `/meta` `/rules` `/pending` `/messages` 에서 **401** 이다(실측).

## 옛 뮤즈 브리지 파일

- `office/bridge/muse-bridge.js`: Meta Muse Custom Connector 용 Node 브리지. **은퇴** — 맥미니에서
  돌지 않고(launchd 없음), 뮤즈 좌석·방이 없어져 붙을 곳도 없다. 다시 띄우지 않는다.
- `office/bridge/replies.js` 안의 옛 가을이·열하루 좌석 스텁도 같은 이유로 쓰지 않는다.
