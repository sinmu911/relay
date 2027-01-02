#!/usr/bin/env python3
"""Naver Clip 자동 스케줄 러너 (일 5슬롯 · 슬롯당 최대 1편 · 일 최대 5편 · FIFO).

launchd `com.miclab.naver-clip-schedule` 이 하루 5슬롯(`08:27 · 11:27 · 13:27 · 16:27 · 19:27` KST)에
`run` 을 호출한다. 큐(`~/relay/naver_clip_queue.jsonl`)에 **명시적으로 등록된 항목만** 처리하며,
아래 필수 게이트를 모두 통과한 경우에만 `clip_uploader.py --publish` 를 호출한다.

게이트 (필수 · 유지)
  G1 seal: `miclab-yt-pipeline` PASS + seal_sha256 통과본만 출고.
     - 기대 영상 해시(entry.seal_sha256 또는 meta.seal_sha256) == 실제 파일 sha256
     - entry.seal_source(UPLOAD_READY_SEALED.json)가 있으면: PASS · kind=shorts ·
       video_sha256 == 실제 파일 sha256 · seal_sha256 존재 확인
     - clip_gate.run_gate(..., strict_60fps=True) errors 0
     - 길이 80.0~90.0s (쇼츠 정본과 동일 · 무재인코딩 재사용)
  G2 중복: upload_history.jsonl 의 published 해시 + 기발행 클립 3편 고정 가드(PUBLISHED_CLIP_GUARD)는
     절대 재발행하지 않는다.
  G3 블로그 링크: meta.blog_url 에서 logNo 추출 + blog_link_title 필수.
     logNo 신원 대조와 `<em class="srch">` 글리치 차단은 clip_uploader.attach_blog_link 가 하드 게이트로 수행한다.
  G4 통과본 0편인 날: 오류 없이 스킵(exit 0)하고 /work_log 에 하루 1줄 기록(중복 방지).
  G5 쿠키: `~/relay/naver_clip_state.json` 존재 + NID_AUT/NID_SES 만료 전(값은 절대 출력하지 않는다).

사용법
  python3 clip_queue_runner.py run [--check] [--no-worklog]
  python3 clip_queue_runner.py enqueue --video <mp4> --meta <meta.json>
                              [--seal-source <UPLOAD_READY_SEALED.json>] [--seal-sha256 <sha>]
  python3 clip_queue_runner.py status
  python3 clip_queue_runner.py note --title TEXT --detail TEXT [--ref TEXT]

종료 코드
  0  정상(발행 · 통과본 0편 스킵 · 일 상한 도달 · 이미 실행 중)
  3  쿠키/세션 문제(만료 · 파일 없음) — 업로드하지 않음
  4  업로더 실패(게이트 차단 · UI 오류 · 발행 미완) — 해당 항목 failed 로 표시
  1  사용법/설정 오류
"""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import clip_gate  # noqa: E402
import clip_uploader  # noqa: E402

KST = timezone(timedelta(hours=9))
HOME = Path.home()
DEFAULT_BASE = HOME / "relay"
DEFAULT_QUEUE = DEFAULT_BASE / "naver_clip_queue.jsonl"
DEFAULT_HISTORY = DEFAULT_BASE / "upload_history.jsonl"
DEFAULT_STATE = DEFAULT_BASE / "naver_clip_state.json"
DEFAULT_LOG_DIR = DEFAULT_BASE / "naver_clip_logs"
DEFAULT_SHOTS = DEFAULT_LOG_DIR / "shots"
DEFAULT_CREDS = HOME / ".pickle_office_credentials.json"

DAILY_MAX = 5
SLOT_TIMES = ("08:27", "11:27", "13:27", "16:27", "19:27")  # KST
COOKIE_ESSENTIAL = ("NID_AUT", "NID_SES")
COOKIE_WARN_DAYS = 3.0
DURATION_MIN_SEC = 80.0
DURATION_MAX_SEC = 90.0
PYTHON_BIN = "/usr/local/bin/python3"
UPLOADER_TIMEOUT_SEC = 900

WORK_LOG_PATH = "work_log"
WORK_LOG_SEAT = "macmorning"
WORK_LOG_AREA = "네이버클립"
SKIP_WORKLOG_TITLE = "네이버 클립 자동 스케줄 — 통과본 0편 스킵"
FAIL_WORKLOG_TITLE = "네이버 클립 자동 스케줄 — 발행 실패 확인 필요"
COOKIE_WORKLOG_TITLE = "네이버 클립 자동 스케줄 — 쿠키 만료·재로그인 필요"

