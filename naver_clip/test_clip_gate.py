#!/usr/bin/env python3
"""Unit tests for naver_clip.clip_gate."""

from __future__ import annotations

import stat
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import clip_gate
import clip_uploader
from clip_gate import resolve_ffprobe, run_gate, sha256_file, validate_metadata, validate_probe


class ClipGateTests(unittest.TestCase):
    def _good_probe(self) -> dict:
        return {
            "codec": "h264",
            "width": 1080,
            "height": 1920,
            "fps": 60.0,
            "duration": 85.0,
            "size_bytes": 50_000_000,
        }

    def test_canonical_pass(self) -> None:
        errors, warnings = validate_probe(self._good_probe(), strict_60fps=True)
        self.assertEqual(errors, [])
        self.assertEqual(warnings, [])

    def test_landscape_fails(self) -> None:
        p = self._good_probe()
        p["width"], p["height"] = 1920, 1080
        errors, _ = validate_probe(p)
        self.assertTrue(any("ASPECT_RATIO_INVALID" in e for e in errors))

    def test_over_90s_fails(self) -> None:
        p = self._good_probe()
        p["duration"] = 95.0
        errors, _ = validate_probe(p)
        self.assertTrue(any("DURATION_INVALID" in e for e in errors))

    def test_hevc_codec_fails(self) -> None:
        p = self._good_probe()
        p["codec"] = "hevc"
        errors, _ = validate_probe(p)
        self.assertTrue(any("CODEC_INVALID" in e for e in errors))

    def test_30fps_warn_or_strict_fail(self) -> None:
        p = self._good_probe()
        p["fps"] = 30.0
        errors, warnings = validate_probe(p, strict_60fps=False)
        self.assertEqual(errors, [])
        self.assertTrue(any("FPS_NOT_60" in w for w in warnings))
        strict_errors, _ = validate_probe(p, strict_60fps=True)
        self.assertTrue(any("FPS_NOT_60" in e for e in strict_errors))

    def test_metadata_rules(self) -> None:
        err, _ = validate_metadata(
            {
                "title": "용인 닭칼국수*",
                "description": "영업시간은 전화로 확인하세요.",
                "hashtags": ["용인맛집", "용인맛집"],
            }
        )
        self.assertTrue(any("TITLE_ASTERISK_FORBIDDEN" in e for e in err))
        self.assertTrue(any("BLAME_SHIFT_TEXT" in e for e in err))
        self.assertTrue(any("HASHTAGS_DUPLICATE" in e for e in err))

    def test_seal_mismatch_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            v = Path(tmp) / "sample.mp4"
            v.write_bytes(b"fake-video-bytes")
            good_sha = sha256_file(v)
            res_bad = run_gate(
                video_path=v,
                meta={"title": "테스트 클립", "description": "오전 11시 오픈", "hashtags": ["여행"]},
                expected_seal="0" * 64,
                probe_override=self._good_probe(),
            )
            self.assertFalse(res_bad["passed"])
            self.assertTrue(any("SEAL_MISMATCH" in e for e in res_bad["errors"]))

            res_ok = run_gate(
                video_path=v,
                meta={"title": "테스트 클립", "description": "오전 11시 오픈", "hashtags": ["여행"]},
                expected_seal=good_sha,
                probe_override=self._good_probe(),
            )
            self.assertTrue(res_ok["passed"])


class FfprobeResolverTests(unittest.TestCase):
    def test_prefers_path_lookup(self) -> None:
        with mock.patch.object(clip_gate.shutil, "which", return_value="/usr/bin/ffprobe"):
            self.assertEqual(resolve_ffprobe(), "/usr/bin/ffprobe")

    def test_falls_back_to_homebrew_or_local_bin(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp) / "ffprobe"
            fake.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
            with mock.patch.object(clip_gate.shutil, "which", return_value=None), mock.patch.object(
                clip_gate, "FFPROBE_FALLBACK_PATHS", (str(fake),)
            ):
                self.assertEqual(resolve_ffprobe(), str(fake))

    def test_returns_plain_name_when_nothing_found(self) -> None:
        with mock.patch.object(clip_gate.shutil, "which", return_value=None), mock.patch.object(
            clip_gate, "FFPROBE_FALLBACK_PATHS", ("/nonexistent/ffprobe",)
        ):
            self.assertEqual(resolve_ffprobe(), "ffprobe")


