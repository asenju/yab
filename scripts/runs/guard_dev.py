#!/usr/bin/env python3
"""Opt one macOS checkout into sharing OneYab's lock with local installers."""

import argparse
import fcntl
import os
from pathlib import Path
import stat
import sys
import tempfile


def guard(build, profile, enable):
    lock = build / ".app.lock"
    if not profile.is_file() or profile.is_symlink() or profile.stat().st_uid != os.getuid():
        raise ValueError("Expected Yab Dev's existing profile lock. Open Yab Dev once first.")
    if build.is_symlink() or not build.is_dir():
        raise ValueError("Run from the checkout containing the daily build directory.")
    if lock.is_symlink():
        if lock.readlink() != profile or not lock.samefile(profile):
            raise ValueError("Unexpected .app.lock link. Left unchanged.")
        return
    if not enable:
        raise ValueError("Daily build lock missing. Run guard_dev.py --enable before installing.")
    # Existing installers take either flock or lockf. Both interoperate with
    # OneYab's exclusive flock on Darwin. Never write to the browser's PID file.
    fd = os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size or info.st_nlink != 1:
            raise ValueError("Expected an empty, unshared .app.lock. Left unchanged.")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with tempfile.TemporaryDirectory(dir=build) as directory:
            link = Path(directory) / ".app.lock"
            link.symlink_to(profile)
            if not os.path.samestat(info, lock.lstat()) or lock.stat().st_size:
                raise ValueError("Build lock changed during setup. Left unchanged.")
            os.replace(link, lock)
    finally:
        os.close(fd)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--enable", action="store_true", help="link this checkout's installer lock")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("This guard requires macOS file locking.")
    try:
        guard(Path("build"), Path.home() / "Library/Application Support/Yab Dev/yab.lock", args.enable)
    except (OSError, ValueError) as error:
        sys.exit(f"Yab Dev update guard: {error}")
    print("The daily build and Yab Dev share one lock.")
