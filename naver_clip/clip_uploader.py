#!/usr/bin/env python3
"""Playwright uploader for Naver Clip Creator web (clipcreators.naver.com/web).

Naver Clip does not provide a public upload API, so this script drives the
creator web interface with a persisted Playwright storage state.

2026-12-26 맥미니 실측 UI 흐름 반영:
  1. 대시보드(/web)에서 [업로드] → [동영상 업로드] 2단계 클릭 → /web/upload 이동
  2. /web/upload 의 input[type=file] (accept=".mp4,...", accept 에 "video" 문자열 없음)로 첨부
  3. 첨부 후 자동 이동하는 /web/draft/<id> 편집 화면에서
     textarea#content-description (필수 '설명 *', 최대 3,000자)에 설명+해시태그 입력
     (제목 입력칸 없음 — 해시태그는 설명란의 '#태그'를 자동으로 칩 인식)
  4. 선택 항목:
     - 콘텐츠 링크 > 블로그: meta.blog_link_title / blog_url 로 '내 블로그 글' 목록 우선 매칭
       (없으면 '블로그 검색' fallback — 검색 결과 선택 시 <em class="srch"> HTML 태그 노출 글리치 경고)
     - 카테고리 1·2차: meta.category_1 / category_2
  5. 하단 버튼: 취소 · 임시저장(--draft) · 등록(--publish)
     - 기본 --dry-run: 입력까지만 하고 등록/임시저장 미클릭, 스크린샷·초안 URL 출력
     - --draft: 임시저장 클릭
     - --publish: 필수 항목(설명·커버 선택·카테고리 1·2차) 미설정 시 경고 후 중단, 충족 시에만 등록 클릭

Safety guarantees:
  1. Re-validates the video and metadata via clip_gate.py before opening a browser.
  2. Refuses duplicate uploads by video SHA-256 unless --allow-duplicate is passed.
  3. Defaults to --dry-run (fills the form and saves a screenshot without publishing).
  4. Publishes only when --publish is explicitly specified.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from clip_gate import run_gate, sha256_file  # noqa: F401  (sha256_file 은 외부 호출 호환용)

CLIP_URL = "https://clipcreators.naver.com/web"
UPLOAD_URL_PATTERN = re.compile(r"/web/upload(?:[/?#]|$)")
DRAFT_URL_PATTERN = re.compile(r"/web/draft/")
DESCRIPTION_SELECTOR = "textarea#content-description"
DESCRIPTION_MAX_LEN = 3000
WAIT_TIMEOUT_MS = 30000
UPLOAD_NAV_TIMEOUT_MS = 30000
DRAFT_TIMEOUT_MS = 120000
DEFAULT_STATE = Path("naver_clip_state.json")
DEFAULT_HISTORY = Path("upload_history.jsonl")
BLOG_HTML_GLITCH_MARKERS = ("<em", "</em", "srch")
UPLOAD_MENU_POLL_TIMEOUT_SEC = 15.0
UPLOAD_MENU_POLL_INTERVAL_SEC = 1.2
UPLOAD_MENU_POLL_STEP_MS = 200


# ---------------------------------------------------------------------------
# 순수 헬퍼 (단위 테스트 가능)
# ---------------------------------------------------------------------------

def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def norm_text(value: Any) -> str:
    return re.sub(r"\s+", " ", str(value or "")).strip()


def build_caption(description: str, tags: list[str]) -> str:
    """설명란 값 = 설명 + 빈 줄 + #해시태그 목록 (해시태그 칩 자동 인식)."""
    caption = str(description or "").strip()
    if tags:
        tag_line = " ".join(f"#{t}" for t in tags)
        caption = f"{caption}\n\n{tag_line}".strip()
    return caption


def extract_blog_log_no(url: str | None) -> str | None:
    """blog.naver.com/<id>/<logNo> 또는 ?logNo=<logNo> 에서 글 번호 추출."""
    if not url:
        return None
    m = re.search(r"blog\.naver\.com/[^/?#]+/(\d+)", url)
    if m:
        return m.group(1)
    m = re.search(r"[?&]logNo=(\d+)", url, re.IGNORECASE)
    if m:
        return m.group(1)
    return None


def blog_search_candidates(title: str | None, query_override: str | None = None) -> list[str]:
    """'블로그 검색' fallback 에서 시도할 검색어 후보(우선순위 순, 중복 제거)."""
    out: list[str] = []

    def add(value: Any) -> None:
        v = norm_text(value).strip(" ,.;:·-")
        if v and v not in out:
            out.append(v)

    add(query_override)
    if title:
        add(title)
        tokens = [t for t in re.split(r"[\s,.;:·\-/()\[\]\"'“”‘’]+", title) if len(t) >= 2]
        if tokens:
            add(max(tokens, key=len))
            add(tokens[0])
    return out


def extract_meta_options(meta: dict[str, Any]) -> dict[str, Any]:
    """meta.json 의 선택 필드 정규화."""
    blog_title = str(meta.get("blog_link_title") or "").strip()
    blog_url = str(meta.get("blog_url") or "").strip()
    blog_query = str(meta.get("blog_link_query") or "").strip()
    return {
        "blog_requested": bool(blog_title or blog_url),
        "blog_link_title": blog_title or None,
        "blog_url": blog_url or None,
        "blog_search_query": blog_query or None,
        "blog_log_no": extract_blog_log_no(blog_url),
        "category_1": str(meta.get("category_1") or "").strip() or None,
        "category_2": str(meta.get("category_2") or "").strip() or None,
    }