class UploaderHelperTests(unittest.TestCase):
    def test_build_caption_appends_hashtags(self) -> None:
        caption = clip_uploader.build_caption("광주 카페 후기", ["광주카페", "카페따므"])
        self.assertEqual(caption, "광주 카페 후기\n\n#광주카페 #카페따므")
        self.assertEqual(clip_uploader.build_caption("설명만", []), "설명만")

    def test_extract_blog_log_no(self) -> None:
        self.assertEqual(
            clip_uploader.extract_blog_log_no("https://blog.naver.com/example_blog/224464186846"),
            "224464186846",
        )
        self.assertEqual(
            clip_uploader.extract_blog_log_no("https://blog.naver.com/PostView.naver?blogId=example_blog&logNo=224464186846"),
            "224464186846",
        )
        self.assertIsNone(clip_uploader.extract_blog_log_no("https://blog.naver.com/example_blog"))
        self.assertIsNone(clip_uploader.extract_blog_log_no(None))

    def test_blog_search_candidates_priority(self) -> None:
        cands = clip_uploader.blog_search_candidates(
            "광주 카페따므 후기, 로스터리 카페 핸드드립과 팥빙수 입간판", "카페따므"
        )
        self.assertEqual(cands[0], "카페따므")
        self.assertIn("광주 카페따므 후기, 로스터리 카페 핸드드립과 팥빙수 입간판", cands)
        self.assertEqual(len(cands), len(set(cands)))

    def test_extract_meta_options(self) -> None:
        opts = clip_uploader.extract_meta_options(
            {
                "title": "t",
                "blog_url": "https://blog.naver.com/example_blog/224464186846",
                "category_1": "여행",
                "category_2": " 국내여행 ",
            }
        )
        self.assertTrue(opts["blog_requested"])
        self.assertEqual(opts["blog_log_no"], "224464186846")
        self.assertEqual(opts["category_1"], "여행")
        self.assertEqual(opts["category_2"], "국내여행")

        empty = clip_uploader.extract_meta_options({"title": "t"})
        self.assertFalse(empty["blog_requested"])
        self.assertIsNone(empty["category_1"])

    def test_description_length_guard_exists(self) -> None:
        self.assertEqual(clip_uploader.DESCRIPTION_MAX_LEN, 3000)


class BlogChipGateTests(unittest.TestCase):
    TITLE = "광주 카페따므 후기, 로스터리 카페 핸드드립과 팥빙수 입간판"

    def test_accepts_matching_chip(self) -> None:
        area = "콘텐츠 링크 블로그 네이버TV 뉴스 " + self.TITLE + " 블로그"
        ok, reason = clip_uploader.evaluate_blog_chip_text(area, self.TITLE)
        self.assertTrue(ok)
        self.assertIsNone(reason)

    def test_rejects_wrong_chip(self) -> None:
        area = (
            "콘텐츠 링크 블로그 네이버TV 뉴스 "
            "도산공원 우모크 한우오마카세, 6접시 코스와 영업시간·발렛 주차 정리 블로그"
        )
        ok, reason = clip_uploader.evaluate_blog_chip_text(area, self.TITLE)
        self.assertFalse(ok)
        self.assertEqual(reason, "BLOG_LINK_CHIP_MISMATCH")

    def test_rejects_html_glitch(self) -> None:
        area = '콘텐츠 링크 블로그 <em class="srch">광주 카페따므</em> 후기'
        ok, reason = clip_uploader.evaluate_blog_chip_text(area, self.TITLE)
        self.assertFalse(ok)
        self.assertEqual(reason, "BLOG_LINK_HTML_GLITCH")

    def test_missing_title_cannot_verify(self) -> None:
        ok, reason = clip_uploader.evaluate_blog_chip_text("콘텐츠 링크 블로그", None)
        self.assertFalse(ok)
        self.assertEqual(reason, "BLOG_LINK_TITLE_MISSING")