# 기발행 클립 3편(2026-12-28 공개): 영상 sha256 -> 클립 seedMediaId. 절대 재발행 금지.
PUBLISHED_CLIP_GUARD = {
    "9e8ff4bbc4f0f6e59c369fc8806bb131cbb18afe996f2b851adc8cbd08540993": "AF1B1956D4025ABEDEB3C863D699B486A691",  # 광주 카페따므
    "8e8a014e221db43deed12be93f54b0d1b4cfc21ac0412db209c3d42658c15ddd": "E91046B647D2C8DFCB56587FAB1B6B31B380",  # 춘천 하마집
    "532f1b5e423d1c335817cd47c0a55f1da193cf48681a1fa8dec75f3d19749550": "A2FAD1863A65B2B69535140066EEA2CC453C",  # 전주 감자탕 경안점
}


# ---------------------------------------------------------------------------
# 시간·파일 헬퍼
# ---------------------------------------------------------------------------

def kst_now() -> datetime:
    return datetime.now(KST)


def kst_date_key(dt: datetime | None = None) -> str:
    return (dt or kst_now()).astimezone(KST).strftime("%Y-%m-%d")


def now_iso() -> str:
    return kst_now().isoformat(timespec="seconds")


def load_queue(path: Path) -> list[dict[str, Any]]:
    p = Path(path)
    if not p.is_file():
        return []
    out: list[dict[str, Any]] = []
    for line in p.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(row, dict):
            out.append(row)
    return out


def save_queue(path: Path, entries: list[dict[str, Any]]) -> None:
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_name(p.name + ".tmp")
    body = "\n".join(json.dumps(e, ensure_ascii=False) for e in entries)
    tmp.write_text(body + ("\n" if entries else ""), encoding="utf-8")
    os.replace(tmp, p)


def published_hashes(history_path: Path) -> set[str]:
    """upload_history.jsonl 에서 status=published 인 영상 sha256 집합."""
    return set(clip_uploader.load_uploaded_hashes(Path(history_path)))


def history_rows(history_path: Path) -> list[dict[str, Any]]:
    p = Path(history_path)
    if not p.is_file():
        return []
    rows: list[dict[str, Any]] = []
    for line in p.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(row, dict):
            rows.append(row)
    return rows


def _row_kst_date(row: dict[str, Any]) -> str | None:
    ts = row.get("timestamp") or row.get("published_at") or row.get("created_at")
    if not ts:
        return None
    try:
        dt = datetime.fromisoformat(str(ts).replace("Z", "+00:00"))
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(KST).strftime("%Y-%m-%d")


def published_today(history_path: Path, date_key: str) -> list[dict[str, Any]]:
    out = []
    for row in history_rows(history_path):
        if row.get("status") == "published" and row.get("mode") == "publish" and _row_kst_date(row) == date_key:
            out.append(row)
    return out


# ---------------------------------------------------------------------------
# G5 쿠키 점검 (만료일·존재만. 쿠키 값은 절대 반환·출력하지 않는다)
# ---------------------------------------------------------------------------

def check_cookie(state_path: Path, now: datetime | None = None) -> dict[str, Any]:
    now = now or kst_now()
    res: dict[str, Any] = {
        "ok": False,
        "exists": False,
        "cookie_count": 0,
        "essential": {},
        "session_expiry": None,
        "session_expiry_date": None,
        "days_left": None,
        "reasons": [],
        "warnings": [],
    }
    p = Path(state_path)
    if not p.is_file():
        res["reasons"].append("STATE_MISSING")
        return res
    res["exists"] = True
    res["file_mtime"] = datetime.fromtimestamp(p.stat().st_mtime, KST).isoformat(timespec="seconds")
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        res["reasons"].append("STATE_UNREADABLE")
        return res
    cookies = data.get("cookies") or []
    res["cookie_count"] = len(cookies)
    by_name = {c.get("name"): c for c in cookies if isinstance(c, dict)}
    min_exp: float | None = None
    missing: list[str] = []
    for name in COOKIE_ESSENTIAL:
        c = by_name.get(name)
        exp_raw = c.get("expires") if c else None
        try:
            exp = float(exp_raw) if exp_raw is not None else 0.0
        except (TypeError, ValueError):
            exp = 0.0
        if not c or exp <= 0:
            res["essential"][name] = {"present": bool(c), "expires": None}
            missing.append(name)
            continue
        iso = datetime.fromtimestamp(exp, KST).isoformat(timespec="seconds")
        res["essential"][name] = {"present": True, "expires": iso}
        min_exp = exp if min_exp is None else min(min_exp, exp)
    if missing:
        res["reasons"].append("COOKIE_MISSING:" + ",".join(missing))
    if min_exp is not None:
        dt = datetime.fromtimestamp(min_exp, KST)
        res["session_expiry"] = dt.isoformat(timespec="seconds")
        res["session_expiry_date"] = dt.strftime("%Y-%m-%d")
        days = (min_exp - now.timestamp()) / 86400.0
        res["days_left"] = round(days, 1)
        if days <= 0:
            res["reasons"].append("COOKIE_EXPIRED")
        elif days <= COOKIE_WARN_DAYS:
            res["warnings"].append("COOKIE_EXPIRES_SOON")
    res["ok"] = not res["reasons"]
    return res


