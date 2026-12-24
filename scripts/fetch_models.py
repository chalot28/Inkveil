#!/usr/bin/env python3
"""
Downloads offline AI/speech models declared in assets/models/models_manifest.json.

Single source of truth:
  To add, remove, or rename a model, edit ONLY assets/models/models_manifest.json.
  CI/release workflows and developers both run this script without touching workflow YAML.

Usage:
  python3 scripts/fetch_models.py --platform linux --release-only
  python3 scripts/fetch_models.py --platform linux --dry-run
"""

import argparse
import hashlib
import json
import os
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST_PATH = ROOT / "assets" / "models" / "models_manifest.json"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().lower()


def download_file(url: str, dest: Path, expected_sha256: str = "") -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".part")
    print(f"[fetch_models] Downloading {dest.name} from {url} ...")
    req = urllib.request.Request(url, headers={"User-Agent": "Inkveil-Model-Fetcher/1.0"})
    with urllib.request.urlopen(req, timeout=300) as resp, tmp.open("wb") as out:
        total = int(resp.headers.get("Content-Length", "0") or 0)
        done = 0
        last_pct = -1
        while True:
            chunk = resp.read(1024 * 1024)
            if not chunk:
                break
            out.write(chunk)
            done += len(chunk)
            if total > 0:
                pct = int(done * 100 / total)
                if pct >= last_pct + 10:
                    last_pct = pct
                    print(f"  {pct}% ({done / 1048576:.1f} / {total / 1048576:.1f} MB)")
    if expected_sha256:
        actual = sha256_file(tmp)
        if actual != expected_sha256.lower():
            tmp.unlink(missing_ok=True)
            raise ValueError(
                f"SHA-256 mismatch for {dest.name}: expected {expected_sha256}, got {actual}"
            )
    tmp.replace(dest)
    print(f"[fetch_models] Saved {dest.relative_to(ROOT)} ({dest.stat().st_size / 1048576:.1f} MB)")


def main() -> int:
    parser = argparse.ArgumentParser(description="Fetch Inkveil models from manifest.")
    parser.add_argument("--platform", default="", help="Filter by platform (linux, windows, android)")
    parser.add_argument("--release-only", action="store_true", help="Only fetch models with bundleInRelease=true")
    parser.add_argument("--dry-run", action="store_true", help="Print actions without downloading")
    args = parser.parse_args()

    if not MANIFEST_PATH.is_file():
        print(f"[fetch_models] ERROR: Manifest not found: {MANIFEST_PATH}", file=sys.stderr)
        return 1

    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    models = data.get("models", [])
    platform_filter = args.platform.strip().lower()

    selected = []
    for m in models:
        platforms = [p.lower() for p in m.get("platforms", [])]
        if platform_filter and platforms and platform_filter not in platforms:
            continue
        if args.release_only and not m.get("bundleInRelease", False):
            continue
        selected.append(m)

    if not selected:
        print("[fetch_models] No matching models to fetch.")
        return 0

    for m in selected:
        target = ROOT / m["targetDir"] / m["fileName"]
        expected_sha = (m.get("sha256") or "").strip().lower()
        if target.is_file() and target.stat().st_size > 0:
            if not expected_sha or sha256_file(target) == expected_sha:
                print(f"[fetch_models] SKIP (already present): {target.relative_to(ROOT)}")
                continue
            print(f"[fetch_models] Re-downloading (checksum mismatch): {target.relative_to(ROOT)}")
        if args.dry_run:
            print(f"[fetch_models] DRY-RUN would download {m['url']} -> {target.relative_to(ROOT)}")
            continue
        download_file(m["url"], target, expected_sha)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