class _ListLoc:
    """리스트 기반 최소 locator 페이크(count/nth/is_visible/inner_text)."""

    def __init__(self, items: list | None = None) -> None:
        self.items = list(items or [])

    def count(self) -> int:
        return len(self.items)

    def nth(self, i: int):
        return self.items[i]

    def is_visible(self) -> bool:
        return True

    def inner_text(self, timeout=None) -> str:
        return str(self.items[0].inner_text()) if self.items else ""


class _FakeEl:
    """카드 제목/선택 버튼 같은 단일 요소 페이크."""

    def __init__(self, cls: str = "", text: str = "") -> None:
        self.cls = cls
        self.text = text

    def get_attribute(self, name: str):
        return self.cls if name == "class" else None

    def inner_text(self, timeout=None) -> str:
        return self.text

    def is_visible(self) -> bool:
        return True

    def locator(self, sel: str) -> _ListLoc:
        return _ListLoc([])

    def get_by_role(self, role: str, name=None, exact: bool = False) -> _ListLoc:
        return _ListLoc([])


class _FakeBlogCard:
    """div.ContentLinkPopup_card__* 카드 페이크 (cardTitle/selectBtn 포함)."""

    def __init__(self, title: str, cls: str = "ContentLinkPopup_card__bqruL", has_select: bool = True) -> None:
        self.title = title
        self.cls = cls
        self.has_select = has_select
        self._title_el = _FakeEl(cls="ContentLinkPopup_cardTitle__Odubt", text=title)
        self._select_btn = _FakeEl(cls="ContentLinkPopup_selectBtn__9PMwz", text="선택")

    def get_attribute(self, name: str):
        return self.cls if name == "class" else None

    def inner_text(self, timeout=None) -> str:
        return f"{self.title} 2026.12.25 선택"

    def is_visible(self) -> bool:
        return True

    def locator(self, sel: str) -> _ListLoc:
        if "cardTitle" in sel:
            return _ListLoc([self._title_el])
        if "selectBtn" in sel:
            return _ListLoc([self._select_btn] if self.has_select else [])
        return _ListLoc([])

    def get_by_role(self, role: str, name=None, exact: bool = False) -> _ListLoc:
        if role == "button" and name == "선택" and self.has_select:
            return _ListLoc([self._select_btn])
        return _ListLoc([])


