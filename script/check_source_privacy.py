#!/usr/bin/env python3
"""Check tracked source before publishing. Report locations without exposing values."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile


PRIVATE_NAMES = {
    ".env", ".DS_Store", "terminal-sessions.json", "recent-paths.json",
    "finderpath-terminal.log", "id_ed25519", "id_rsa",
}
PRIVATE_DIRECTORIES = {".git", ".build", ".codex", ".vercel", "dist", "xcuserdata"}
PRIVATE_SUFFIXES = {".p8", ".p12", ".pfx", ".keychain", ".keychain-db", ".mobileprovision", ".dmg", ".zip"}
CONTENT_RULES = {
    "absolute user home path": re.compile(rb"/(?:Users|home)/[A-Za-z0-9_.-]+"),
    "personal email address": re.compile(
        rb"[A-Za-z0-9_.+-]+@(?:gmail|icloud|me|hotmail|outlook|yahoo|protonmail)\.com\b",
        re.IGNORECASE,
    ),
    "private key": re.compile(rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----"),
    "provider credential": re.compile(
        rb"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{64,}"
        rb"|sk-proj-[A-Za-z0-9_-]{32,}|AKIA[A-Z0-9]{16})\b"
    ),
}


def findings(path, data, private_terms):
    if (path.name in PRIVATE_NAMES or path.suffix.lower() in PRIVATE_SUFFIXES
            or PRIVATE_DIRECTORIES.intersection(path.parts)
            or (path.name.startswith(".env.") and path.name != ".env.example")):
        yield "private configuration or user data", None

    if private_terms and private_terms.search(data):
        yield "maintainer-specified private information", None

    for category, pattern in CONTENT_RULES.items():
        match = pattern.search(data)
        if match:
            line = None if b"\0" in data else data.count(b"\n", 0, match.start()) + 1
            yield category, line


def working_bytes(file):
    # Inspect a symlink's target text without reading anything outside the project.
    return os.fsencode(os.readlink(file)) if file.is_symlink() else file.read_bytes()


def source_files(root):
    if not (root / ".git").exists():
        for file in root.rglob("*"):
            if file.is_symlink() or file.is_file():
                yield file.relative_to(root), working_bytes(file)
        return

    records = subprocess.check_output(["git", "ls-files", "--stage", "-z"], cwd=root)
    for record in records.split(b"\0"):
        if not record:
            continue
        metadata, raw_path = record.split(b"\t", 1)
        mode, object_id, stage = metadata.split()
        if stage != b"0" or mode not in (b"100644", b"100755", b"120000"):
            raise ValueError("Resolve conflicts or inspect submodules before checking source.")
        path = Path(os.fsdecode(raw_path))
        indexed = subprocess.check_output(["git", "cat-file", "blob", object_id], cwd=root)
        yield path, indexed
        file = root / path
        if file.is_symlink() or file.is_file():
            working = working_bytes(file)
            if working != indexed:
                yield path, working


def archive_files(archive):
    with zipfile.ZipFile(archive) as source:
        entries = source.infolist()
        if not any(not entry.is_dir() for entry in entries):
            raise ValueError("Empty source archive.")
        if source.comment:
            yield Path("ZIP comment"), source.comment
        for entry in entries:
            path = Path(entry.filename)
            yield path, b"" if entry.is_dir() else source.read(entry)
            if entry.comment or entry.extra:
                yield path, entry.comment + b"\0" + entry.extra


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="check every file in a source ZIP")
    parser.add_argument("--private-terms-file", type=Path,
                        help="additional private values, one per line, kept outside the repository")
    args = parser.parse_args()

    private_terms = None
    if args.private_terms_file:
        terms = [re.escape(t) for t in args.private_terms_file.read_bytes().splitlines() if t]
        if terms:
            private_terms = re.compile(b"|".join(terms), re.IGNORECASE)

    root = Path(__file__).resolve().parent.parent
    files = archive_files(args.archive) if args.archive else source_files(root)
    failed = False
    checked = 0
    for path, data in files:
        checked += 1
        path_bytes = os.fsencode(path)
        if any(pattern.search(path_bytes) for pattern in CONTENT_RULES.values()) or (
                private_terms and private_terms.search(path_bytes)):
            print(f"Source entry {checked}: private information in filename", file=sys.stderr)
            failed = True
            continue
        for category, line in findings(path, data, private_terms):
            location = f"{path}:{line}" if line else str(path)
            print(f"{location}: {category}", file=sys.stderr)
            failed = True
    if not checked:
        print("No source files found.", file=sys.stderr)
        return 1
    if not failed:
        print(f"Source privacy check passed ({checked} entries checked).")
    return int(failed)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile):
        print("Source privacy check could not read the selected input.", file=sys.stderr)
        sys.exit(1)
