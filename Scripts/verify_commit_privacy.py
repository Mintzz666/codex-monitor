#!/usr/bin/env python3
"""Optional, local-only metadata check before sharing a branch. No Git mutations."""
from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
OID = re.compile(rb"(?:[0-9a-f]{40}|[0-9a-f]{64})")
PUBLIC = re.compile(rb"(?:[0-9]+\+)?[A-Za-z0-9_-]+(?:\[bot\])?@users[.]noreply[.]github[.]com", re.I)
EMAIL = re.compile(rb"(?<![\w.+-])[\w.+-]+(?:\[bot\])?@[\w.-]+\.[a-z]{2,}", re.I)


def git(*args: str) -> bytes:
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
    return subprocess.check_output(["git", "--no-replace-objects", "-C", str(ROOT), *args],
                                   stderr=subprocess.PIPE, env=env)


def privacy_issues(raw: bytes) -> list[str]:
    headers, separator, body = raw.partition(b"\n\n")
    if not separator or b"\x00" in raw:
        return ["malformed data"]
    problems = []
    for key in (b"author", b"committer"):
        rows = [line for line in headers.splitlines() if line.startswith(key + b" ")]
        identity = re.fullmatch(rb"[^<>@\r\n]+ <([^<>]+)> [0-9]+ [+-][0-9]{4}", rows[0]) if len(rows) == 1 else None
        if not identity or not PUBLIC.fullmatch(identity[1]):
            problems.append(key.decode())
    if any(not PUBLIC.fullmatch(match[0]) for match in EMAIL.finditer(raw)):
        problems.append("non-public email")
    if re.search(rb"/Users/[^/\s]+/", raw):
        problems.append("local path")
    return problems


def outgoing(base: str, head: str) -> tuple[str, str, list[bytes]]:
    if git("rev-parse", "--is-shallow-repository").strip() != b"false":
        raise ValueError("requires complete history")
    ends = []
    for ref in (base, head):
        oid = git("rev-parse", "--verify", "--end-of-options", ref).strip()
        if not OID.fullmatch(oid) or git("cat-file", "-t", oid.decode()).strip() != b"commit":
            raise ValueError("expected a commit")
        ends.append(oid.decode())
    git("merge-base", "--is-ancestor", *ends)
    commits = git("rev-list", "--topo-order", "..".join(ends)).splitlines()
    return ends[0], ends[1], commits


def check_commits(commits: list[bytes]) -> tuple[int, list[str]]:
    failures = []
    for number, oid in enumerate(commits, 1):
        if not OID.fullmatch(oid):
            raise ValueError("invalid revision")
        issues = privacy_issues(git("cat-file", "commit", oid.decode()))
        if issues:
            failures.append("commit #{} ({})".format(number, ", ".join(issues)))
    return len(commits), failures


def audit(base: str, head: str = "HEAD") -> tuple[int, list[str]]:
    return check_commits(outgoing(base, head)[2])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="Known upstream commit, excluded from scan.")
    parser.add_argument("--head", default="HEAD", help="Local candidate commit.")
    args = parser.parse_args()
    try:
        count, failures = audit(args.base, args.head)
    except (ValueError, OSError, subprocess.CalledProcessError):
        print("Cannot verify a complete fast-forward range of local commits.", file=sys.stderr)
        return 2
    if failures:
        print("Private commit metadata detected. " + ", ".join(failures), file=sys.stderr)
        return 1
    print("Checked metadata of {} local commits. No files or tags scanned.".format(count))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