class BlogCardScopedMatchTests(unittest.TestCase):
    """2026-12-28 보완: 모달 카드 한정 매칭 + 잘린 검색 제목 + <em class="srch"> 글리치 차단."""

    GAMJA_FULL = "광주 경안동 전주 감자탕 해장국 경안점 방문 후기, 위치와 주차·영업시간 정리"
    GAMJA_TRUNC = "광주 경안동 전주 감자탕 해장국 경안점 방문 후기, 위치와 주차·영업시간... "
    WUMOK = "도산공원 우모크 한우오마카세, 6접시 코스와 영업시간·발렛 주차 정리"

    def test_card_title_matching_handles_search_truncation(self) -> None:
        self.assertTrue(clip_uploader.title_matches_card_title(self.GAMJA_FULL, self.GAMJA_FULL))
        self.assertTrue(clip_uploader.title_matches_card_title(self.GAMJA_TRUNC, self.GAMJA_FULL))
        self.assertFalse(clip_uploader.title_matches_card_title(self.WUMOK, self.GAMJA_FULL))
        # 너무 짧은 머리(20자 미만)는 잘린 제목으로 인정하지 않는다
        self.assertFalse(clip_uploader.title_matches_card_title("광주 경안동 전주...", self.GAMJA_FULL))
        self.assertFalse(clip_uploader.title_matches_card_title("", self.GAMJA_FULL))
        self.assertFalse(clip_uploader.title_matches_card_title(self.GAMJA_FULL, None))

    def test_html_glitch_detection(self) -> None:
        self.assertTrue(clip_uploader.has_blog_html_glitch('광주 경안동 <em class="srch">전주 감자탕</em> 해장국...'))
        self.assertTrue(clip_uploader.has_blog_html_glitch('광주 경안동 <em class="srch">감자탕</em> 해장국...'))
        self.assertFalse(clip_uploader.has_blog_html_glitch(self.GAMJA_TRUNC))
        self.assertFalse(clip_uploader.has_blog_html_glitch(None))

    def test_match_blog_item_only_searches_cards_inside_modal(self) -> None:
        seen_selectors: list[str] = []
        cards = [_FakeBlogCard(self.WUMOK), _FakeBlogCard(self.GAMJA_TRUNC)]

        class _Modal:
            def locator(self, sel: str):
                seen_selectors.append(sel)
                return _ListLoc(cards)

        got = clip_uploader._match_blog_item(_Modal(), title=self.GAMJA_FULL)
        self.assertIsNotNone(got)
        self.assertEqual(got[0], clip_uploader.norm_text(self.GAMJA_TRUNC))
        self.assertIs(got[1], cards[1])
        # 모달 안 카드 셀렉터만 사용한다(설명란·페이지 텍스트 탐색 없음)
        self.assertTrue(seen_selectors)
        self.assertTrue(all("ContentLinkPopup_card__" in s for s in seen_selectors))

    def test_match_blog_item_returns_none_when_card_absent(self) -> None:
        cards = [_FakeBlogCard(self.WUMOK)]

        class _Modal:
            def locator(self, sel: str):
                return _ListLoc(cards)

        self.assertIsNone(clip_uploader._match_blog_item(_Modal(), title=self.GAMJA_FULL))
        self.assertIsNone(clip_uploader._match_blog_item(None, title=self.GAMJA_FULL))

    def test_select_button_never_climbs_outside_card(self) -> None:
        btn = clip_uploader._blog_card_select_button(_FakeBlogCard(self.GAMJA_TRUNC))
        self.assertIsNotNone(btn)
        # 카드 클래스가 아닌 요소(예: 설명란 컨테이너·body)에서는 절대 버튼을 돌려주지 않는다
        impostor = _FakeBlogCard(self.GAMJA_TRUNC, cls="ClipDetailForm_description")
        self.assertIsNone(clip_uploader._blog_card_select_button(impostor))
        self.assertIsNone(clip_uploader._blog_card_select_button(None))

    def test_search_api_log_no_matches_truncated_card_title(self) -> None:
        items = [{"logNo": 224457400793, "title": self.GAMJA_TRUNC}]
        self.assertEqual(
            clip_uploader._search_api_log_no(items, clip_uploader.norm_text(self.GAMJA_TRUNC)),
            "224457400793",
        )
        self.assertIsNone(clip_uploader._search_api_log_no([{"logNo": 1, "title": "다른 글"}], self.GAMJA_TRUNC))
        self.assertIsNone(clip_uploader._search_api_log_no(None, self.GAMJA_TRUNC))

    def test_latest_search_api_items_picks_response_for_query(self) -> None:
        responses = [
            {"url": "https://x/editor-meta/blog/posts/search?query=%EA%B0%90%EC%9E%90%ED%83%95&page=1", "json": {"items": [{"logNo": 1}]}},
            {"url": "https://x/editor-meta/blog/posts/search?query=%EA%B4%91%EC%B0%BD%EC%A3%BC%EC%B0%A8%EC%9E%A5&page=1", "json": {"items": [{"logNo": 224457400793}]}},
        ]
        got = clip_uploader._latest_search_api_items(responses, "광창주차장")
        self.assertEqual(got[0]["logNo"], 224457400793)
        self.assertIsNone(clip_uploader._latest_search_api_items([], "광창주차장"))

    def test_accepts_truncated_search_chip(self) -> None:
        area = (
            "콘텐츠 링크 클립과 연관된 네이버의 콘텐츠를 첨부하는 기능입니다. 카테고리 중 하나만 선택 가능합니다. "
            "블로그 네이버TV 뉴스 광주 경안동 전주 감자탕 해장국 경안점 방문 후기, 위치와 주차·영업시간... 블로그"
        )
        ok, reason = clip_uploader.evaluate_blog_chip_text(area, self.GAMJA_FULL)
        self.assertTrue(ok, reason)
        self.assertIsNone(reason)

    def test_rejects_wrong_truncated_chip(self) -> None:
        area = (
            "콘텐츠 링크 블로그 네이버TV 뉴스 대전 앞산큰골집 둔산점 방문 후기, 위치와 영업시간·예약... 블로그"
        )
        ok, reason = clip_uploader.evaluate_blog_chip_text(area, self.GAMJA_FULL)
        self.assertFalse(ok)
        self.assertEqual(reason, "BLOG_LINK_CHIP_MISMATCH")

    def test_rejects_too_short_prefix_in_chip(self) -> None:
        area = "콘텐츠 링크 블로그 네이버TV 뉴스 광주 경안동 전주... 블로그"
        ok, reason = clip_uploader.evaluate_blog_chip_text(area, self.GAMJA_FULL)
        self.assertFalse(ok)
        self.assertEqual(reason, "BLOG_LINK_CHIP_MISMATCH")


