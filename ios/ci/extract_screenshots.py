#!/usr/bin/env python3
"""Extract screenshot attachments from an Xcode .xcresult bundle.

Staging copy: ~/workspace/inkstack-sources/ci/extract_screenshots.py
Destination in repo: ios/ci/extract_screenshots.py
Called by .github/workflows/ios-inkmic.yml after the simulator UI tests:

    python3 ios/ci/extract_screenshots.py <TestResults.xcresult> screenshots/

The Inkmic UI tests attach one XCTAttachment screenshot per screen
(01-home, 02-search, ...; lifetime .keepAlways), so the attachments in
the xcresult are the screenshot evidence for the build.

Strategies, tried in order until one yields images:
  1. `xcrun xcresulttool export attachments` (Xcode 16+), renaming each
     exported file to its suggestedHumanReadableName from manifest.json
     when present.
  2. Legacy JSON walk: `xcrun xcresulttool get --legacy --format json`,
     find attachment payload refs for image filenames, export each with
     `xcresulttool export --legacy --type file`.
  3. Direct walk of the bundle for image files (last resort).

Exit code: 0 if at least one image was extracted, 1 otherwise (missing
bundle or zero screenshots) so the CI log shows the failure plainly.
The workflow step is continue-on-error, so this never blocks the IPA.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

IMAGE_SUFFIXES = {".png", ".jpg", ".jpeg", ".heic"}


def sanitize(name: str) -> str:
    """Make an attachment name safe as a flat filename, keeping its suffix."""
    name = Path(name).name.strip() or "screenshot.png"
    if Path(name).suffix.lower() not in IMAGE_SUFFIXES:
        name += ".png"
    stem = re.sub(r"[^A-Za-z0-9._-]+", "_", Path(name).stem).strip("._")
    return f"{stem or 'screenshot'}{Path(name).suffix.lower()}"


def unique_dest(out_dir: Path, name: str) -> Path:
    dest = out_dir / sanitize(name)
    counter = 2
    while dest.exists():
        dest = out_dir / f"{dest.stem}_{counter}{dest.suffix}"
        counter += 1
    return dest


def copy_image(src: Path, out_dir: Path, wanted_name: str) -> Path:
    dest = unique_dest(out_dir, wanted_name)
    shutil.copy2(src, dest)
    return dest


def run(cmd: list[str]) -> subprocess.CompletedProcess:
    print("+", " ".join(cmd), flush=True)
    return subprocess.run(cmd, capture_output=True, text=True)


def via_export_attachments(xcresult: Path, out_dir: Path) -> list[Path]:
    """Xcode 16+: xcresulttool export attachments + manifest.json."""
    if shutil.which("xcrun") is None:
        return []
    with tempfile.TemporaryDirectory(prefix="xcresult-attachments-") as tmp:
        tmp_dir = Path(tmp)
        proc = run([
            "xcrun", "xcresulttool", "export", "attachments",
            "--path", str(xcresult),
            "--output-path", str(tmp_dir),
        ])
        if proc.returncode != 0:
            print(f"export attachments failed ({proc.returncode}): "
                  f"{proc.stderr.strip()[:500]}")
            return []

        copied: list[Path] = []
        handled: set[Path] = set()

        # manifest.json: [{"testIdentifier": ..., "attachments": [
        #   {"exportedFileName": ..., "suggestedHumanReadableName": ...}]}]
        for manifest_path in tmp_dir.rglob("manifest.json"):
            try:
                manifest = json.loads(manifest_path.read_text())
            except (OSError, json.JSONDecodeError) as exc:
                print(f"unreadable manifest {manifest_path}: {exc}")
                continue
            entries = manifest if isinstance(manifest, list) else [manifest]
            for entry in entries:
                if not isinstance(entry, dict):
                    continue
                for att in entry.get("attachments", []) or []:
                    if not isinstance(att, dict):
                        continue
                    exported = att.get("exportedFileName")
                    if not exported:
                        continue
                    src = manifest_path.parent / exported
                    if not src.is_file():
                        # Exported files may sit elsewhere under tmp_dir.
                        matches = list(tmp_dir.rglob(Path(exported).name))
                        src = matches[0] if matches else src
                    if src.is_file() and src.suffix.lower() in IMAGE_SUFFIXES:
                        wanted = att.get("suggestedHumanReadableName") or exported
                        copied.append(copy_image(src, out_dir, wanted))
                        handled.add(src.resolve())

        # Any exported image the manifest did not name.
        for src in sorted(tmp_dir.rglob("*")):
            if (src.is_file() and src.suffix.lower() in IMAGE_SUFFIXES
                    and src.resolve() not in handled):
                copied.append(copy_image(src, out_dir, src.name))
        return copied


def _value(node) -> str | None:
    """xcresult legacy JSON wraps scalars as {"_value": "..."}."""
    if isinstance(node, str):
        return node
    if isinstance(node, dict) and isinstance(node.get("_value"), str):
        return node["_value"]
    return None


def _find_attachments(node, found: list[tuple[str, str]]) -> None:
    """Collect (filename, payloadRef id) pairs from legacy xcresult JSON."""
    if isinstance(node, dict):
        filename = _value(node.get("filename"))
        payload = node.get("payloadRef")
        ref_id = _value(payload.get("id")) if isinstance(payload, dict) else None
        if filename and ref_id and Path(filename).suffix.lower() in IMAGE_SUFFIXES:
            found.append((filename, ref_id))
        for child in node.values():
            _find_attachments(child, found)
    elif isinstance(node, list):
        for child in node:
            _find_attachments(child, found)


def via_legacy_json(xcresult: Path, out_dir: Path) -> list[Path]:
    """Pre-Xcode-16 route: legacy JSON + per-attachment file export."""
    if shutil.which("xcrun") is None:
        return []
    proc = run([
        "xcrun", "xcresulttool", "get", "--legacy",
        "--format", "json", "--path", str(xcresult),
    ])
    if proc.returncode != 0 or not proc.stdout.strip():
        print(f"legacy xcresulttool get failed ({proc.returncode}): "
              f"{proc.stderr.strip()[:500]}")
        return []
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        print(f"legacy xcresult JSON unparseable: {exc}")
        return []

    attachments: list[tuple[str, str]] = []
    _find_attachments(data, attachments)
    # Same attachment can appear under several test nodes; export once.
    seen: set[str] = set()
    copied: list[Path] = []
    for filename, ref_id in attachments:
        if ref_id in seen:
            continue
        seen.add(ref_id)
        dest = unique_dest(out_dir, filename)
        proc = run([
            "xcrun", "xcresulttool", "export", "--legacy",
            "--type", "file", "--id", ref_id,
            "--path", str(xcresult),
            "--output-path", str(dest),
        ])
        if proc.returncode == 0 and dest.is_file() and dest.stat().st_size > 0:
            copied.append(dest)
        else:
            print(f"export failed for {filename} ({ref_id}): "
                  f"{proc.stderr.strip()[:300]}")
            dest.unlink(missing_ok=True)
    return copied


def via_bundle_walk(xcresult: Path, out_dir: Path) -> list[Path]:
    """Last resort: image files physically inside the bundle."""
    if not xcresult.is_dir():
        return []
    return [
        copy_image(src, out_dir, src.name)
        for src in sorted(xcresult.rglob("*"))
        if src.is_file() and src.suffix.lower() in IMAGE_SUFFIXES
    ]


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__)
        print(f"usage: {argv[0]} <path-to.xcresult> <output-dir>",
              file=sys.stderr)
        return 2
    xcresult, out_dir = Path(argv[1]), Path(argv[2])
    if not xcresult.exists():
        print(f"error: xcresult not found: {xcresult}", file=sys.stderr)
        return 1
    out_dir.mkdir(parents=True, exist_ok=True)

    extracted: list[Path] = []
    for strategy in (via_export_attachments, via_legacy_json, via_bundle_walk):
        extracted = strategy(xcresult, out_dir)
        print(f"{strategy.__name__}: {len(extracted)} image(s)")
        if extracted:
            break

    for path in extracted:
        print(f"  {path.name}  {path.stat().st_size} bytes")
    print(f"extracted {len(extracted)} screenshot(s) to {out_dir}")
    return 0 if extracted else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