# ---------------------------------------------------------------------------
# G1 seal · G2 중복 · G3 블로그 링크 · 길이
# ---------------------------------------------------------------------------

def meta_required_problems(meta: dict[str, Any]) -> list[str]:
    probs: list[str] = []
    if not str(meta.get("title", "")).strip():
        probs.append("META_TITLE_MISSING")
    if not str(meta.get("description", "")).strip():
        probs.append("META_DESCRIPTION_MISSING")
    tags = meta.get("hashtags")
    if not isinstance(tags, list) or not [t for t in tags if str(t).strip()]:
        probs.append("META_HASHTAGS_MISSING")
    if not str(meta.get("category_1", "")).strip():
        probs.append("META_CATEGORY_1_MISSING")
    if not str(meta.get("category_2", "")).strip():
        probs.append("META_CATEGORY_2_MISSING")
    return probs


def blog_meta_problem(meta: dict[str, Any]) -> str | None:
    url = str(meta.get("blog_url") or "").strip()
    title = str(meta.get("blog_link_title") or "").strip()
    if not url:
        return "BLOG_URL_MISSING"
    if not clip_uploader.extract_blog_log_no(url):
        return "BLOG_LOGNO_MISSING"
    if not title:
        return "BLOG_LINK_TITLE_MISSING"
    if clip_uploader.has_blog_html_glitch(title):
        return "BLOG_LINK_TITLE_GLITCH"
    return None


def verify_seal(
    entry: dict[str, Any], meta: dict[str, Any], actual_sha: str
) -> tuple[bool, str, str | None]:
    """seal_sha256 통과본인지 확인한다. 반환: (ok, reason, expected_video_sha)."""
    expected = str(entry.get("seal_sha256") or meta.get("seal_sha256") or "").strip().lower() or None
    src = str(entry.get("seal_source") or meta.get("seal_source") or "").strip()
    if src:
        sp = Path(src).expanduser()
        if not sp.is_file():
            return False, "SEAL_SOURCE_MISSING", expected
        try:
            j = json.loads(sp.read_text(encoding="utf-8"))
        except Exception:  # noqa: BLE001
            return False, "SEAL_SOURCE_UNREADABLE", expected
        passed = bool(j.get("pass")) or str(j.get("overall", "")).upper() == "PASS"
        if not passed:
            return False, "SEAL_SOURCE_NOT_PASS", expected
        if str(j.get("kind", "")).lower() != "shorts":
            return False, "SEAL_SOURCE_NOT_SHORTS", expected
        if not str(j.get("seal_sha256") or "").strip():
            return False, "SEAL_SOURCE_SHA_MISSING", expected
        src_sha = str(j.get("video_sha256") or "").strip().lower()
        if not src_sha:
            return False, "SEAL_SOURCE_VIDEO_SHA_MISSING", expected
        if src_sha != actual_sha:
            return False, "SEAL_SOURCE_VIDEO_SHA_MISMATCH", expected
        if expected and expected != src_sha:
            return False, "SEAL_CONFLICT_WITH_SOURCE", expected
        expected = src_sha
    if not expected:
        return False, "SEAL_SHA256_MISSING", None
    if expected != actual_sha:
        return False, "SEAL_MISMATCH", expected
    return True, "", expected