class _FakeLoc:
    def __init__(self, page: "_FakePage", key: tuple) -> None:
        self.page = page
        self.key = key

    def count(self) -> int:
        return 1 if self.page.visible(self.key) else 0

    def nth(self, i: int) -> "_FakeLoc":
        return self

    def is_visible(self) -> bool:
        return self.page.visible(self.key)

    def click(self) -> None:
        self.page.click(self.key)


class _FakePage:
    """open_upload_page 하이드레이션 레이스 재현용 최소 페이지."""

    def __init__(self, hydration_ms: int) -> None:
        self.url = "https://clipcreators.naver.com/web"
        self.clock_ms = 0
        self.hydration_ms = hydration_ms
        self.menu_open = False
        self.upload_clicks = 0
        self.context = type("Ctx", (), {"pages": [self]})()

    def visible(self, key: tuple) -> bool:
        role, name = key
        if role == "button" and name == "업로드":
            return True
        if role == "menuitem" and name == "동영상 업로드":
            return self.menu_open
        return False

    def click(self, key: tuple) -> None:
        role, name = key
        if role == "button" and name == "업로드":
            self.upload_clicks += 1
            if self.clock_ms >= self.hydration_ms:  # 하이드레이션 전 클릭은 무시됨
                self.menu_open = True
        elif role == "menuitem" and name == "동영상 업로드":
            self.url = "https://clipcreators.naver.com/web/upload"
            self.menu_open = False

    def wait_for_timeout(self, ms: int) -> None:
        self.clock_ms += ms

    def locator(self, sel: str) -> _FakeLoc:
        return _FakeLoc(self, ("css", sel))

    def get_by_role(self, role: str, name: str | None = None, exact: bool = False) -> _FakeLoc:
        return _FakeLoc(self, (role, name))

    def get_by_text(self, text: str, exact: bool = False) -> _FakeLoc:
        return _FakeLoc(self, ("text", text))

    def wait_for_url(self, pattern, timeout=None) -> None:
        if not pattern.search(self.url):
            raise TimeoutError(self.url)


class OpenUploadPageRetryTests(unittest.TestCase):
    def test_retries_click_until_hydrated_menu_appears(self) -> None:
        page = _FakePage(hydration_ms=1000)
        out = clip_uploader.open_upload_page(page)
        self.assertIs(out, page)
        self.assertEqual(page.url, "https://clipcreators.naver.com/web/upload")
        self.assertGreaterEqual(page.upload_clicks, 2)

    def test_gives_up_after_poll_timeout(self) -> None:
        page = _FakePage(hydration_ms=10**9)
        with self.assertRaises(RuntimeError):
            clip_uploader.open_upload_page(page)
        self.assertGreaterEqual(page.clock_ms, 14000)
        self.assertLessEqual(page.clock_ms, 20000)


if __name__ == "__main__":
    unittest.main()
