#!/usr/bin/env python3
"""Read-only local check for an outgoing branch and explicitly selected tags."""
from __future__ import annotations

import argparse
import os
from pathlib import PurePosixPath
import re
import subprocess
import sys

import public_release_check as release
import verify_commit_privacy as identity

MAX_BYTES = 50 * 1024**2


def flagged(data: bytes) -> bool:
    return any(pattern.search(data) for label, pattern in release.FORBIDDEN_PATTERNS.items()
               if label != "personal email marker" or b"@" in data)


def address_in(data: bytes, *, example_text: bool = False) -> bool:
    # Start at the delimiter to bound work even for long, unbroken binary fields.
    for m in re.finditer(rb"(?<=[\w+.-])@([a-z0-9.-]{1,253}\.[a-z]{2,63})", data, re.I):
        domain = m[1].lower()
        if domain == b"users.noreply.github.com":
            continue
        if example_text and domain in {b"example.invalid", b"example.com", b"example.org", b"example.net"}:
            continue
        return True
    return False


PRIVATE_PARTS = {part.casefold() for part in release.IGNORED_PARTS | release.FORBIDDEN_NAMES} | {
    "id_dsa", "id_ecdsa", "id_ecdsa_sk", "id_ed25519_sk", ".ssh", ".gnupg",
}
DATABASE_SUFFIXES = {ext + tail for ext in (".db", ".sqlite", ".sqlite3")
                     for tail in ("", "-wal", "-shm", "-journal")}
PRIVATE_SUFFIXES = release.FORBIDDEN_SUFFIXES | DATABASE_SUFFIXES | {
    ".crt", ".der", ".p8", ".pfx", ".keychain", ".keychain-db",
}


def bad_name(path: bytes) -> bool:
    # Compare both sides case-insensitively, including macOS Finder files.
    name = PurePosixPath(os.fsdecode(path).casefold())
    return (any(part in PRIVATE_PARTS or part.startswith((".env.", "._")) for part in name.parts)
            or name.suffix in PRIVATE_SUFFIXES or flagged(path) or address_in(path))


def entries(revision: str) -> set[tuple[bytes, bytes, int, bytes]]:
    """Use raw tree entries. Never follow a link or use a working tree filter."""
    data = identity.git("ls-tree", "-rlz", "--full-tree", revision)
    items = set()
    for row in data.split(b"\0"):
        if not row:
            continue
        meta, path = row.split(b"\t", 1)
        mode, kind, oid, size = meta.split()
        if not identity.OID.fullmatch(oid):
            raise ValueError("invalid object")
        items.add((path, oid, int(size) if kind == b"blob" else -1, mode))
    return items


def check_tag(name: str, head: str) -> str:
    """Require a lightweight tag or one annotated tag directly on the audited head."""
    ref = "refs/tags/" + name
    identity.git("check-ref-format", ref)
    oid = identity.git("show-ref", "--verify", "--hash", ref).strip()
    if not identity.OID.fullmatch(oid) or flagged(os.fsencode(name)) or identity.EMAIL.search(os.fsencode(name)):
        return ""
    if oid == head.encode():
        return oid.decode()
    if identity.git("cat-file", "-t", oid.decode()).strip() != b"tag":
        return ""
    raw = identity.git("cat-file", "tag", oid.decode())
    header, sep, _ = raw.partition(b"\n\n")
    parts = header.splitlines()
    if not sep or len(parts) != 4 or parts[:3] != [
        b"object " + head.encode(), b"type commit", b"tag " + os.fsencode(name)
    ]:
        return ""
    sender = re.fullmatch(rb"tagger [^<>@\r\n]+ <([^<>]+)> [0-9]+ [+-][0-9]{4}", parts[3])
    valid = (sender and identity.PUBLIC.fullmatch(sender[1]) and b"\0" not in raw
                and not flagged(raw) and not re.search(rb"/Users/[^/\s]+/", raw)
                and all(identity.PUBLIC.fullmatch(m[0]) for m in identity.EMAIL.finditer(raw)))
    return oid.decode() if valid else ""


def check(base: str, head: str, tags: list[str], *, receipt: list[str] | None = None) -> tuple[int, int, list[str]]:
    start, end, commits = identity.outgoing(base, head)
    count, problems = identity.check_commits(commits)
    known = entries(start)
    inspected = set()
    # Assign an unchanged entry to its first introduction, keeping commit indices consistent.
    for number, oid in reversed(list(enumerate(commits, 1))):
        revision = oid.decode()
        if flagged(identity.git("cat-file", "commit", revision)):
            problems.append(f"commit #{number} metadata")
        tree = entries(revision)
        for path, blob, size, mode in sorted(tree - known):
            if mode not in (b"100644", b"100755") or not 0 <= size <= MAX_BYTES or bad_name(path):
                problems.append(f"commit #{number} unsafe entry")
            elif blob not in inspected:
                data = identity.git("cat-file", "blob", blob.decode())
                if len(data) != size or flagged(data) or address_in(data, example_text=True):
                    problems.append(f"commit #{number} file content")
                inspected.add(blob)
        known.update(tree)
    audited = [end]
    for index, name in enumerate(tags, 1):
        oid = check_tag(name, end)
        if not oid:
            problems.append(f"tag #{index}")
        else:
            audited.append(oid)
    if not problems and receipt is not None:
        receipt.extend(audited)
    return count, len(inspected), problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="Previously verified upstream commit.")
    parser.add_argument("--head", default="HEAD")
    choice = parser.add_mutually_exclusive_group(required=True)
    choice.add_argument("--no-tags", action="store_true", help="Explicitly check the branch alone.")
    choice.add_argument("--tag", action="append", default=[], help="One local tag name. Repeat for each tag.")
    args = parser.parse_args()
    try:
        receipt: list[str] = []
        count, files, problems = check(args.base, args.head, args.tag, receipt=receipt)
    except (OSError, ValueError, subprocess.CalledProcessError):
        print("Unable to verify the entire local range and selected tags.", file=sys.stderr)
        return 2
    if problems:
        print("Publishing check failed. " + ", ".join(dict.fromkeys(problems)), file=sys.stderr)
        return 1
    print(f"Checked {count} outgoing commits, {files} new blobs and {len(args.tag)} explicit tags locally.")
    print("Audited commit", receipt[0])
    for index, oid in enumerate(receipt[1:], 1):
        print(f"Audited tag #{index}", oid)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
