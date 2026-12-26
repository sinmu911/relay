#!/usr/bin/env python3
"""Naver Clip hard-gate validator.

Checks video specs (9:16, H.264, 30-60fps, <=90s, <=8GB), SHA-256 seal integrity,
and metadata rules (title length, no '*', no blame-shifting phrases, hashtags).
Only videos that pass with exit code 0 should be passed to clip_uploader.py.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

MAX_DURATION_SEC = 90.0
CANONICAL_MIN_SEC = 80.0
CANONICAL_MAX_SEC = 90.0
MAX_BYTES = 8 * 1024 * 1024 * 1024  # 8 GiB
ALLOWED_CODECS = {"h264", "avc1"}
MIN_FPS = 30.0
MAX_FPS = 60.0
TARGET_RATIO = 9.0 / 16.0
RATIO_TOLERANCE = 0.02

# macOS(맥미니) 기본 PATH에 /opt/homebrew/bin 이 없어 ffprobe가 안 잡히는 경우 보완
FFPROBE_FALLBACK_PATHS = (
    "/opt/homebrew/bin/ffprobe",
    "/usr/local/bin/ffprobe",
)

BLAME_SHIFT_PATTERNS = [
    r"확인\s*하(?:세요|시기\s*바랍니다|길\s*바랍니다)",
    r"확인\s*해\s*보(?:세요|시기\s*바랍니다)",
    r"물어\s*보(?:세요|시기\s*바랍니다)",
    r"문의\s*하(?:세요|시기\s*바랍니다)",
    r"직접\s*확인",
]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_fps(raw: str | float | int | None) -> float:
    if raw is None:
        return 0.0
    if isinstance(raw, (int, float)):
        return float(raw)
    s = str(raw).strip()
    if "/" in s:
        num, den = s.split("/", 1)
        den_f = float(den)
        return float(num) / den_f if den_f else 0.0
    return float(s) if s else 0.0


def resolve_ffprobe() -> str:
    """PATH의 ffprobe를 우선 쓰고, 없으면 홈브루/로컬 설치 경로로 보완한다."""
    found = shutil.which("ffprobe")
    if found:
        return found
    for candidate in FFPROBE_FALLBACK_PATHS:
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return "ffprobe"


def probe_video(path: Path) -> dict[str, Any]:
    cmd = [
        resolve_ffprobe(),
        "-v",
        "error",
        "-show_entries",
        "stream=codec_type,codec_name,width,height,r_frame_rate,avg_frame_rate",
        "-show_entries",
        "format=duration,size",
        "-of",
        "json",
        str(path),
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, check=False)
    except FileNotFoundError as exc:
        raise RuntimeError(
            f"ffprobe not found (PATH 및 {', '.join(FFPROBE_FALLBACK_PATHS)} 확인 필요)"
        ) from exc
    if res.returncode != 0:
        raise RuntimeError(f"ffprobe failed: {res.stderr.strip() or res.stdout.strip()}")
    data = json.loads(res.stdout)
    video_stream = next(
        (s for s in data.get("streams", []) if s.get("codec_type") == "video"),
        None,
    )
    if not video_stream:
        raise RuntimeError("No video stream found in file")
    fmt = data.get("format", {})
    fps_val = parse_fps(video_stream.get("avg_frame_rate")) or parse_fps(
        video_stream.get("r_frame_rate")
    )
    return {
        "codec": str(video_stream.get("codec_name", "")).lower(),
        "width": int(video_stream.get("width", 0)),
        "height": int(video_stream.get("height", 0)),
        "fps": round(fps_val, 3),
        "duration": round(float(fmt.get("duration", 0.0)), 3),
        "size_bytes": int(fmt.get("size", path.stat().st_size)),
    }


def validate_metadata(meta: dict[str, Any]) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []

    title = str(meta.get("title", "")).strip()
    description = str(meta.get("description", "")).strip()
    tags_raw = meta.get("hashtags", [])

    if not title:
        errors.append("TITLE_MISSING: 제목이 비어 있습니다.")
    else:
        if len(title) > 60:
            errors.append(f"TITLE_TOO_LONG: 제목 길이 {len(title)}자 (최대 60자).")
        if "*" in title:
            errors.append("TITLE_ASTERISK_FORBIDDEN: 제목에 '*' 사용 금지.")

    combined = f"{title}\n{description}"
    for pat in BLAME_SHIFT_PATTERNS:
        m = re.search(pat, combined)
        if m:
            errors.append(
                f"BLAME_SHIFT_TEXT: 책임 전가 표현 감지 ('{m.group(0)}') — 확정 정보로 대체 필요."
            )

    if not isinstance(tags_raw, list):
        errors.append("HASHTAGS_INVALID: hashtags는 리스트여야 합니다.")
    else:
        norm_tags = [str(t).strip().lstrip("#") for t in tags_raw if str(t).strip()]
        if not norm_tags:
            warnings.append("HASHTAGS_EMPTY: 해시태그가 비어 있습니다 (1~15개 권장).")
        elif len(norm_tags) > 15:
            errors.append(f"HASHTAGS_TOO_MANY: 해시태그 {len(norm_tags)}개 (최대 15개).")
        if len(set(norm_tags)) != len(norm_tags):
            errors.append("HASHTAGS_DUPLICATE: 중복 해시태그가 있습니다.")

    return errors, warnings


def validate_probe(
    probe: dict[str, Any],
    *,
    strict_60fps: bool = False,
) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []

    codec = str(probe.get("codec", "")).lower()
    width = int(probe.get("width", 0))
    height = int(probe.get("height", 0))
    fps = float(probe.get("fps", 0.0))
    duration = float(probe.get("duration", 0.0))
    size_bytes = int(probe.get("size_bytes", 0))

    if codec not in ALLOWED_CODECS:
        errors.append(f"CODEC_INVALID: '{codec}' (H.264/avc1만 허용).")

    if width <= 0 or height <= 0:
        errors.append(f"RESOLUTION_INVALID: {width}x{height}.")
    else:
        ratio = width / height
        if abs(ratio - TARGET_RATIO) > RATIO_TOLERANCE:
            errors.append(
                f"ASPECT_RATIO_INVALID: {width}x{height} (ratio={ratio:.3f}, 9:16=0.5625 필요)."
            )
        elif (width, height) != (1080, 1920):
            warnings.append(f"RESOLUTION_NON_CANONICAL: {width}x{height} (정본 1080x1920 권장).")

    if fps < MIN_FPS or fps > MAX_FPS + 0.1:
        errors.append(f"FPS_INVALID: {fps}fps (30~60fps 범위 필요).")
    elif fps < 59.5:
        msg = f"FPS_NOT_60: {fps}fps (쇼츠 정본 60fps 권장)."
        if strict_60fps:
            errors.append(msg)
        else:
            warnings.append(msg)

    if duration <= 0 or duration > MAX_DURATION_SEC:
        errors.append(f"DURATION_INVALID: {duration}s (최대 {MAX_DURATION_SEC:.0f}초).")
    elif duration < CANONICAL_MIN_SEC:
        warnings.append(
            f"DURATION_BELOW_CANONICAL: {duration}s (쇼츠 정본 {CANONICAL_MIN_SEC:.0f}~{CANONICAL_MAX_SEC:.0f}초 권장)."
        )

    if size_bytes <= 0 or size_bytes > MAX_BYTES:
        errors.append(f"SIZE_INVALID: {size_bytes} bytes (최대 8GB).")

    return errors, warnings


def run_gate(
    *,
    video_path: Path,
    meta: dict[str, Any],
    expected_seal: str | None = None,
    strict_60fps: bool = False,
    probe_override: dict[str, Any] | None = None,
) -> dict[str, Any]:
    errors: list[str] = []
    warnings: list[str] = []

    if not video_path.exists() or not video_path.is_file():
        return {
            "passed": False,
            "errors": [f"VIDEO_NOT_FOUND: {video_path}"],
            "warnings": [],
            "video_path": str(video_path),
            "checked_at": datetime.now(timezone.utc).isoformat(),
        }

    actual_sha = sha256_file(video_path)
    if expected_seal:
        if expected_seal.strip().lower() != actual_sha.lower():
            errors.append(
                f"SEAL_MISMATCH: expected={expected_seal[:16]}... actual={actual_sha[:16]}..."
            )
    else:
        warnings.append("SEAL_NOT_PROVIDED: --seal-sha256 미지정 (운영 출고 시 정본 해시 대조 필수).")

    try:
        probe = probe_override if probe_override is not None else probe_video(video_path)
        p_err, p_warn = validate_probe(probe, strict_60fps=strict_60fps)
        errors.extend(p_err)
        warnings.extend(p_warn)
    except Exception as exc:
        probe = {}
        errors.append(f"PROBE_FAILED: {exc}")

    m_err, m_warn = validate_metadata(meta)
    errors.extend(m_err)
    warnings.extend(m_warn)

    return {
        "passed": len(errors) == 0,
        "errors": errors,
        "warnings": warnings,
        "video_path": str(video_path.resolve()),
        "video_sha256": actual_sha,
        "probe": probe,
        "metadata": {
            "title": str(meta.get("title", "")).strip(),
            "hashtags": [str(t).strip().lstrip("#") for t in meta.get("hashtags", []) if str(t).strip()]
            if isinstance(meta.get("hashtags"), list)
            else [],
        },
        "checked_at": datetime.now(timezone.utc).isoformat(),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Naver Clip hard-gate validator")
    parser.add_argument("--video", required=True, help="Path to MP4 video file")
    parser.add_argument("--meta", required=True, help="Path to metadata JSON file")
    parser.add_argument("--seal-sha256", default=None, help="Expected canonical seal_sha256")
    parser.add_argument("--strict-60fps", action="store_true", help="Fail if fps < 60")
    parser.add_argument("--out", default=None, help="Write gate result JSON path")
    args = parser.parse_args(argv)

    video_path = Path(args.video)
    meta_path = Path(args.meta)
    if not meta_path.exists():
        print(json.dumps({"passed": False, "errors": [f"META_NOT_FOUND: {meta_path}"]}, ensure_ascii=False, indent=2))
        return 1

    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    result = run_gate(
        video_path=video_path,
        meta=meta,
        expected_seal=args.seal_sha256 or meta.get("seal_sha256"),
        strict_60fps=args.strict_60fps,
    )

    out_text = json.dumps(result, ensure_ascii=False, indent=2)
    if args.out:
        Path(args.out).write_text(out_text + "\n", encoding="utf-8")
    print(out_text)
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
