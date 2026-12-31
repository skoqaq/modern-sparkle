#!/usr/bin/env python3
"""Repository layout governance checker.

Inspects ``git ls-files`` and required license/notice files for layout issues.
Runs in warn-only mode by default (exit code 0). Pass ``--strict`` to exit 1
when one or more errors are reported.

Checks:
  - Case-insensitive path collisions (error)
  - Whitespace or non-ASCII / CJK characters in tracked paths (error)
  - Required license & notice files exist (error)
  - Stale ``.nsi`` installers outside ``docs/archive/`` (warning)
  - Mixed ``package_linux.sh`` vs ``package-linux.sh`` naming (warning)
  - Tracked sensitive files such as ``.env``, ``.keystore``, ``.pfx``, ``.p12``,
    ``key.properties`` (warning; never reads or prints file contents)
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

REQUIRED_FILES = (
    "LICENSE",
    "THIRD_PARTY_NOTICES.md",
    "subconverter/LICENSE",
    "subconverter/NOTICE.txt",
)

SENSITIVE_SUFFIXES = (".keystore", ".pfx", ".p12")
SENSITIVE_NAMES = ("key.properties",)
ENV_TEMPLATE_SUFFIXES = (".example", ".sample", ".template")
ARCHIVE_PREFIX = "docs/archive/"
WHITESPACE_RE = re.compile(r"\s")


@dataclass(frozen=True)
class Finding:
    severity: str  # "error" or "warning"
    rule: str
    message: str


def configure_utf8_streams() -> None:
    """Ensure stdout/stderr never fail on non-ASCII paths on Windows consoles."""
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if callable(reconfigure):
            reconfigure(encoding="utf-8", errors="replace")


def detect_repo_root() -> Path:
    result = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        check=False,
        capture_output=True,
    )
    if result.returncode == 0:
        raw = result.stdout.decode("utf-8", errors="surrogateescape").strip()
        if raw:
            return Path(raw)
    return Path(__file__).resolve().parent.parent


def list_tracked_files(repo_root: Path) -> list[str]:
    result = subprocess.run(
        ["git", "ls-files", "-z"],
        cwd=repo_root,
        check=True,
        capture_output=True,
    )
    decoded = result.stdout.decode("utf-8", errors="surrogateescape")
    return [entry for entry in decoded.split("\0") if entry]


def is_sensitive_path(path: str) -> bool:
    name = path.rsplit("/", 1)[-1].lower()
    if name in SENSITIVE_NAMES:
        return True
    if name == ".env":
        return True
    if name.startswith(".env.") and not name.endswith(ENV_TEMPLATE_SUFFIXES):
        return True
    return name.endswith(SENSITIVE_SUFFIXES)


def run_checks(repo_root: Path, tracked_files: list[str]) -> list[Finding]:
    findings: list[Finding] = []

    # 1. Case-insensitive path collisions (error)
    by_casefold: dict[str, list[str]] = defaultdict(list)
    for path in tracked_files:
        by_casefold[path.casefold()].append(path)
    for paths in sorted(by_casefold.values(), key=lambda group: group[0].casefold()):
        if len(paths) > 1:
            joined = ", ".join(sorted(paths))
            findings.append(Finding("error", "case-collision", f"case-insensitive path collision: {joined}"))

    # 2. Whitespace or non-ASCII / Chinese characters in tracked paths (error)
    for path in tracked_files:
        if WHITESPACE_RE.search(path):
            findings.append(Finding("error", "whitespace-path", f"tracked path contains whitespace: {path}"))
        if not path.isascii():
            findings.append(Finding("error", "non-ascii-path", f"tracked path contains non-ASCII characters: {path}"))

    # 3. Stale .nsi files outside docs/archive/ (warning)
    for path in tracked_files:
        lower = path.lower()
        if lower.endswith(".nsi") and not lower.startswith(ARCHIVE_PREFIX):
            findings.append(Finding("warning", "stale-nsi", f"legacy .nsi file outside {ARCHIVE_PREFIX}: {path}"))

    # 4. Mixed package_linux.sh vs package-linux.sh style (warning)
    underscore_linux: list[str] = []
    hyphen_linux: list[str] = []
    for path in tracked_files:
        base = path.rsplit("/", 1)[-1]
        if base == "package_linux.sh":
            underscore_linux.append(path)
        elif base == "package-linux.sh":
            hyphen_linux.append(path)
    if underscore_linux and hyphen_linux:
        findings.append(
            Finding(
                "warning",
                "mixed-package-linux-name",
                f"mixed package_linux.sh ({', '.join(underscore_linux)}) vs "
                f"package-linux.sh ({', '.join(hyphen_linux)})",
            )
        )

    # 5. Tracked sensitive files (warning; never print contents)
    for path in tracked_files:
        if is_sensitive_path(path):
            findings.append(Finding("warning", "sensitive-file", f"potentially sensitive tracked file: {path}"))

    # 6. Required license & notice files exist (error if missing)
    for rel in REQUIRED_FILES:
        if not (repo_root / rel).is_file():
            findings.append(Finding("error", "missing-license-file", f"required file missing: {rel}"))

    return findings


def main(argv: list[str] | None = None) -> int:
    configure_utf8_streams()

    parser = argparse.ArgumentParser(description="Check repository layout governance rules.")
    parser.add_argument(
        "--strict",
        action="store_true",
        help="Exit with status 1 if any error-level findings are reported.",
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=None,
        help="Override repository root directory (defaults to git toplevel).",
    )
    args = parser.parse_args(argv)

    repo_root = args.repo_root.resolve() if args.repo_root else detect_repo_root()
    tracked_files = list_tracked_files(repo_root)
    findings = run_checks(repo_root, tracked_files)

    errors = [f for f in findings if f.severity == "error"]
    warnings = [f for f in findings if f.severity == "warning"]

    for item in findings:
        tag = "ERROR" if item.severity == "error" else "WARN"
        print(f"[{tag}] ({item.rule}) {item.message}")

    mode = "strict" if args.strict else "warn"
    print(
        f"check-repo-layout ({mode}): {len(errors)} error(s), {len(warnings)} warning(s) "
        f"across {len(tracked_files)} tracked file(s)"
    )

    if args.strict and errors:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
