# Naver Clip 자동 업로드 파이프라인 (`naver_clip/`)

네이버 클립은 공개 업로드 API가 없어, `clip_gate.py`(하드 게이트 검수기) 통과본만 `clip_uploader.py`(Playwright 웹 업로더)로 `https://clipcreators.naver.com/web`에 올리는 안전 구조입니다.

## 단일 정방향 원칙
- `롱폼(16:9) → 쇼츠(80~90초 60fps) → 릴스(60fps) → 틱톡/네이버 클립(60fps)`
- `miclab-yt-pipeline` `PASS + seal_sha256` 통과본만 입력합니다.

## 규격 하드 게이트 (`clip_gate.py`)
| 항목 | 기준 |
| --- | --- |
| 해상도/비율 | `9:16` (`1080×1920` 정본, 오차 ≤ 0.02) |
| 코덱 | `H.264` (`avc1`) |
| 프레임 | `30~60fps` (정본 `60fps`, `--strict-60fps` 지원) |
| 길이 | `≤ 90초` (정본 `80~90초` 권장) |
| 용량 | `≤ 8GB` |
| 무결성 | `--seal-sha256` 일치 검증 |
| 메타데이터 | 제목 1~60자(`*` 금지), 책임 전가 문구 금지(`확인하세요`/`물어보세요`), 해시태그 중복 금지(최대 15개) |

`ffprobe` 는 `PATH` 우선, 없으면 `/opt/homebrew/bin/ffprobe` → `/usr/local/bin/ffprobe` 순으로 자동 보완합니다(맥미니 기본 `PATH` 에 홈브루가 없는 경우 대응).

## 실측 UI 흐름 (2026-12-26 맥미니 기준)
1. 대시보드 `/web` → **`업로드` → `동영상 업로드`** 2단계 클릭 → `/web/upload` 이동
2. `/web/upload` 의 `input[type=file]` (`accept=".mp4,..."`, `"video"` 문자열 없음)로 영상 첨부
3. 첨부 후 **`/web/draft/<id>`** 편집 화면으로 자동 이동 (이후 화면이 `draft_url`)
4. 입력 항목
   - **제목 입력칸 없음** → `textarea#content-description` (필수 `설명 *`, 최대 3,000자)에 `설명 + 빈 줄 + #해시태그` 입력 (해시태그 칩 자동 인식)
   - **콘텐츠 링크** 섹션: `블로그` / `네이버TV` / `뉴스` 중 1개 선택. `블로그` → 모달의 `내 블로그 글` 기본 목록 우선 매칭, 없으면 `블로그 검색` fallback
     - 주의: 검색 결과에서 선택하면 칩 제목에 `<em class="srch">...</em>` HTML 태그가 그대로 노출되는 UI 글리치가 있어, 업로더가 경고(`BLOG_LINK_SEARCH_FALLBACK` / `BLOG_LINK_HTML_GLITCH`)를 출력합니다
   - **카테고리 1·2차** 선택 (필수 `*`)
   - 별도 `정보 태그` 섹션(장소·쇼핑·여행 등, 최대 5개)은 현재 자동화하지 않음
5. 필수(`*`) 항목: **설명 / 커버 선택 / 카테고리(1·2차)** · 하단 버튼: `취소` · `임시저장` · `등록`

## 사용법

```bash
# 0) 맥미니 실행 힌트: playwright 는 /usr/local/bin/python3 (3.12.10) 에 설치돼 있음
/usr/local/bin/python3 -c "import playwright; print(playwright.__file__)"

# 1) 최초 1회 로그인 세션 저장 (세션 파일 naver_clip_state.json 은 절대 커밋 금지)
/usr/local/bin/python3 naver_clip/clip_uploader.py --login

# 2) 규격·메타 검수 (PASS일 때 exit 0)
/usr/local/bin/python3 naver_clip/clip_gate.py --video master.mp4 --meta meta.json --strict-60fps

# 3) 드라이런 (기본값: 업로드→설명 입력→선택 항목→스크린샷까지, 등록/임시저장 미클릭)
/usr/local/bin/python3 naver_clip/clip_uploader.py --video master.mp4 --meta meta.json --dry-run

# 4a) 임시저장 (임시저장 버튼 클릭)
/usr/local/bin/python3 naver_clip/clip_uploader.py --video master.mp4 --meta meta.json --draft

# 4b) 실제 발행 (승인 후 명시 플래그로만 실행)
/usr/local/bin/python3 naver_clip/clip_uploader.py --video master.mp4 --meta meta.json --publish
```

### 모드·종료 코드
| 모드 | 동작 | 비고 |
| --- | --- | --- |
| `--dry-run` (기본) | 입력·선택·스크린샷까지, `등록`/`임시저장` 미클릭 | `draft_url` 출력 |
| `--draft` | `임시저장` 클릭 | `upload_history.jsonl` 에 `draft_saved` 기록(중복 차단에는 미포함) |
| `--publish` | 필수 항목 충족 시에만 `등록` 클릭 | 미설정 시 경고 후 중단(exit 6), 클릭 후에도 `/web/draft/` 에 머물면 `publish_incomplete`(exit 4) |

- exit `0` 성공 · `1` 게이트/중복/입력 오류/UI 흐름 오류 · `2` 세션파일·playwright 없음 · `3` 로그인 필요 · `4` 버튼 없음/발행 미완 · `6` 발행 필수 항목 미설정으로 중단
- `--publish` 는 `커버 선택`(휴리스틱: 화면에 '커버 선택' 컨트롤이 미선택 상태로 보임) / `카테고리 1·2차` / 요청한 `콘텐츠 링크(블로그)` 가 확인되지 않으면 **등록을 클릭하지 않고** 경고와 스크린샷만 남깁니다.
- `upload_history.jsonl` 의 `status: published` 해시만 중복 차단에 사용합니다(`--allow-duplicate` 로 해제).

### `meta.json` 예시
```json
{
  "title": "광주 카페따므 로스터리 카페 핸드드립",
  "description": "광주 카페따므 로스터리 카페 다녀온 기록이에요. 매일 10:00~24:00, 팥빙수 1인 10,000원 · 2인 18,000원.",
  "hashtags": ["광주카페따므", "카페따므", "광주로스터리카페", "광주핸드드립", "광주카페"],
  "seal_sha256": "...",
  "blog_url": "https://blog.naver.com/example_blog/224464186846",
  "blog_link_title": "광주 카페따므 후기, 로스터리 카페 핸드드립과 팥빙수 입간판",
  "category_1": "여행",
  "category_2": "국내여행"
}
```
- `title` 은 클립 UI 에 제목 입력칸이 없어 설명란에는 들어가지 않지만, 게이트 검수·이력 기록에 사용합니다.
- 선택 필드: `blog_link_title`(내 블로그 글 목록 매칭 제목) / `blog_url`(글 번호 `logNo` 추출해 매칭, 설명란 링크 첨부용은 아님) / `blog_link_query`(블로그 검색 fallback 검색어 수동 지정) / `category_1`, `category_2`.
- `description + 해시태그` 합계가 3,000자를 넘으면 브라우저를 열기 전에 중단합니다.
