#!/usr/bin/env python3
"""Unit tests for naver_clip.clip_gate."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from clip_gate import run_gate, sha256_file, validate_metadata, validate_probe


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


if __name__ == "__main__":
    unittest.main()