def load_uploaded_hashes(history_path: Path) -> set[str]:
    if not history_path.exists():
        return set()
    hashes: set[str] = set()
    for line in history_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
            if row.get("status") == "published" and row.get("video_sha256"):
                hashes.add(str(row["video_sha256"]))
        except json.JSONDecodeError:
            continue
    return hashes


def append_history(history_path: Path, row: dict[str, Any]) -> None:
    history_path.parent.mkdir(parents=True, exist_ok=True)
    with history_path.open("a", encoding="utf-8") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


# ---------------------------------------------------------------------------
# 로그인
# ---------------------------------------------------------------------------

def do_login(state_path: Path) -> int:
    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("Playwright가 설치되어 있지 않습니다: pip install playwright && playwright install chromium", file=sys.stderr)
        return 2

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=False)
        context = browser.new_context(viewport={"width": 1280, "height": 900})
        page = context.new_page()
        page.goto(CLIP_URL, wait_until="domcontentloaded")
        print("브라우저에서 네이버 로그인 후 클립 크리에이터 화면이 보이면 Enter를 눌러 주세요.")
        input()
        state_path.parent.mkdir(parents=True, exist_ok=True)
        context.storage_state(path=str(state_path))
        print(f"세션 저장 완료: {state_path}")
        browser.close()
    return 0


# ---------------------------------------------------------------------------
# Playwright UI 헬퍼
# ---------------------------------------------------------------------------

def _visible_one(locator: Any) -> Any:
    """Locator 후보 중 화면에 보이는 첫 번째 요소를 반환(없으면 None)."""
    try:
        count = locator.count()
    except Exception:
        return None
    for i in range(min(count, 30)):
        el = locator.nth(i)
        try:
            if el.is_visible():
                return el
        except Exception:
            continue
    return None


def _first_visible(page: Any, candidates: list[Any]) -> Any:
    for loc in candidates:
        el = _visible_one(loc)
        if el is not None:
            return el
    return None


def _find_upload_button(page: Any) -> Any:
    return _first_visible(
        page,
        [
            page.get_by_role("button", name="업로드", exact=True),
            page.get_by_role("link", name="업로드", exact=True),
            page.get_by_text("업로드", exact=True),
        ],
    )


def _find_video_upload_menu_item(page: Any) -> Any:
    return _first_visible(
        page,
        [
            page.get_by_role("menuitem", name="동영상 업로드"),
            page.get_by_role("button", name="동영상 업로드"),
            page.get_by_role("link", name="동영상 업로드"),
            page.get_by_text("동영상 업로드", exact=True),
        ],
    )


