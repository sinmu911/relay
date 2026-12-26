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


if __name__ == "__main__":
    unittest.main()
