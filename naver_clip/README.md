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

## 사용법

```bash
# 1) 최초 1회 로그인 세션 저장
python3 naver_clip/clip_uploader.py --login

# 2) 규격·메타 검수 (PASS일 때 exit 0)
python3 naver_clip/clip_gate.py --video master.mp4 --meta meta.json --strict-60fps

# 3) 드라이런 (기본값: 파일 첨부·입력·스크린샷까지만)
python3 naver_clip/clip_uploader.py --video master.mp4 --meta meta.json --dry-run

# 4) 실제 발행 (승인 후 명시 플래그로만 실행)
python3 naver_clip/clip_uploader.py --video master.mp4 --meta meta.json --publish
```

`meta.json` 예시:
```json
{
  "title": "용인 모현 닭칼국수 1분 정리",
  "description": "영업 11:00~20:30, 주차 가능. 칼국수 9,500원.",
  "hashtags": ["용인맛집", "모현맛집", "닭칼국수"],
  "seal_sha256": "..."
}
```
