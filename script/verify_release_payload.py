#!/usr/bin/env python3
"""Verify FinderPath's built app before signing, launching or distributing it."""

import argparse
import os
from pathlib import Path


def verify(app, mode, extra_roots=()):
    required = {"Contents/Info.plist", "Contents/MacOS/FinderPath"}
    if mode != "swiftc":
        required.update({
            "Contents/PkgInfo",
            "Contents/Resources/AppIcon.icns",
            "Contents/Resources/Assets.car",
        })
    allowed = required | {"Contents/_CodeSignature/CodeResources"}
    if mode == "stapled":
        required.add("Contents/CodeResources")
        allowed.add("Contents/CodeResources")
    directories = {"Contents", "Contents/MacOS", "Contents/Resources", "Contents/_CodeSignature"}
    roots = (Path.home(), Path(__file__).resolve().parents[1], *extra_roots)
    markers = {b"/Users/", b"/var/folders/"}
    exact_roots = set()
    for root in roots:
        for path in (Path(root).absolute(), Path(root).resolve()):
            if path != Path("/"):
                exact_roots.add(os.fsencode(path))
    for root in exact_roots:
        markers.update((root + b"/", root + b"\0"))

    if not app.is_dir():
        raise ValueError("missing app bundle")
    found = set()
    for entry in app.rglob("*"):
        relative = entry.relative_to(app).as_posix()
        if entry.is_symlink():
            raise ValueError("unexpected symbolic link inside the app")
        if entry.is_dir() and relative in directories:
            continue
        if not entry.is_file() or relative not in allowed:
            # Unknown names can themselves reveal private information.
            raise ValueError("unexpected file or directory inside the app")
        data = entry.read_bytes()
        if any(marker in data for marker in markers) or data.endswith(tuple(exact_roots)):
            raise ValueError(f"developer or temporary build path found in {relative}")
        found.add(relative)
    missing = required - found
    if missing:
        raise ValueError("missing product files: " + ", ".join(sorted(missing)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("mode", choices=("xcode", "swiftc", "stapled"))
    parser.add_argument("build_roots", type=Path, nargs="*")
    args = parser.parse_args()
    try:
        verify(args.app, args.mode, args.build_roots)
    except OSError:
        parser.exit(1, "App payload verification failed: unable to read the app.\n")
    except ValueError as error:
        parser.exit(1, f"App payload verification failed: {error}\n")
    print("App payload and embedded build-path checks passed.")
