#!/usr/bin/env python3
from __future__ import annotations

import re
import os
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
IGNORED_PARTS = {
    ".DS_Store",
    ".git",
    ".build",
    ".swiftpm",
    ".wrangler",
    "dist",
    "node_modules",
    "xcuserdata",
    "__pycache__",
}
REQUIRED_PATHS = {
    ".github/workflows/ci.yml",
    ".github/workflows/release.yml",
    "CONTRIBUTING.md",
    "LICENSE",
    "NOTICE.md",
    "Package.swift",
    "README.md",
    "README.zh-CN.md",
    "SECURITY.md",
    "Scripts/package.sh",
    "Scripts/version.sh",
    "Scripts/release_package.sh",
    "docs/architecture-and-privacy.md",
    "docs/images/usage-popover.png",
    "docs/release-notes/v1.4.6.md",
    "docs/setup-macos.md",
    "docs/windows-porting-handoff.md",
    "project.yml",
}
FORBIDDEN_SUFFIXES = {
    ".cer",
    ".key",
    ".mobileprovision",
    ".p12",
    ".pem",
}
FORBIDDEN_NAMES = {
    ".env",
    ".netrc",
    "id_ed25519",
    "id_rsa",
}
FORBIDDEN_PATTERNS = {
    "absolute macOS user path": re.compile(rb"/Users[/][A-Za-z0-9._ \x80-\xff-]{1,255}/"),
    "private workspace path": re.compile(rb"/opt[/]workspace"),
    "OpenAI-style secret": re.compile(rb"\bsk-(?:proj-)?[A-Za-z0-9_-]{16,}\b"),
    "GitHub token": re.compile(rb"\bgh[opusr]_[A-Za-z0-9]{16,}\b"),
    "private key": re.compile(rb"BEGIN (?:RSA |OPENSSH |EC )?PRIVATE KEY"),
    "bearer credential": re.compile(rb"Bearer\s+[A-Za-z0-9._~-]{20,}"),
    "personal bundle marker": re.compile(
        rb"(?:com|group\.com)\.mintzz", re.IGNORECASE
    ),
    "personal email marker": re.compile(rb"(?<![\w.+-])[\w.+-]+@(?:gmail|icloud|outlook|qq|163)\.com\b", re.I),
    "Supabase secret": re.compile(rb"sb_secret_[a-zA-Z0-9_-]{20,}"),
    "GitHub fine-grained token": re.compile(rb"github_pat_[a-zA-Z0-9_]{30,}"),
    "chat attachment path": re.compile(rb"(?:wxid[_]|xwechat[_]files)"),
    "hard-coded Apple Team ID": re.compile(
        rb"DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}"
    ),
}


def iter_public_files() -> list[Path]:
    files: list[Path] = []
    for directory, directories, names in os.walk(ROOT):
        directories[:] = [name for name in directories if name not in IGNORED_PARTS]
        for name in names:
            path = Path(directory) / name
            if name not in IGNORED_PARTS and path.is_file():
                files.append(path)
    return files


def main() -> int:
    failures: list[str] = []

    spec = (ROOT / "project.yml").read_text()
    version = re.search(r"MARKETING_VERSION:\s*(\S+)", spec).group(1)
    build = re.search(r"CURRENT_PROJECT_VERSION:\s*(\S+)", spec).group(1)
    project = (ROOT / "CodexUsageBar.xcodeproj/project.pbxproj").read_text()
    for key, expected in [("MARKETING_VERSION", version), ("CURRENT_PROJECT_VERSION", build)]:
        values = re.findall(rf"{key}\s*=\s*([^;\s]+);", project)
        if not values or any(value != expected for value in values):
            failures.append(f"Xcode {key} is out of sync with project.yml")
    if not (ROOT / f"docs/release-notes/v{version}.md").is_file():
        failures.append("missing release notes for the current version")

    for relative_path in sorted(REQUIRED_PATHS):
        if not (ROOT / relative_path).is_file():
            failures.append(f"missing required file: {relative_path}")

    for path in iter_public_files():
        relative = path.relative_to(ROOT)
        if path.name in FORBIDDEN_NAMES or path.suffix.lower() in FORBIDDEN_SUFFIXES:
            failures.append(f"{relative}: forbidden credential file")
            continue

        try:
            data = path.read_bytes()
        except OSError as error:
            failures.append(f"{relative}: could not read ({error})")
            continue

        for label, pattern in FORBIDDEN_PATTERNS.items():
            if pattern.search(data):
                failures.append(f"{relative}: {label}")

    if failures:
        print("Public release check failed:", file=sys.stderr)
        for failure in failures:
            print(f"- {failure}", file=sys.stderr)
        return 1

    print("Public release check passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
