#!/usr/bin/env python3
"""clip_queue_runner 단위 테스트 (네트워크·브라우저·RTDB 없음)."""

from __future__ import annotations

import hashlib
import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

import clip_queue_runner as qr

KST = timezone(timedelta(hours=9))


def _write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def _meta(**kw):
    base = {
        "title": "테스트 클립 제목",
        "description": "테스트 설명입니다.",
        "hashtags": ["테스트", "클립"],
        "category_1": "플레이스",
        "category_2": "맛집",
        "blog_url": "https://blog.naver.com/example_blog/224457400793",
        "blog_link_title": "테스트 블로그 글 제목",
    }
    base.update(kw)
    return base


class QueueFileTests(unittest.TestCase):
    def test_load_missing_returns_empty(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(qr.load_queue(Path(d) / "none.jsonl"), [])

    def test_save_and_load_roundtrip(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "q.jsonl"
            rows = [{"queue_id": "a", "status": "queued"}, {"queue_id": "b", "status": "published"}]
            qr.save_queue(p, rows)
            self.assertEqual(qr.load_queue(p), rows)


class HistoryTests(unittest.TestCase):
    def test_published_today_kst_boundary(self):
        with tempfile.TemporaryDirectory() as d:
            h = Path(d) / "history.jsonl"
            rows = [
                # 2026-12-27T16:30Z == 2026-12-28 01:30 KST -> 12-28
                {"status": "published", "mode": "publish", "video_sha256": "a", "timestamp": "2026-12-27T16:30:00+00:00"},
                # 2026-12-28T15:30Z == 2026-12-29 00:30 KST -> 12-29
                {"status": "published", "mode": "publish", "video_sha256": "b", "timestamp": "2026-12-28T15:30:00+00:00"},
                # dry_run 은 집계 제외
                {"status": "dry_run_ready", "mode": "dry_run", "video_sha256": "c", "timestamp": "2026-12-28T15:00:00+00:00"},
            ]
            h.write_text("\n".join(json.dumps(r) for r in rows) + "\n", encoding="utf-8")
            self.assertEqual([r["video_sha256"] for r in qr.published_today(h, "2026-12-28")], ["a"])
            self.assertEqual([r["video_sha256"] for r in qr.published_today(h, "2026-12-29")], ["b"])
            self.assertEqual(qr.published_hashes(h), {"a", "b"})


class CookieTests(unittest.TestCase):
    def _state(self, d: str, ses_exp: float, aut_exp: float | None = None) -> Path:
        aut_exp = ses_exp + 86400 if aut_exp is None else aut_exp
        data = {"cookies": [
            {"name": "NID_AUT", "domain": ".naver.com", "expires": aut_exp},
            {"name": "NID_SES", "domain": ".naver.com", "expires": ses_exp},
            {"name": "ETC", "domain": ".naver.com", "expires": 1},
        ], "origins": []}
        return _write(Path(d) / "state.json", json.dumps(data))

    def test_valid_far_future(self):
        with tempfile.TemporaryDirectory() as d:
            now = datetime(2027, 1, 2, 12, 0, tzinfo=KST)
            p = self._state(d, now.timestamp() + 23 * 86400)
            res = qr.check_cookie(p, now)
            self.assertTrue(res["ok"])
            self.assertEqual(res["days_left"], 23.0)
            self.assertEqual(res["session_expiry_date"], "2027-01-25")
            self.assertEqual(res["cookie_count"], 3)

    def test_expired(self):
        with tempfile.TemporaryDirectory() as d:
            now = datetime(2027, 1, 2, 12, 0, tzinfo=KST)
            p = self._state(d, now.timestamp() - 60, aut_exp=now.timestamp() + 86400)
            res = qr.check_cookie(p, now)
            self.assertFalse(res["ok"])
            self.assertIn("COOKIE_EXPIRED", res["reasons"])

    def test_expires_soon_warning(self):
        with tempfile.TemporaryDirectory() as d:
            now = datetime(2027, 1, 2, 12, 0, tzinfo=KST)
            p = self._state(d, now.timestamp() + 2 * 86400)
            res = qr.check_cookie(p, now)
            self.assertTrue(res["ok"])
            self.assertIn("COOKIE_EXPIRES_SOON", res["warnings"])

    def test_missing_and_no_cookie_values(self):
        with tempfile.TemporaryDirectory() as d:
            res = qr.check_cookie(Path(d) / "nope.json")
            self.assertFalse(res["ok"])
            self.assertIn("STATE_MISSING", res["reasons"])

    def test_missing_essential_cookie(self):
        with tempfile.TemporaryDirectory() as d:
            p = _write(Path(d) / "state.json", json.dumps({"cookies": [{"name": "NID_SES", "expires": 9999999999}]}))
            res = qr.check_cookie(p, datetime(2027, 1, 2, tzinfo=KST))
            self.assertFalse(res["ok"])
            self.assertTrue(any(r.startswith("COOKIE_MISSING:NID_AUT") for r in res["reasons"]))


class SealTests(unittest.TestCase):
    SHA = "a" * 64

    def test_entry_seal_match(self):
        ok, why, exp = qr.verify_seal({"seal_sha256": self.SHA}, {}, self.SHA)
        self.assertTrue(ok)
        self.assertEqual(exp, self.SHA)

    def test_meta_seal_match(self):
        ok, why, exp = qr.verify_seal({}, {"seal_sha256": self.SHA.upper()}, self.SHA)
        self.assertTrue(ok)

    def test_seal_mismatch(self):
        ok, why, _ = qr.verify_seal({"seal_sha256": "b" * 64}, {}, self.SHA)
        self.assertFalse(ok)
        self.assertEqual(why, "SEAL_MISMATCH")

    def test_seal_missing(self):
        ok, why, _ = qr.verify_seal({}, {}, self.SHA)
        self.assertFalse(ok)
        self.assertEqual(why, "SEAL_SHA256_MISSING")

    def test_seal_source_shorts_pass(self):
        with tempfile.TemporaryDirectory() as d:
            src = _write(Path(d) / "UPLOAD_READY_SEALED.json", json.dumps({
                "kind": "shorts", "overall": "PASS", "video_sha256": self.SHA, "seal_sha256": "c" * 64,
            }))
            ok, why, exp = qr.verify_seal({"seal_source": str(src)}, {}, self.SHA)
            self.assertTrue(ok)
            self.assertEqual(exp, self.SHA)

    def test_seal_source_longform_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            src = _write(Path(d) / "UPLOAD_READY_SEALED.json", json.dumps({
                "kind": "longform", "overall": "PASS", "video_sha256": self.SHA, "seal_sha256": "c" * 64,
            }))
            ok, why, _ = qr.verify_seal({"seal_source": str(src)}, {}, self.SHA)
            self.assertFalse(ok)
            self.assertEqual(why, "SEAL_SOURCE_NOT_SHORTS")

    def test_seal_source_not_pass(self):
        with tempfile.TemporaryDirectory() as d:
            src = _write(Path(d) / "UPLOAD_READY_SEALED.json", json.dumps({
                "kind": "shorts", "overall": "FAIL", "video_sha256": self.SHA, "seal_sha256": "c" * 64,
            }))
            ok, why, _ = qr.verify_seal({"seal_source": str(src)}, {}, self.SHA)
            self.assertFalse(ok)
            self.assertEqual(why, "SEAL_SOURCE_NOT_PASS")

    def test_seal_source_video_sha_mismatch(self):
        with tempfile.TemporaryDirectory() as d:
            src = _write(Path(d) / "UPLOAD_READY_SEALED.json", json.dumps({
                "kind": "shorts", "pass": True, "video_sha256": "d" * 64, "seal_sha256": "c" * 64,
            }))
            ok, why, _ = qr.verify_seal({"seal_source": str(src)}, {}, self.SHA)
            self.assertFalse(ok)
            self.assertEqual(why, "SEAL_SOURCE_VIDEO_SHA_MISMATCH")

    def test_seal_conflict_with_source(self):
        with tempfile.TemporaryDirectory() as d:
            src = _write(Path(d) / "UPLOAD_READY_SEALED.json", json.dumps({
                "kind": "shorts", "pass": True, "video_sha256": self.SHA, "seal_sha256": "c" * 64,
            }))
            ok, why, _ = qr.verify_seal({"seal_source": str(src), "seal_sha256": "e" * 64}, {}, self.SHA)
            self.assertFalse(ok)
            self.assertEqual(why, "SEAL_CONFLICT_WITH_SOURCE")


class BlogMetaTests(unittest.TestCase):
    def test_ok(self):
        self.assertIsNone(qr.blog_meta_problem(_meta()))

    def test_missing_url(self):
        self.assertEqual(qr.blog_meta_problem(_meta(blog_url="")), "BLOG_URL_MISSING")

    def test_missing_logno(self):
        self.assertEqual(qr.blog_meta_problem(_meta(blog_url="https://blog.naver.com/example_blog")), "BLOG_LOGNO_MISSING")

    def test_missing_title(self):
        self.assertEqual(qr.blog_meta_problem(_meta(blog_link_title="")), "BLOG_LINK_TITLE_MISSING")

    def test_glitch_title(self):
        self.assertEqual(
            qr.blog_meta_problem(_meta(blog_link_title='광주 <em class="srch">카페</em> 후기')),
            "BLOG_LINK_TITLE_GLITCH",
        )

    def test_meta_required_problems(self):
        probs = qr.meta_required_problems({"title": "", "description": "", "hashtags": [], "category_1": "", "category_2": ""})
        self.assertEqual(len(probs), 5)


class EvaluateCandidateTests(unittest.TestCase):
    def _fixture(self, d: str, *, meta: dict | None = None, entry_extra: dict | None = None):
        root = Path(d)
        video = root / "shorts.mp4"
        video.write_bytes(b"fake-video-bytes")
        sha = hashlib.sha256(video.read_bytes()).hexdigest()
        meta_obj = _meta(**{"seal_sha256": sha, **(meta or {})})
        meta_path = _write(root / "meta.json", json.dumps(meta_obj, ensure_ascii=False))
        entry = {"queue_id": "nc-test", "video_path": str(video), "meta_path": str(meta_path), "seal_sha256": sha}
        entry.update(entry_extra or {})
        probe = {"codec": "h264", "width": 1080, "height": 1920, "fps": 60.0, "duration": 83.0, "size_bytes": video.stat().st_size}
        return entry, probe, sha

    def test_pass(self):
        with tempfile.TemporaryDirectory() as d:
            entry, probe, sha = self._fixture(d)
            ev = qr.evaluate_candidate(entry, history_hashes=set(), probe_override=probe)
            self.assertTrue(ev["ok"], ev["reasons"])
            self.assertEqual(ev["video_sha256"], sha)
            self.assertEqual(ev["blog_log_no"], "224457400793")
            self.assertTrue(ev["gate"]["passed"])

    def test_duplicate_history_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            entry, probe, sha = self._fixture(d)
            ev = qr.evaluate_candidate(entry, history_hashes={sha}, probe_override=probe)
            self.assertFalse(ev["ok"])
            self.assertIn("DUP_HISTORY_PUBLISHED", ev["reasons"])

    def test_published_clip_guard_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            entry, probe, _ = self._fixture(d)
            ev = qr.evaluate_candidate(entry, history_hashes=set(), probe_override=probe)
            self.assertTrue(ev["ok"])
            # 가드 목록은 실제 기발행 3편 해시 — 임의 영상과 겹치지 않음을 확인
            self.assertNotIn(ev["video_sha256"], qr.PUBLISHED_CLIP_GUARD)
            self.assertEqual(len(qr.PUBLISHED_CLIP_GUARD), 3)

    def test_fps_strict_fail(self):
        with tempfile.TemporaryDirectory() as d:
            entry, probe, _ = self._fixture(d)
            probe["fps"] = 30.0
            ev = qr.evaluate_candidate(entry, history_hashes=set(), probe_override=probe)
            self.assertFalse(ev["ok"])
            self.assertIn("GATE_FAILED", ev["reasons"])

    def test_duration_out_of_canonical(self):
        with tempfile.TemporaryDirectory() as d:
            entry, probe, _ = self._fixture(d)
            probe["duration"] = 60.0
            ev = qr.evaluate_candidate(entry, history_hashes=set(), probe_override=probe)
            self.assertFalse(ev["ok"])
            self.assertTrue(any(r.startswith("DURATION_NOT_CANONICAL") for r in ev["reasons"]))

    def test_seal_mismatch_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            entry, probe, _ = self._fixture(d)
            entry["seal_sha256"] = "f" * 64
            ev = qr.evaluate_candidate(entry, history_hashes=set(), probe_override=probe)
            self.assertFalse(ev["ok"])
            self.assertIn("SEAL_MISMATCH", ev["reasons"])

    def test_missing_video(self):
        ev = qr.evaluate_candidate({"video_path": "/nonexistent/x.mp4", "meta_path": "/nonexistent/m.json"},
                                   history_hashes=set())
        self.assertEqual(ev["reasons"], ["VIDEO_NOT_FOUND"])


class UploaderCliTests(unittest.TestCase):
    def test_build_upload_cmd_has_hard_flags(self):
        cmd = qr.build_upload_cmd(
            video_path=Path("/tmp/a.mp4"), meta_path=Path("/tmp/m.json"), seal_sha256="a" * 64,
            state_path=Path("/tmp/s.json"), history_path=Path("/tmp/h.jsonl"), shots_dir=Path("/tmp/shots"),
        )
        joined = " ".join(cmd)
        for flag in ("--publish", "--strict-60fps", "--seal-sha256", "--headless", "clip_uploader.py"):
            self.assertIn(flag, joined)

    def test_parse_uploader_output_plain_and_noisy(self):
        self.assertEqual(qr.parse_uploader_output('{"status": "published", "rc": 0}'), {"status": "published", "rc": 0})
        noisy = 'log line\n{"status": "published"}\n'
        self.assertEqual(qr.parse_uploader_output(noisy), {"status": "published"})
        self.assertEqual(qr.parse_uploader_output("nope"), {})


class SlotTests(unittest.TestCase):
    def test_five_slots(self):
        self.assertEqual(len(qr.SLOT_TIMES), 5)
        self.assertEqual(qr.DAILY_MAX, 5)


if __name__ == "__main__":
    unittest.main()
