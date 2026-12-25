#!/usr/bin/env python3
"""Playwright uploader for Naver Clip Creator web (clipcreators.naver.com/web).

Naver Clip does not provide a public upload API, so this script drives the
creator web interface with a persisted Playwright storage state.

Safety guarantees:
  1. Re-validates the video and metadata via clip_gate.py before opening a browser.
  2. Refuses duplicate uploads by video SHA-256 unless --allow-duplicate is passed.
  3. Defaults to --dry-run (fills the form and saves a screenshot without publishing).
  4. Publishes only when --publish is explicitly specified.
"""

from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from clip_gate import run_gate, sha256_file

CLIP_URL = "https://clipcreators.naver.com/web"
DEFAULT_STATE = Path("naver_clip_state.json")
DEFAULT_HISTORY = Path("upload_history.jsonl")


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


def do_upload(
    *,
    video_path: Path,
    meta_path: Path,
    state_path: Path,
    history_path: Path,
    screenshot_dir: Path,
    expected_seal: str | None,
    strict_60fps: bool,
    publish: bool,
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

    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        print("Playwright가 설치되어 있지 않습니다: pip install playwright && playwright install chromium", file=sys.stderr)
        return 2

    title = str(meta.get("title", "")).strip()
    description = str(meta.get("description", "")).strip()
    tags = [str(t).strip().lstrip("#") for t in meta.get("hashtags", []) if str(t).strip()]
    full_caption = description
    if tags:
        tag_line = " ".join(f"#{t}" for t in tags)
        full_caption = f"{description}\n\n{tag_line}".strip()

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
        page.goto(CLIP_URL, wait_until="networkidle")

        # Fail fast if session expired
        if "nid.naver.com" in page.url:
            page.screenshot(path=str(shot_path))
            browser.close()
            print(json.dumps({"status": "login_required", "url": page.url, "screenshot": str(shot_path)}, ensure_ascii=False, indent=2))
            return 3

        # Open upload trigger if present, then attach MP4 file
        file_input = page.locator("input[type='file'][accept*='video'], input[type='file']").first
        if file_input.count() == 0:
            upload_btn = page.get_by_role("button", name="업로드").first
            if upload_btn.count() > 0:
                upload_btn.click()
                page.wait_for_timeout(1000)
        file_input.set_input_files(str(video_path.resolve()))
        page.wait_for_timeout(3000)

        # Fill title/caption (Naver Clip web UI selectors may evolve; keep fallbacks)
        title_box = page.locator("input[placeholder*='제목'], textarea[placeholder*='제목']").first
        if title_box.count() > 0:
            title_box.fill(title)

        desc_box = page.locator(
            "textarea[placeholder*='설명'], textarea[placeholder*='내용'], div[contenteditable='true']"
        ).first
        if desc_box.count() > 0:
            desc_box.fill(full_caption)

        page.wait_for_timeout(1500)
        page.screenshot(path=str(shot_path), full_page=True)

        result_status = "dry_run_ready"
        published_url = None

        if publish:
            pub_btn = page.get_by_role("button", name="발행").first
            if pub_btn.count() == 0:
                pub_btn = page.get_by_role("button", name="등록").first
            if pub_btn.count() == 0:
                browser.close()
                print(json.dumps({"status": "publish_button_not_found", "screenshot": str(shot_path)}, ensure_ascii=False, indent=2))
                return 4
            pub_btn.click()
            page.wait_for_timeout(5000)
            page.screenshot(path=str(shot_path), full_page=True)
            result_status = "published"
            published_url = page.url

        browser.close()

    record = {
        "status": result_status,
        "video_path": str(video_path.resolve()),
        "video_sha256": video_sha,
        "title": title,
        "hashtags": tags,
        "published_url": published_url,
        "screenshot": str(shot_path),
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }
    append_history(history_path, record)
    print(json.dumps(record, ensure_ascii=False, indent=2))
    return 0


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
    parser.add_argument("--publish", action="store_true", help="Actually publish (default is dry-run)")
    parser.add_argument("--dry-run", action="store_true", help="Explicit dry-run (default)")
    parser.add_argument("--allow-duplicate", action="store_true", help="Allow re-uploading same SHA-256")
    parser.add_argument("--headless", action="store_true", help="Run browser headless")
    args = parser.parse_args(argv)

    state_path = Path(args.state)
    if args.login:
        return do_login(state_path)

    if not args.video or not args.meta:
        parser.error("--video and --meta are required unless --login is used")

    return do_upload(
        video_path=Path(args.video),
        meta_path=Path(args.meta),
        state_path=state_path,
        history_path=Path(args.history),
        screenshot_dir=Path(args.shots),
        expected_seal=args.seal_sha256,
        strict_60fps=args.strict_60fps,
        publish=bool(args.publish and not args.dry_run),
        allow_duplicate=args.allow_duplicate,
        headless=args.headless,
    )


if __name__ == "__main__":
    sys.exit(main())