def open_upload_page(page: Any) -> Any:
    """대시보드(/web) → [업로드] → [동영상 업로드] 2단계 클릭으로 /web/upload 이동.

    2026-12-28 실측: /web 로드 직후에는 React 하이드레이션이 끝나지 않아 첫 [업로드]
    클릭이 무시된다(3/3 재현). 그래서 '동영상 업로드' 항목이 나타날 때까지
    UPLOAD_MENU_POLL_INTERVAL_SEC 간격으로 [업로드]를 다시 클릭하며
    최대 UPLOAD_MENU_POLL_TIMEOUT_SEC 까지 폴링한다.
    같은 탭 이동을 기본으로 하고, 새 탭으로 열리는 경우 그 탭을 반환한다.
    """
    if UPLOAD_URL_PATTERN.search(page.url):
        return page
    if _visible_one(page.locator("input[type='file']")) is not None:
        return page

    max_attempts = max(1, math.ceil(UPLOAD_MENU_POLL_TIMEOUT_SEC / UPLOAD_MENU_POLL_INTERVAL_SEC))
    steps_per_attempt = max(1, int(UPLOAD_MENU_POLL_INTERVAL_SEC * 1000 // UPLOAD_MENU_POLL_STEP_MS))
    clicks = 0
    video_btn = None
    for _ in range(max_attempts):
        upload_btn = _find_upload_button(page)
        if upload_btn is None and clicks == 0:
            raise RuntimeError("대시보드(/web)에서 '업로드' 버튼/링크를 찾지 못했습니다.")
        if upload_btn is not None:
            try:
                upload_btn.click()
                clicks += 1
            except Exception:
                pass  # 하이드레이션 중 클릭이 무시·실패할 수 있어 다음 폴링에서 재시도
        for _step in range(steps_per_attempt):
            page.wait_for_timeout(UPLOAD_MENU_POLL_STEP_MS)
            video_btn = _find_video_upload_menu_item(page)
            if video_btn is not None:
                break
        if video_btn is not None:
            break

    if video_btn is None:
        raise RuntimeError(
            "'업로드' 클릭 후 '동영상 업로드' 항목을 찾지 못했습니다. "
            f"({UPLOAD_MENU_POLL_TIMEOUT_SEC:.0f}초 동안 {clicks}회 클릭·재시도)"
        )
    video_btn.click()
    try:
        page.wait_for_url(UPLOAD_URL_PATTERN, timeout=10000)
        return page
    except Exception:
        # 새 탭/팝업으로 열리는 경우 대응
        for pg in reversed(page.context.pages):
            if pg is page:
                continue
            try:
                if UPLOAD_URL_PATTERN.search(pg.url):
                    pg.wait_for_load_state("domcontentloaded", timeout=WAIT_TIMEOUT_MS)
                    return pg
            except Exception:
                continue
        page.wait_for_url(UPLOAD_URL_PATTERN, timeout=UPLOAD_NAV_TIMEOUT_MS)
        return page


def attach_video_file(page: Any, video_path: Path, timeout_ms: int = WAIT_TIMEOUT_MS) -> None:
    """/web/upload 의 파일 input(.mp4 허용, video 문자열 의존 제거)에 영상 첨부."""
    file_input = page.locator("input[type='file'][accept*='.mp4'], input[type='file']").first
    file_input.wait_for(state="attached", timeout=timeout_ms)
    file_input.set_input_files(str(video_path.resolve()))


def wait_for_draft_editor(page: Any, timeout_ms: int = DRAFT_TIMEOUT_MS) -> Any:
    """파일 첨부 후 자동 이동하는 /web/draft/<id> 편집 화면과 설명란을 기다린다."""
    page.wait_for_url(DRAFT_URL_PATTERN, timeout=timeout_ms)
    box = page.locator(DESCRIPTION_SELECTOR).first
    box.wait_for(state="visible", timeout=timeout_ms)
    return box


def fill_description(page: Any, caption: str) -> None:
    box = page.locator(DESCRIPTION_SELECTOR).first
    box.click()
    box.fill(caption)
    try:
        box.press("Tab")  # 해시태그 칩 자동 인식 트리거용 blur
    except Exception:
        pass
    page.wait_for_timeout(600)


def _visible_dialog(page: Any) -> Any:
    for sel in (
        "[role='dialog']",
        "dialog[open]",
        "[class*='modal']",
        "[class*='Modal']",
        "[class*='dialog']",
        "[class*='Dialog']",
    ):
        loc = page.locator(sel)
        try:
            n = loc.count()
        except Exception:
            continue
        for i in range(n - 1, -1, -1):
            el = loc.nth(i)
            try:
                if el.is_visible():
                    return el
            except Exception:
                continue
    return None


def _find_content_link_section(page: Any) -> Any:
    """'콘텐츠 링크' 라벨을 포함하며 '블로그' 옵션을 함께 가진 가장 가까운 컨테이너."""
    label = _visible_one(page.get_by_text("콘텐츠 링크", exact=True))
    if label is None:
        label = _visible_one(page.get_by_text("콘텐츠 링크", exact=False))
    if label is None:
        return None
    node = label
    for _ in range(5):
        try:
            node = node.locator("xpath=..")
            if _visible_one(node.get_by_text("블로그", exact=True)) is not None:
                return node
        except Exception:
            break
    return None


def _find_content_link_blog_button(page: Any) -> Any:
    section = _find_content_link_section(page)
    if section is None:
        return None
    return _first_visible(
        section,
        [
            section.get_by_role("button", name="블로그", exact=True),
            section.get_by_role("link", name="블로그", exact=True),
            section.get_by_role("radio", name="블로그", exact=True),
            section.get_by_text("블로그", exact=True),
        ],
    )


def _match_blog_item(page: Any, *, title: str | None, log_no: str | None) -> tuple[str, Any] | None:
    """'내 블로그 글' 목록/검색 결과에서 글 번호 우선, 없으면 제목으로 항목을 찾는다."""
    if log_no:
        for cand in (
            page.locator(f"a[href*='{log_no}']"),
            page.locator(f"[data-log-no*='{log_no}'], [data-id*='{log_no}']"),
        ):
            el = _visible_one(cand)
            if el is not None:
                try:
                    return norm_text(el.inner_text(timeout=1500)) or log_no, el
                except Exception:
                    return log_no, el
    if title:
        el = _visible_one(page.get_by_text(title, exact=False))
        if el is not None:
            try:
                return norm_text(el.inner_text(timeout=1500)) or title, el
            except Exception:
                return title, el
        head = norm_text(title)[:20].strip()  # 목록에서 제목이 잘려 표시되는 경우 대비
        if head and head != title:
            el = _visible_one(page.get_by_text(head, exact=False))
            if el is not None:
                try:
                    return norm_text(el.inner_text(timeout=1500)) or head, el
                except Exception:
                    return head, el
    return None


def _search_and_pick_blog_item(
    page: Any,
    *,
    title: str | None,
    log_no: str | None,
    query_override: str | None = None,
) -> tuple[str, Any] | None:
    """'블로그 검색' 탭에서 검색어 후보를 차례로 시도해 결과 항목을 찾는다."""
    search_tab = _first_visible(
        page,
        [
            page.get_by_role("button", name="블로그 검색"),
            page.get_by_role("tab", name="블로그 검색"),
            page.get_by_text("블로그 검색", exact=True),
        ],
    )
    if search_tab is not None:
        try:
            search_tab.click()
            page.wait_for_timeout(500)
        except Exception:
            pass

    queries = blog_search_candidates(title, query_override)
    if log_no:
        queries.append(log_no)

    for query in queries:
        box = _first_visible(
            page,
            [
                page.locator("input[placeholder*='검색']"),
                page.locator("input[type='search']"),
                page.locator("[role='dialog'] input[type='text']"),
                page.locator("input[type='text']"),
            ],
        )
        if box is None:
            return None
        try:
            box.click()
            box.fill(query)
            box.press("Enter")
        except Exception:
            continue
        page.wait_for_timeout(1800)
        found = _match_blog_item(page, title=title, log_no=log_no)
        if found is not None:
            return found
        el = _visible_one(page.get_by_text(query, exact=False))
        if el is not None:
            try:
                return norm_text(el.inner_text(timeout=1500)) or query, el
            except Exception:
                return query, el
    return None


def _confirm_modal_if_open(page: Any) -> None:
    dialog = _visible_dialog(page)
    if dialog is None:
        return
    for name in ("선택", "확인", "적용", "첨부"):
        btn = _first_visible(
            dialog,
            [
                dialog.get_by_role("button", name=name, exact=True),
                dialog.get_by_role("link", name=name, exact=True),
            ],
        )
        if btn is not None:
            try:
                btn.click()
                page.wait_for_timeout(500)
                return
            except Exception:
                continue


def evaluate_blog_chip_text(area_text: str, title: str | None) -> tuple[bool, str | None]:
    """첨부 후 '콘텐츠 링크' 영역 텍스트로 실제 첨부된 칩이 목표 제목과 같은지 판정한다.

    하드 게이트: 불일치(BLOG_LINK_CHIP_MISMATCH) 또는 HTML 글리치(BLOG_LINK_HTML_GLITCH)면 실패.
    """
    raw = str(area_text or "")
    if any(marker in raw for marker in BLOG_HTML_GLITCH_MARKERS):
        return False, "BLOG_LINK_HTML_GLITCH"
    target = norm_text(title)
    if not target:
        return False, "BLOG_LINK_TITLE_MISSING"
    if target not in norm_text(raw):
        return False, "BLOG_LINK_CHIP_MISMATCH"
    return True, None


def _blog_card_select_button(el: Any) -> Any:
    """매칭된 제목 요소가 속한 카드(ContentLinkPopup_card__*) 안의 selectBtn 을 반환한다.

    카드 제목 버튼(cardTitleBtn)은 '새 창에서 열기'라 클릭하면 모달의 첫 번째 '선택'
    (최신 글)이 눌려 엉뚱한 글이 첨부된다(2026-12-28 실측). 그래서 매칭 카드의
    selectBtn 을 직접 클릭하기 위해 이 헬퍼를 쓴다.
    """
    card = None
    for xp in (
        "xpath=ancestor::div[contains(@class,'ContentLinkPopup_card__')][1]",
        "xpath=ancestor::*[.//button[contains(@class,'selectBtn')]][1]",
    ):
        try:
            cand = el.locator(xp)
            if cand.count() > 0:
                card = cand.first
                break
        except Exception:
            continue
    scope = card if card is not None else el
    for sel in ("button[class*='selectBtn']", "button[class*='select']"):
        try:
            btn = _visible_one(scope.locator(sel))
        except Exception:
            btn = None
        if btn is not None:
            return btn
    if card is not None:
        try:
            btn = _first_visible(scope, [scope.get_by_role("button", name="선택", exact=True)])
        except Exception:
            btn = None
        if btn is not None:
            return btn
    return None


def attach_blog_link(
    page: Any,
    opts: dict[str, Any],
    *,
    screenshot_dir: Path | None = None,
    stamp: str = "",
) -> dict[str, Any]:
    """콘텐츠 링크 > 블로그 모달에서 글 첨부. 실패해도 예외를 던지지 않고 결과 dict 반환."""
    info: dict[str, Any] = {
        "requested": True,
        "attached": False,
        "via": None,
        "matched_text": None,
        "html_glitch": False,
        "warnings": [],
        "shot": None,
        "click_target": None,
        "chip_verified": False,
        "verify_error": None,
    }
    title = opts.get("blog_link_title")
    log_no = opts.get("blog_log_no")

    try:
        blog_btn = _find_content_link_blog_button(page)
        if blog_btn is None:
            info["warnings"].append("BLOG_LINK_UI_NOT_FOUND: '콘텐츠 링크 > 블로그' 버튼을 찾지 못했습니다.")
            return info
        blog_btn.click()
        page.wait_for_timeout(1200)
    except Exception as exc:
        info["warnings"].append(f"BLOG_LINK_OPEN_FAILED: {exc}")
        return info

    select_clicked = False

    # 1) 기본 목록('내 블로그 글') 우선 매칭 — 제목(새 창 열기)이 아니라 매칭 카드의 selectBtn 직접 클릭
    matched = _match_blog_item(page, title=title, log_no=log_no)
    if matched is not None:
        info["matched_text"] = matched[0]
        try:
            select_btn = _blog_card_select_button(matched[1])
            if select_btn is not None:
                select_btn.click()
                select_clicked = True
                info["click_target"] = "selectBtn"
            else:
                matched[1].click()
                info["click_target"] = "title_fallback"
            page.wait_for_timeout(800)
            info["via"] = "my_blog_list"
            info["attached"] = True
        except Exception as exc:
            info["warnings"].append(f"BLOG_LINK_CLICK_FAILED: {exc}")
    else:
        info["warnings"].append(
            "BLOG_LINK_NOT_IN_MY_LIST: '내 블로그 글' 기본 목록에서 매칭 항목을 찾지 못해 '블로그 검색'으로 fallback 합니다."
        )

    # 2) fallback: 블로그 검색 (검색 결과 선택 시 <em class="srch"> 글리치 주의)
    if not info["attached"]:
        searched = _search_and_pick_blog_item(
            page,
            title=title,
            log_no=log_no,
            query_override=opts.get("blog_search_query"),
        )
        if searched is not None:
            info["matched_text"] = searched[0]
            try:
                select_btn = _blog_card_select_button(searched[1])
                if select_btn is not None:
                    select_btn.click()
                    select_clicked = True
                    info["click_target"] = "selectBtn"
                else:
                    searched[1].click()
                    info["click_target"] = "title_fallback"
                page.wait_for_timeout(800)
                info["via"] = "blog_search"
                info["attached"] = True
                info["warnings"].append(
                    "BLOG_LINK_SEARCH_FALLBACK: '블로그 검색' 결과에서 선택했습니다. "
                    "선택 후 칩 제목에 <em class=\"srch\"> 같은 HTML 태그가 노출되는 UI 글리치가 있는지 확인하세요."
                )
            except Exception as exc:
                info["warnings"].append(f"BLOG_LINK_SEARCH_CLICK_FAILED: {exc}")
        else:
            info["warnings"].append("BLOG_LINK_SEARCH_NO_RESULT: '블로그 검색'에서도 매칭 항목을 찾지 못했습니다.")

    if info["attached"]:
        if not select_clicked:
            _confirm_modal_if_open(page)
            page.wait_for_timeout(600)
        # 3) 하드 게이트: 실제 첨부된 칩 텍스트를 다시 읽어 목표 제목과 일치하는지 검증
        try:
            section = _find_content_link_section(page)
            area_text = section.inner_text(timeout=1500) if section is not None else ""
        except Exception:
            area_text = ""
        info["chip_area_text"] = norm_text(area_text)
        ok, reason = evaluate_blog_chip_text(area_text, title or info.get("matched_text"))
        if ok:
            info["chip_verified"] = True
        else:
            info["attached"] = False
            info["chip_verified"] = False
            info["verify_error"] = reason
            if reason == "BLOG_LINK_HTML_GLITCH":
                info["html_glitch"] = True
                info["warnings"].append(
                    "BLOG_LINK_HTML_GLITCH: 첨부된 칩 제목에 HTML 태그 문자열(<em class=\"srch\"> 등)이 노출되고 있습니다. 첨부 실패로 처리합니다."
                )
            elif reason == "BLOG_LINK_CHIP_MISMATCH":
                info["warnings"].append(
                    "BLOG_LINK_CHIP_MISMATCH: 첨부 후 실제 칩 텍스트가 목표 제목과 일치하지 않아 첨부 실패로 처리했습니다."
                )
            else:
                info["warnings"].append(
                    "BLOG_LINK_TITLE_MISSING: blog_link_title·matched_text 가 없어 첨부 칩을 검증할 수 없습니다."
                )

    if screenshot_dir is not None:
        shot = screenshot_dir / f"clip{stamp}_blog_link.png"
        try:
            page.screenshot(path=str(shot), full_page=True)
            info["shot"] = str(shot)
        except Exception:
            pass
    return info


def _try_native_select(page: Any, value: str) -> bool:
    selects = page.locator("select")
    try:
        n = selects.count()
    except Exception:
        return False
    target = norm_text(value)
    for i in range(min(n, 20)):
        sel = selects.nth(i)
        try:
            if not sel.is_visible():
                continue
            options = sel.locator("option")
            labels = [norm_text(options.nth(j).inner_text()) for j in range(options.count())]
        except Exception:
            continue
        for label in labels:
            if norm_text(label) == target:
                try:
                    sel.select_option(label=label)
                    return True
                except Exception:
                    break
    return False


def _click_open_option(page: Any, value: str) -> bool:
    target = norm_text(value)
    candidates = [
        page.get_by_role("option", name=target, exact=True),
        page.get_by_role("option", name=target, exact=False),
        page.get_by_role("menuitemradio", name=target, exact=True),
        page.get_by_role("button", name=target, exact=True),
        page.get_by_text(target, exact=True),
    ]
    for cand in candidates:
        el = _visible_one(cand)
        if el is not None:
            try:
                el.click()
                return True
            except Exception:
                continue
    return False


def _category_triggers(page: Any) -> list[Any]:
    triggers: list[Any] = []
    label = _first_visible(
        page,
        [page.get_by_text("카테고리", exact=True), page.get_by_text("카테고리", exact=False)],
    )
    if label is not None:
        node = label
        for _ in range(4):
            try:
                node = node.locator("xpath=..")
            except Exception:
                break
            for sel in (
                "[role='combobox']",
                "button[aria-haspopup]",
                "button[aria-expanded]",
                "[class*='select'] > button",
                "button",
            ):
                cand = node.locator(sel)
                try:
                    cnt = cand.count()
                except Exception:
                    continue
                for i in range(min(cnt, 10)):
                    el = cand.nth(i)
                    try:
                        if el.is_visible():
                            triggers.append(el)
                    except Exception:
                        continue
            if triggers:
                break
    combos = page.locator("[role='combobox']")
    try:
        for i in range(min(combos.count(), 15)):
            el = combos.nth(i)
            if el.is_visible():
                triggers.append(el)
    except Exception:
        pass
    return triggers


def _select_category_by_level(page: Any, value: str, level: int) -> bool:
    """실측 UI(2026-12-28): '[1차|2차] 카테고리' 버튼 클릭 → 펼쳐진 옵션(li > button.dropdownOption) 클릭.

    2차 카테고리는 1차 선택 후에만 활성화되고, 옵션은 role=button 이라
    기존 제네릭 탐색(첫 트리거 재클릭·option role)으로는 선택되지 않는다.
    """
    target = norm_text(value)
    if not target:
        return False
    part = "Primary" if level == 1 else "Secondary"
    btn = _first_visible(
        page,
        [
            page.locator(f"button[class*='dropdown{part}']"),
            page.get_by_role("button", name=re.compile(rf"^{level}차 카테고리")),
            page.get_by_text(f"{level}차 카테고리", exact=True),
        ],
    )
    if btn is None:
        return False
    try:
        if btn.is_disabled():
            return False
    except Exception:
        pass
    try:
        btn.scroll_into_view_if_needed()
        btn.click()
    except Exception:
        return False
    page.wait_for_timeout(500)
    option = None
    try:
        opts = page.locator("button[class*='dropdownOption']")
        for i in range(min(opts.count(), 60)):
            el = opts.nth(i)
            try:
                if el.is_visible() and norm_text(el.inner_text(timeout=1000)) == target:
                    option = el
                    break
            except Exception:
                continue
    except Exception:
        option = None
    if option is None:
        option = _first_visible(
            page,
            [
                page.get_by_role("button", name=target, exact=True),
                page.get_by_text(target, exact=True),
            ],
        )
    if option is None:
        try:
            page.keyboard.press("Escape")
        except Exception:
            pass
        return False
    try:
        option.click()
        page.wait_for_timeout(600)
        return True
    except Exception:
        return False


def select_category(page: Any, value: str, level: int | None = None) -> tuple[bool, str]:
    """카테고리 값 선택. 레벨 버튼(실측 UI) 우선, 네이티브 <select>, 커스텀 드롭다운 fallback."""
    value = norm_text(value)
    if not value:
        return False, "empty"
    if _try_native_select(page, value):
        return True, "native_select"
    if level in (1, 2) and _select_category_by_level(page, value, level):
        return True, "level_dropdown"
    for trigger in _category_triggers(page):
        try:
            trigger.scroll_into_view_if_needed()
            trigger.click()
            page.wait_for_timeout(500)
        except Exception:
            continue
        if _click_open_option(page, value):
            page.wait_for_timeout(700)
            return True, "custom_dropdown"
        try:
            page.keyboard.press("Escape")
            page.wait_for_timeout(200)
        except Exception:
            pass
    return False, "not_found"


def wait_for_encoding_complete(page: Any, timeout_ms: int = 300000) -> bool:
    """첨부한 동영상 인코딩 진행 표시('인코딩 중'/'인코딩 진행')가 사라질 때까지 기다린다."""
    deadline = time.time() + timeout_ms / 1000
    busy_re = re.compile(r"인코딩\s*(중|진행)")
    while time.time() < deadline:
        busy = False
        try:
            loc = page.get_by_text(busy_re)
            n = loc.count()
            for i in range(min(n, 5)):
                try:
                    if loc.nth(i).is_visible():
                        busy = True
                        break
                except Exception:
                    continue
        except Exception:
            busy = False
        if not busy:
            return True
        page.wait_for_timeout(2000)
    return False


def cover_selection_pending(page: Any) -> bool:
    """'커버 선택' 컨트롤이 미선택 상태로 보이면 True (휴리스틱: 선택되면 썸네일로 대체됨)."""
    loc = page.get_by_text("커버 선택", exact=True)
    try:
        n = loc.count()
    except Exception:
        return False
    for i in range(min(n, 5)):
        try:
            if loc.nth(i).is_visible():
                return True
        except Exception:
            continue
    return False


def _click_button(page: Any, name: str) -> bool:
    btn = _first_visible(
        page,
        [
            page.get_by_role("button", name=name, exact=True),
            page.get_by_role("button", name=name, exact=False),
        ],
    )
    if btn is None:
        return False
    try:
        btn.scroll_into_view_if_needed()
        btn.click()
        return True
    except Exception:
        return False


def _confirm_after_submit(page: Any) -> bool:
    page.wait_for_timeout(1200)
    dialog = _visible_dialog(page)
    if dialog is None:
        return False
    for name in ("확인", "등록", "예"):
        btn = _visible_one(dialog.get_by_role("button", name=name, exact=True))
        if btn is not None:
            try:
                btn.click()
                return True
            except Exception:
                continue
    return False


def _wait_publish_outcome(page: Any, timeout_ms: int = 20000) -> tuple[bool, str | None]:
    """등록 클릭 후 /web/draft/ 밖으로 이동하면 성공. 아니면 화면의 검증 문구 수집."""
    deadline = time.time() + timeout_ms / 1000
    while time.time() < deadline:
        if not DRAFT_URL_PATTERN.search(page.url):
            return True, None
        page.wait_for_timeout(500)
    messages: list[str] = []
    for pattern in (
        r"필수",
        r"선택해\s*주세요",
        r"선택해\s*주십시오",
        r"입력해\s*주세요",
        r"등록할\s*수\s*없",
        r"체크해\s*주세요",
    ):
        loc = page.get_by_text(re.compile(pattern))
        try:
            n = loc.count()
        except Exception:
            continue
        for i in range(min(n, 5)):
            try:
                el = loc.nth(i)
                if el.is_visible():
                    txt = norm_text(el.inner_text(timeout=800))
                    if txt and len(txt) <= 120 and txt not in messages:
                        messages.append(txt)
            except Exception:
                continue
    return False, "; ".join(messages[:5]) or None


# ---------------------------------------------------------------------------
# 업로드 본체
# ---------------------------------------------------------------------------

def do_upload(
    *,
    video_path: Path,
    meta_path: Path,
    state_path: Path,
    history_path: Path,
    screenshot_dir: Path,
    expected_seal: str | None,
    strict_60fps: bool,
    mode: str,  # "dry_run" | "draft" | "publish"
    allow_duplicate: bool,
    headless: bool,
) -> int:
    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    gate = run_gate(
        video_path=video_path,
        meta=meta,
        expected_seal=expected_seal or meta.get("seal_sha256"),
        strict_60fps=strict_60fps,
    )
    if not gate["passed"]:
        print(json.dumps({"status": "blocked_by_gate", "gate": gate}, ensure_ascii=False, indent=2))
        return 1

    video_sha = gate["video_sha256"]
    if not allow_duplicate and video_sha in load_uploaded_hashes(history_path):
        print(json.dumps({"status": "blocked_duplicate", "video_sha256": video_sha}, ensure_ascii=False, indent=2))
        return 1

    if not state_path.exists():
        print(f"로그인 세션 파일이 없습니다: {state_path}\n먼저 --login으로 세션을 저장하세요.", file=sys.stderr)
        return 2

    title = str(meta.get("title", "")).strip()
    description = str(meta.get("description", "")).strip()
    tags = [str(t).strip().lstrip("#") for t in meta.get("hashtags", []) if str(t).strip()]
    full_caption = build_caption(description, tags)
    if len(full_caption) > DESCRIPTION_MAX_LEN:
        print(
            json.dumps(
                {
                    "status": "description_too_long",
                    "length": len(full_caption),
                    "max": DESCRIPTION_MAX_LEN,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 1

    opts = extract_meta_options(meta)
    warnings: list[str] = []

    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("Playwright가 설치되어 있지 않습니다: pip install playwright && playwright install chromium", file=sys.stderr)
        return 2

    screenshot_dir.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S")
    shot_path = screenshot_dir / f"clip_{stamp}.png"

    with sync_playwright() as p:
        browser = p.chromium.launch(headless=headless)
        context = browser.new_context(
            storage_state=str(state_path),
            viewport={"width": 1280, "height": 900},
        )
        page = context.new_page()
        page.set_default_timeout(WAIT_TIMEOUT_MS)

        try:
            page.goto(CLIP_URL, wait_until="domcontentloaded", timeout=60000)
            try:
                page.wait_for_load_state("networkidle", timeout=15000)
            except Exception:
                pass

            # 세션 만료 시 즉시 중단
            if "nid.naver.com" in page.url:
                page.screenshot(path=str(shot_path))
                browser.close()
                print(json.dumps({"status": "login_required", "url": page.url, "screenshot": str(shot_path)}, ensure_ascii=False, indent=2))
                return 3

            # 1) 대시보드 → 업로드 → 동영상 업로드 → /web/upload
            page = open_upload_page(page)

            # 2) 파일 첨부 → /web/draft/<id> 편집 화면 자동 이동
            attach_video_file(page, video_path)
            wait_for_draft_editor(page)
            draft_url = page.url

            # 3) 설명란(설명 * , 최대 3,000자)에 설명 + #해시태그 입력 (제목 칸 없음)
            fill_description(page, full_caption)

            # 4) 선택: 콘텐츠 링크 > 블로그
            blog_info: dict[str, Any] = {"requested": False, "attached": False, "warnings": []}
            if opts["blog_requested"]:
                blog_info = attach_blog_link(page, opts, screenshot_dir=screenshot_dir, stamp=f"_{stamp}")
                warnings.extend(blog_info.get("warnings", []))
                if blog_info.get("attached"):
                    warnings.append(f"BLOG_LINK_ATTACHED: via={blog_info.get('via')} matched={blog_info.get('matched_text')}")

            # 5) 선택: 카테고리 1·2차
            cat_result = {"category_1": None, "category_2": None, "warnings": []}
            for key, level in (("category_1", 1), ("category_2", 2)):
                value = opts.get(key)
                if not value:
                    cat_result["warnings"].append(f"CATEGORY_{level}_NOT_SET: meta.{key} 미지정(필수 항목).")
                    continue
                ok, how = select_category(page, value, level=level)
                if ok:
                    cat_result[key] = {"value": value, "via": how}
                else:
                    cat_result["warnings"].append(f"CATEGORY_{level}_SELECT_FAILED: '{value}' 선택 실패({how}).")
                page.wait_for_timeout(400)
            warnings.extend(cat_result["warnings"])

            # 5-1) 업로드한 동영상 인코딩 완료 대기 (진행 표시가 남아 있으면 등록·스크린샷 전에 기다린다)
            if not wait_for_encoding_complete(page):
                warnings.append("ENCODING_WAIT_TIMEOUT: 인코딩 진행 표시가 300초 안에 사라지지 않았습니다.")

            page.wait_for_timeout(1200)
            page.screenshot(path=str(shot_path), full_page=True)

            result_status = "dry_run_ready"
            published_url = None
            exit_code = 0
            extra: dict[str, Any] = {}

            # 하드 게이트: 블로그 링크를 요청했는데 첨부·칩 제목 검증에 실패하면 드라이런도 성공 아님(exit 6)
            if mode == "dry_run" and opts["blog_requested"] and not blog_info.get("attached"):
                result_status = "dry_run_blocked_blog_link"
                extra["blog_link_verify_error"] = blog_info.get("verify_error")
                exit_code = 6

            if mode == "draft":
                if not _click_button(page, "임시저장"):
                    extra["error"] = "'임시저장' 버튼을 찾지 못했습니다."
                    result_status = "draft_button_not_found"
                    exit_code = 4
                else:
                    page.wait_for_timeout(2500)
                    page.screenshot(path=str(shot_path), full_page=True)
                    draft_url = page.url
                    result_status = "draft_saved"

            elif mode == "publish":
                # 필수 항목(설명·커버 선택·카테고리 1·2차) + 요청한 블로그 링크 확인 후에만 등록 클릭
                missing: list[str] = []
                if not full_caption.strip():
                    missing.append("설명")
                if not cat_result["category_1"] or not cat_result["category_2"]:
                    missing.append("카테고리(1·2차)")
                if cover_selection_pending(page):
                    missing.append("커버 선택")
                if opts["blog_requested"] and not blog_info.get("attached"):
                    missing.append("콘텐츠 링크(블로그)")
                if missing:
                    warnings.append(
                        "PUBLISH_BLOCKED_MISSING_REQUIRED: 필수 항목 미설정(" + ", ".join(missing) + ") — 등록을 클릭하지 않고 중단했습니다."
                    )
                    result_status = "publish_blocked_missing_required"
                    extra["missing_required"] = missing
                    exit_code = 6
                elif not _click_button(page, "등록"):
                    extra["error"] = "'등록' 버튼을 찾지 못했습니다."
                    result_status = "publish_button_not_found"
                    exit_code = 4
                else:
                    _confirm_after_submit(page)
                    ok, message = _wait_publish_outcome(page)
                    page.screenshot(path=str(shot_path), full_page=True)
                    if ok:
                        result_status = "published"
                        published_url = page.url
                    else:
                        result_status = "publish_incomplete"
                        extra["validation_message"] = message
                        warnings.append(
                            "PUBLISH_INCOMPLETE: '등록' 클릭 후에도 /web/draft/ 화면에 머물러 있습니다"
                            + (f" — 화면 문구: {message}" if message else "")
                        )
                        exit_code = 4

            browser.close()
        except Exception as exc:  # 셀렉터/타임아웃 실패도 구조화된 JSON 으로 보고
            try:
                err_url = page.url
            except Exception:
                err_url = None
            try:
                page.screenshot(path=str(shot_path), full_page=True)
            except Exception:
                pass
            browser.close()
            print(
                json.dumps(
                    {
                        "status": "ui_flow_error",
                        "mode": mode,
                        "url": err_url,
                        "error": str(exc),
                        "warnings": warnings,
                        "screenshot": str(shot_path),
                    },
                    ensure_ascii=False,
                    indent=2,
                )
            )
            return 1

    record = {
        "status": result_status,
        "mode": mode,
        "video_path": str(video_path.resolve()),
        "video_sha256": video_sha,
        "title": title,
        "description": description,
        "hashtags": tags,
        "draft_url": draft_url,
        "published_url": published_url,
        "blog_link": blog_info,
        "categories": cat_result,
        "warnings": warnings,
        "screenshot": str(shot_path),
        "timestamp": now_iso(),
        **extra,
    }
    append_history(history_path, record)
    print(json.dumps(record, ensure_ascii=False, indent=2))
    return exit_code


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Naver Clip Creator web uploader")
    parser.add_argument("--login", action="store_true", help="Open browser to save Naver login session")
    parser.add_argument("--video", help="Path to MP4 video file")
    parser.add_argument("--meta", help="Path to metadata JSON file")
    parser.add_argument("--seal-sha256", default=None, help="Expected canonical seal_sha256")
    parser.add_argument("--strict-60fps", action="store_true", help="Require 60fps strictly")
    parser.add_argument("--state", default=str(DEFAULT_STATE), help="Playwright storage_state JSON path")
    parser.add_argument("--history", default=str(DEFAULT_HISTORY), help="Upload history JSONL path")
    parser.add_argument("--shots", default="shots", help="Screenshot output directory")
    parser.add_argument("--publish", action="store_true", help="Actually publish (clicks 등록; default is dry-run)")
    parser.add_argument("--draft", action="store_true", help="Click 임시저장 to save a draft")
    parser.add_argument("--dry-run", action="store_true", help="Explicit dry-run (default; no 등록/임시저장 click)")
    parser.add_argument("--allow-duplicate", action="store_true", help="Allow re-uploading same SHA-256")
    parser.add_argument("--headless", action="store_true", help="Run browser headless")
    args = parser.parse_args(argv)

    if args.publish and args.draft:
        parser.error("--publish 와 --draft 는 함께 쓸 수 없습니다.")

    state_path = Path(args.state)
    if args.login:
        return do_login(state_path)

    if not args.video or not args.meta:
        parser.error("--video and --meta are required unless --login is used")

    if args.publish and not args.dry_run:
        mode = "publish"
    elif args.draft and not args.dry_run:
        mode = "draft"
    else:
        mode = "dry_run"

    return do_upload(
        video_path=Path(args.video),
        meta_path=Path(args.meta),
        state_path=state_path,
        history_path=Path(args.history),
        screenshot_dir=Path(args.shots),
        expected_seal=args.seal_sha256,
        strict_60fps=args.strict_60fps,
        mode=mode,
        allow_duplicate=args.allow_duplicate,
        headless=args.headless,
    )


if __name__ == "__main__":
    sys.exit(main())