def evaluate_candidate(
    entry: dict[str, Any],
    *,
    history_hashes: set[str],
    probe_override: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """큐 항목 1개를 게이트로 판정한다(브라우저·업로드 없음)."""
    out: dict[str, Any] = {
        "queue_id": entry.get("queue_id"),
        "video_path": entry.get("video_path"),
        "meta_path": entry.get("meta_path"),
        "ok": False,
        "reasons": [],
        "warnings": [],
        "video_sha256": None,
        "seal_expected": None,
        "title": None,
        "blog_log_no": None,
        "gate": None,
    }
    vp = Path(str(entry.get("video_path") or "")).expanduser()
    mp = Path(str(entry.get("meta_path") or "")).expanduser()
    if not str(entry.get("video_path") or "").strip() or not vp.is_file():
        out["reasons"].append("VIDEO_NOT_FOUND")
        return out
    if not str(entry.get("meta_path") or "").strip() or not mp.is_file():
        out["reasons"].append("META_NOT_FOUND")
        return out
    try:
        meta = json.loads(mp.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        out["reasons"].append("META_UNREADABLE")
        return out
    if not isinstance(meta, dict):
        out["reasons"].append("META_UNREADABLE")
        return out
    out["title"] = str(meta.get("title", "")).strip() or None

    probs: list[str] = []
    probs.extend(meta_required_problems(meta))
    blog_prob = blog_meta_problem(meta)
    if blog_prob:
        probs.append(blog_prob)
    out["blog_log_no"] = clip_uploader.extract_blog_log_no(str(meta.get("blog_url") or ""))

    actual = clip_gate.sha256_file(vp)
    out["video_sha256"] = actual

    seal_ok, seal_why, expected = verify_seal(entry, meta, actual)
    out["seal_expected"] = expected
    if not seal_ok:
        probs.append(seal_why)

    if actual in history_hashes:
        probs.append("DUP_HISTORY_PUBLISHED")
    guard_id = PUBLISHED_CLIP_GUARD.get(actual)
    if guard_id:
        probs.append("DUP_PUBLISHED_CLIP_GUARD:" + guard_id)

    gate = clip_gate.run_gate(
        video_path=vp,
        meta=meta,
        expected_seal=expected,
        strict_60fps=True,
        probe_override=probe_override,
    )
    out["gate"] = {
        "passed": gate.get("passed"),
        "errors": gate.get("errors"),
        "warnings": gate.get("warnings"),
        "probe": gate.get("probe"),
    }
    if not gate.get("passed"):
        probs.append("GATE_FAILED")
    for w in gate.get("warnings") or []:
        if str(w).startswith("SEAL_NOT_PROVIDED"):
            probs.append("GATE_SEAL_NOT_PROVIDED")
    probe = gate.get("probe") or {}
    if probe:
        dur = float(probe.get("duration") or 0.0)
        if not (DURATION_MIN_SEC <= dur <= DURATION_MAX_SEC):
            probs.append(f"DURATION_NOT_CANONICAL:{dur}")
    out["warnings"] = list(gate.get("warnings") or [])

    out["reasons"] = probs
    out["ok"] = not probs
    return out


# ---------------------------------------------------------------------------
# 업로더 호출
# ---------------------------------------------------------------------------

def parse_uploader_output(stdout: str) -> dict[str, Any]:
    try:
        data = json.loads(stdout)
        return data if isinstance(data, dict) else {}
    except Exception:  # noqa: BLE001
        pass
    chunks = re.findall(r"\{.*\}", stdout or "", flags=re.S)
    for chunk in reversed(chunks):
        try:
            data = json.loads(chunk)
            if isinstance(data, dict):
                return data
        except Exception:  # noqa: BLE001
            continue
    return {}


def build_upload_cmd(
    *,
    video_path: Path,
    meta_path: Path,
    seal_sha256: str,
    state_path: Path,
    history_path: Path,
    shots_dir: Path,
    python_bin: str = PYTHON_BIN,
) -> list[str]:
    return [
        python_bin,
        str(HERE / "clip_uploader.py"),
        "--video", str(video_path),
        "--meta", str(meta_path),
        "--seal-sha256", seal_sha256,
        "--strict-60fps",
        "--state", str(state_path),
        "--history", str(history_path),
        "--shots", str(shots_dir),
        "--publish",
        "--headless",
    ]


def run_uploader(
    *,
    video_path: Path,
    meta_path: Path,
    seal_sha256: str,
    state_path: Path,
    history_path: Path,
    shots_dir: Path,
    python_bin: str = PYTHON_BIN,
    timeout: int = UPLOADER_TIMEOUT_SEC,
) -> dict[str, Any]:
    cmd = build_upload_cmd(
        video_path=video_path,
        meta_path=meta_path,
        seal_sha256=seal_sha256,
        state_path=state_path,
        history_path=history_path,
        shots_dir=shots_dir,
        python_bin=python_bin,
    )
    env = dict(os.environ)
    env.setdefault("PATH", "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin")
    try:
        cp = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
        rc, stdout, stderr = cp.returncode, cp.stdout or "", cp.stderr or ""
    except subprocess.TimeoutExpired:
        rc, stdout, stderr = 124, "", f"uploader timeout after {timeout}s"
    record = parse_uploader_output(stdout)
    return {
        "rc": rc,
        "status": record.get("status"),
        "record": record,
        "stdout_tail": stdout[-2000:],
        "stderr_tail": stderr[-2000:],
    }


# ---------------------------------------------------------------------------
# /work_log (Firebase RTDB) 기록 — 값은 출력하지 않는다
# ---------------------------------------------------------------------------

class WorkLogError(RuntimeError):
    def __init__(self, status: int = 0, what: str = "work_log"):
        super().__init__(f"{what} {status}".strip())
        self.status = status
        self.what = what


class WorkLogClient:
    def __init__(self, creds_path: Path = DEFAULT_CREDS, cache_path: Path | None = None, timeout: int = 20):
        self.creds_path = Path(creds_path)
        self.cache_path = Path(cache_path) if cache_path else (DEFAULT_LOG_DIR / ".rtdb_token_cache.json")
        self.timeout = timeout
        self._token = ""
        self._refresh_token = ""
        self._expires_at = 0.0
        self._load_cache()

    def _load_cache(self) -> None:
        try:
            c = json.loads(self.cache_path.read_text(encoding="utf-8"))
            self._token = c.get("idToken") or ""
            self._refresh_token = c.get("refreshToken") or ""
            self._expires_at = float(c.get("expires_at") or 0)
        except Exception:  # noqa: BLE001
            pass

    def _save_cache(self) -> None:
        try:
            self.cache_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.cache_path.with_name(self.cache_path.name + ".tmp")
            tmp.write_text(
                json.dumps({"idToken": self._token, "refreshToken": self._refresh_token, "expires_at": self._expires_at}),
                encoding="utf-8",
            )
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.cache_path)
        except Exception:  # noqa: BLE001
            pass

    def _creds(self) -> dict[str, str]:
        try:
            c = json.loads(self.creds_path.read_text(encoding="utf-8"))
            return {
                "apiKey": c["apiKey"],
                "databaseURL": str(c["databaseURL"]).rstrip("/"),
                "email": c["email"],
                "password": c["password"],
            }
        except Exception:  # noqa: BLE001
            raise WorkLogError(0, "credentials") from None

    def _http(self, url: str, method: str = "GET", body: bytes | None = None,
              headers: dict[str, str] | None = None) -> str:
        req = urllib.request.Request(
            url, data=body, method=method,
            headers={"Accept-Encoding": "identity", **(headers or {})},
        )
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return resp.read().decode("utf-8")
        except urllib.error.HTTPError as e:
            try:
                e.read()
            except Exception:  # noqa: BLE001
                pass
            raise WorkLogError(e.code, "rtdb") from None
        except Exception:  # noqa: BLE001
            raise WorkLogError(0, "network") from None

    def token(self, force: bool = False) -> str:
        if not force and self._token and self._expires_at > time.time() + 300:
            return self._token
        creds = self._creds()
        if self._refresh_token:
            try:
                data = urllib.parse.urlencode(
                    {"grant_type": "refresh_token", "refresh_token": self._refresh_token}
                ).encode()
                raw = self._http(
                    f"https://securetoken.googleapis.com/v1/token?key={creds['apiKey']}",
                    "POST", data, {"Content-Type": "application/x-www-form-urlencoded"},
                )
                j = json.loads(raw)
                self._token = j["id_token"]
                self._refresh_token = j.get("refresh_token", self._refresh_token)
                self._expires_at = time.time() + int(j.get("expires_in", 3600))
                self._save_cache()
                return self._token
            except Exception:  # noqa: BLE001
                pass
        body = json.dumps(
            {"email": creds["email"], "password": creds["password"], "returnSecureToken": True}
        ).encode()
        raw = self._http(
            f"https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key={creds['apiKey']}",
            "POST", body, {"Content-Type": "application/json"},
        )
        j = json.loads(raw)
        self._token = j["idToken"]
        self._refresh_token = j.get("refreshToken", "")
        self._expires_at = time.time() + int(j.get("expiresIn", 3600))
        self._save_cache()
        return self._token

    def _call(self, method: str, path: str, value: Any = None) -> Any:
        creds = self._creds()
        body = json.dumps(value, ensure_ascii=False).encode("utf-8") if value is not None else None
        for attempt in (0, 1):
            try:
                tok = self.token(force=attempt == 1)
                url = f"{creds['databaseURL']}/{path.strip('/')}.json?auth={urllib.parse.quote(tok, safe='')}"
                raw = self._http(url, method, body, {"Content-Type": "application/json"} if body is not None else None)
                return json.loads(raw) if raw.strip() else None
            except WorkLogError as e:
                if e.status == 401 and attempt == 0:
                    continue
                raise
        return None

    def get(self, path: str) -> Any:
        return self._call("GET", path)

    def put(self, path: str, value: Any) -> Any:
        return self._call("PUT", path, value)

    def append_item(self, date_key: str, item: dict[str, Any], *, dedupe_title: str | None = None) -> dict[str, Any]:
        """work_log/{date}/{seat} 배열 끝에 항목 1개를 추가한다(제목 같으면 중복 기록 안 함)."""
        path = f"{WORK_LOG_PATH}/{date_key}/{WORK_LOG_SEAT}"
        cur = self.get(path)
        if isinstance(cur, list):
            items = [x for x in cur if isinstance(x, dict)]
        elif isinstance(cur, dict):
            items = [x for x in cur.values() if isinstance(x, dict)]
        else:
            items = []
        if dedupe_title and any(str(x.get("title", "")) == dedupe_title for x in items):
            return {"added": False, "duplicate": True, "path": path, "total": len(items)}
        items.append(item)
        self.put(path, items)
        return {"added": True, "duplicate": False, "path": path, "total": len(items)}


def make_worklog_item(*, title: str, detail: str, ref: str, at: str | None = None) -> dict[str, Any]:
    return {
        "actor_id": WORK_LOG_SEAT,
        "area": WORK_LOG_AREA,
        "at": at or kst_now().strftime("%H:%M"),
        "title": title[:160],
        "detail": detail[:400],
        "ref": ref[:200],
    }


def safe_append_worklog(item: dict[str, Any], *, dedupe_title: str | None = None) -> dict[str, Any]:
    """RTDB 장애가 스케줄 실행을 막지 않도록 예외를 삼키고 상태만 반환한다."""
    try:
        client = WorkLogClient()
        date_key = kst_date_key()
        r = client.append_item(date_key, item, dedupe_title=dedupe_title)
        r["ok"] = True
        return r
    except WorkLogError as e:
        return {"ok": False, "error": f"WorkLogError({e.status},{e.what})"}
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": f"{type(e).__name__}"}


# ---------------------------------------------------------------------------
# 실행(run)
# ---------------------------------------------------------------------------

def acquire_lock(lock_path: Path):
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    fh = open(lock_path, "w")
    try:
        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        fh.close()
        return None
    fh.write(str(os.getpid()))
    fh.flush()
    return fh


def append_run_log(log_dir: Path, date_key: str, result: dict[str, Any]) -> None:
    try:
        log_dir.mkdir(parents=True, exist_ok=True)
        with (log_dir / f"runner_{date_key.replace('-', '')}.jsonl").open("a", encoding="utf-8") as f:
            f.write(json.dumps(result, ensure_ascii=False) + "\n")
    except Exception:  # noqa: BLE001
        pass


def cmd_run(args: argparse.Namespace) -> int:
    now = kst_now()
    date_key = kst_date_key(now)
    queue_path = Path(args.queue).expanduser()
    history_path = Path(args.history).expanduser()
    state_path = Path(args.state).expanduser()
    log_dir = Path(args.log_dir).expanduser()
    shots_dir = Path(args.shots).expanduser() if args.shots else (log_dir / "shots")

    mode = "check" if args.check else "publish"
    result: dict[str, Any] = {
        "runner": "naver_clip_queue_runner",
        "mode": mode,
        "slot": args.slot,
        "started_at": now.isoformat(timespec="seconds"),
        "date": date_key,
        "queue_path": str(queue_path),
        "status": None,
    }

    lock = acquire_lock(log_dir / "runner.lock")
    if lock is None:
        result["status"] = "already_running"
        result["exit_code"] = 0
        print(json.dumps(result, ensure_ascii=False))
        return 0
    try:
        cookie = check_cookie(state_path, now)
        result["cookie"] = cookie
        if not cookie["ok"]:
            result["status"] = "cookie_invalid"
            result["exit_code"] = 3
            if not args.no_worklog:
                item = make_worklog_item(
                    title=COOKIE_WORKLOG_TITLE,
                    detail="쿠키 점검 실패(" + ",".join(cookie["reasons"]) + ") — 업로드 없이 중단. 재로그인(--login) 필요",
                    ref="naver_clip/clip_queue_runner.py · naver_clip_state.json",
                )
                result["work_log"] = safe_append_worklog(item, dedupe_title=COOKIE_WORKLOG_TITLE)
            append_run_log(log_dir, date_key, result)
            print(json.dumps(result, ensure_ascii=False))
            return 3

        hist = published_hashes(history_path)
        today_pub = published_today(history_path, date_key)
        result["published_today"] = len(today_pub)
        result["daily_max"] = DAILY_MAX

        if not args.check and len(today_pub) >= DAILY_MAX:
            result["status"] = "daily_cap_reached"
            result["exit_code"] = 0
            append_run_log(log_dir, date_key, result)
            print(json.dumps(result, ensure_ascii=False))
            return 0

        entries = load_queue(queue_path)
        queued = [e for e in entries if str(e.get("status") or "queued") == "queued"]
        queued.sort(key=lambda e: str(e.get("created_at") or ""))
        result["queue_total"] = len(queued)

        outcomes: list[dict[str, Any]] = []
        passed: list[tuple[dict[str, Any], dict[str, Any]]] = []
        changed = False
        for e in queued:
            ev = evaluate_candidate(e, history_hashes=hist)
            outcomes.append(
                {
                    "queue_id": e.get("queue_id"),
                    "ok": ev["ok"],
                    "reasons": ev["reasons"],
                    "video_sha256": ev["video_sha256"],
                    "title": ev["title"],
                }
            )
            if ev["ok"]:
                passed.append((e, ev))
                continue
            if not args.check:
                dup = any(r.startswith("DUP_") for r in ev["reasons"])
                e["status"] = "duplicate" if dup and all(r.startswith("DUP_") for r in ev["reasons"] if r) else "rejected"
                e["updated_at"] = now.isoformat(timespec="seconds")
                e["result"] = {"reasons": ev["reasons"], "video_sha256": ev["video_sha256"]}
                changed = True
        if changed:
            save_queue(queue_path, entries)
        result["candidates"] = outcomes
        result["pass_count"] = len(passed)

        if not passed:
            result["status"] = "skipped_no_pass"
            result["exit_code"] = 0
            if not args.no_worklog:
                detail = (
                    f"대기 큐 {len(queued)}편 · 게이트 통과 0편 · 업로드 없음(정상 스킵)"
                    f" · 쿠키 만료 {cookie.get('session_expiry_date')}"
                    + (" · 점검 실행(--check)" if args.check else "")
                )
                item = make_worklog_item(
                    title=SKIP_WORKLOG_TITLE,
                    detail=detail,
                    ref="naver_clip/clip_queue_runner.py" + (" --check" if args.check else " · slot " + str(args.slot)),
                    at=now.strftime("%H:%M"),
                )
                result["work_log"] = safe_append_worklog(item, dedupe_title=SKIP_WORKLOG_TITLE)
            append_run_log(log_dir, date_key, result)
            print(json.dumps(result, ensure_ascii=False))
            return 0

        chosen_entry, chosen_ev = passed[0]
        result["chosen"] = {
            "queue_id": chosen_entry.get("queue_id"),
            "title": chosen_ev.get("title"),
            "video_sha256": chosen_ev.get("video_sha256"),
            "blog_log_no": chosen_ev.get("blog_log_no"),
        }
        if args.check:
            result["status"] = "check_pass_ready"
            result["exit_code"] = 0
            append_run_log(log_dir, date_key, result)
            print(json.dumps(result, ensure_ascii=False))
            return 0

        up = run_uploader(
            video_path=Path(str(chosen_entry["video_path"])).expanduser(),
            meta_path=Path(str(chosen_entry["meta_path"])).expanduser(),
            seal_sha256=str(chosen_ev.get("seal_expected") or chosen_ev.get("video_sha256") or ""),
            state_path=state_path,
            history_path=history_path,
            shots_dir=shots_dir,
            python_bin=args.python_bin,
        )
        rec = up.get("record") or {}
        result["uploader"] = {
            "rc": up.get("rc"),
            "status": up.get("status"),
            "draft_url": rec.get("draft_url"),
            "published_url": rec.get("published_url"),
            "blog_link": rec.get("blog_link"),
            "warnings": rec.get("warnings"),
            "stderr_tail": up.get("stderr_tail") if up.get("rc") not in (0,) else "",
        }
        ok = up.get("rc") == 0 and rec.get("status") == "published"

        # 큐 상태 갱신
        entries = load_queue(queue_path)
        for e in entries:
            if e.get("queue_id") == chosen_entry.get("queue_id"):
                e["updated_at"] = now.isoformat(timespec="seconds")
                e["attempts"] = int(e.get("attempts") or 0) + 1
                e["result"] = {
                    "status": rec.get("status") or up.get("status"),
                    "rc": up.get("rc"),
                    "draft_url": rec.get("draft_url"),
                    "published_url": rec.get("published_url"),
                    "blog_link": rec.get("blog_link"),
                }
                e["status"] = "published" if ok else "failed"
                break
        save_queue(queue_path, entries)

        if ok:
            result["status"] = "published"
            result["exit_code"] = 0
            if not args.no_worklog:
                blog = rec.get("blog_link") or {}
                detail = (
                    f"gate PASS(--strict-60fps) · seal {str(chosen_ev.get('video_sha256'))[:12]}…"
                    f" · blog logNo {chosen_ev.get('blog_log_no')}"
                    f" · draft {rec.get('draft_url')}"
                )
                item = make_worklog_item(
                    title=f"네이버 클립 발행 — {chosen_ev.get('title')}",
                    detail=detail,
                    ref="naver_clip/clip_queue_runner.py · " + str(rec.get("published_url") or rec.get("draft_url") or ""),
                    at=now.strftime("%H:%M"),
                )
                result["work_log"] = safe_append_worklog(item)
            append_run_log(log_dir, date_key, result)
            print(json.dumps(result, ensure_ascii=False))
            return 0

        result["status"] = "upload_failed"
        result["exit_code"] = 4
        if not args.no_worklog:
            item = make_worklog_item(
                title=FAIL_WORKLOG_TITLE,
                detail=(
                    f"'{str(chosen_ev.get('title'))[:40]}' 업로더 rc={up.get('rc')} status={up.get('status')}"
                    f" · 원인 로그 {log_dir}/runner_{date_key.replace('-', '')}.jsonl"
                ),
                ref="naver_clip/clip_queue_runner.py · --check 로 재판정 필요",
                at=now.strftime("%H:%M"),
            )
            result["work_log"] = safe_append_worklog(item, dedupe_title=FAIL_WORKLOG_TITLE)
        append_run_log(log_dir, date_key, result)
        print(json.dumps(result, ensure_ascii=False))
        return 4
    finally:
        try:
            fcntl.flock(lock, fcntl.LOCK_UN)
            lock.close()
        except Exception:  # noqa: BLE001
            pass


# ---------------------------------------------------------------------------
# 보조 명령
# ---------------------------------------------------------------------------

def cmd_enqueue(args: argparse.Namespace) -> int:
    queue_path = Path(args.queue).expanduser()
    vp = Path(args.video).expanduser()
    mp = Path(args.meta).expanduser()
    if not vp.is_file():
        print(json.dumps({"ok": False, "error": f"VIDEO_NOT_FOUND: {vp}"}, ensure_ascii=False))
        return 1
    if not mp.is_file():
        print(json.dumps({"ok": False, "error": f"META_NOT_FOUND: {mp}"}, ensure_ascii=False))
        return 1
    try:
        meta = json.loads(mp.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        meta = {}
    sha = clip_gate.sha256_file(vp)
    entries = load_queue(queue_path)
    for e in entries:
        if str(e.get("video_sha256") or "").lower() == sha and str(e.get("status") or "queued") in ("queued", "published"):
            print(json.dumps({"ok": False, "error": "ALREADY_IN_QUEUE_OR_PUBLISHED", "video_sha256": sha, "status": e.get("status")}, ensure_ascii=False))
            return 1
    seal = str(args.seal_sha256 or meta.get("seal_sha256") or "").strip().lower() or None
    entry = {
        "queue_id": f"nc-{kst_now().strftime('%Y%m%d-%H%M%S')}-{sha[:8]}",
        "video_path": str(vp.resolve()),
        "meta_path": str(mp.resolve()),
        "seal_sha256": seal,
        "seal_source": str(Path(args.seal_source).expanduser().resolve()) if args.seal_source else None,
        "video_sha256": sha,
        "title": str(meta.get("title", "")).strip() or None,
        "created_at": now_iso(),
        "status": "queued",
        "attempts": 0,
    }
    entries.append(entry)
    save_queue(queue_path, entries)
    print(json.dumps({"ok": True, "entry": entry, "queue_total": len([e for e in entries if str(e.get('status') or 'queued') == 'queued'])}, ensure_ascii=False))
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    queue_path = Path(args.queue).expanduser()
    history_path = Path(args.history).expanduser()
    state_path = Path(args.state).expanduser()
    entries = load_queue(queue_path)
    counts: dict[str, int] = {}
    for e in entries:
        st = str(e.get("status") or "queued")
        counts[st] = counts.get(st, 0) + 1
    date_key = kst_date_key()
    out = {
        "queue_path": str(queue_path),
        "queue_exists": queue_path.is_file(),
        "queue_counts": counts,
        "queued": counts.get("queued", 0),
        "published_today": len(published_today(history_path, date_key)),
        "daily_max": DAILY_MAX,
        "slots": list(SLOT_TIMES),
        "cookie": check_cookie(state_path),
        "published_hashes": len(published_hashes(history_path)),
        "guard_clips": len(PUBLISHED_CLIP_GUARD),
    }
    print(json.dumps(out, ensure_ascii=False, indent=1))
    return 0


def cmd_note(args: argparse.Namespace) -> int:
    item = make_worklog_item(title=args.title, detail=args.detail, ref=args.ref or "naver_clip/clip_queue_runner.py")
    r = safe_append_worklog(item, dedupe_title=args.title if not args.allow_duplicate else None)
    print(json.dumps({"ok": r.get("ok", False), "result": r, "item": item}, ensure_ascii=False))
    return 0 if r.get("ok") else 1


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Naver Clip 자동 스케줄 러너")
    sub = p.add_subparsers(dest="cmd", required=True)

    def common(sp: argparse.ArgumentParser) -> None:
        sp.add_argument("--queue", default=str(DEFAULT_QUEUE))
        sp.add_argument("--history", default=str(DEFAULT_HISTORY))
        sp.add_argument("--state", default=str(DEFAULT_STATE))
        sp.add_argument("--log-dir", default=str(DEFAULT_LOG_DIR))

    r = sub.add_parser("run", help="슬롯 실행(기본 발행, --check 는 게이트 점검만)")
    common(r)
    r.add_argument("--check", action="store_true", help="브라우저/업로드 없이 게이트 판정만")
    r.add_argument("--no-worklog", action="store_true", help="/work_log 기록 생략(시험용)")
    r.add_argument("--slot", default="auto", help="슬롯 라벨(auto|수동)")
    r.add_argument("--shots", default=None, help="스크린샷 디렉터리(기본 log-dir/shots)")
    r.add_argument("--python-bin", default=PYTHON_BIN)
    r.set_defaults(func=cmd_run)

    e = sub.add_parser("enqueue", help="발행 대기 큐에 1편 등록")
    common(e)
    e.add_argument("--video", required=True)
    e.add_argument("--meta", required=True)
    e.add_argument("--seal-sha256", default=None)
    e.add_argument("--seal-source", default=None, help="miclab-yt-pipeline UPLOAD_READY_SEALED.json 경로")
    e.set_defaults(func=cmd_enqueue)

    s = sub.add_parser("status", help="큐·쿠키·오늘 발행 수")
    common(s)
    s.set_defaults(func=cmd_status)

    n = sub.add_parser("note", help="/work_log 에 1줄 기록")
    n.add_argument("--title", required=True)
    n.add_argument("--detail", required=True)
    n.add_argument("--ref", default="")
    n.add_argument("--allow-duplicate", action="store_true")
    n.set_defaults(func=cmd_note)
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    sys.exit(main())
