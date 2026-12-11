#!/bin/sh
# Create exactly one isolated local WinMac Beta A/B pair; never runs Wine.
set -eu
case "${1:-}:$#" in
    --create:1|--verify-arm:3) ;;
    *) echo 'Usage: prepare-ab-data.sh --create | --verify-arm ABSOLUTE_ARM MANIFEST_SHA256' >&2; exit 64 ;;
esac
exec /usr/bin/python3 -I -S - "$0" "$@" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile


TITLE = "7952987A"
DIRFLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
MAX_FILES, MAX_DIRS, MAX_BYTES = 128, 64, 32 << 20
UID = os.getuid()
os.umask(0o077)


def fail(why):
    raise ValueError(why)


def open_absolute_directory(path):
    if not path.is_absolute():
        fail("absolute local path required")
    fd = os.open("/", DIRFLAGS)
    try:
        for name in path.parts[1:]:
            new = os.open(name, DIRFLAGS, dir_fd=fd)
            os.close(fd)
            fd = new
        return fd
    except BaseException:
        os.close(fd)
        raise


def snapshot(path, private=False):
    """Only the known title subtrees, with no links, devices, or cross-tree traversal."""
    files, dirs = {}, {}
    total = 0

    def record(parent, name, relative):
        nonlocal total
        meta = os.stat(name, dir_fd=parent, follow_symlinks=False)
        if meta.st_uid != UID:
            fail("unexpected owner in title data")
        if private:
            expected_mode = 0o700 if stat.S_ISDIR(meta.st_mode) else 0o600
            if stat.S_IMODE(meta.st_mode) != expected_mode:
                fail("unexpected permissions in private checkpoint")
        if stat.S_ISDIR(meta.st_mode):
            if len(dirs) >= MAX_DIRS or len(relative.parts) > 8:
                fail("title data directory limit exceeded")
            fd = os.open(name, DIRFLAGS, dir_fd=parent)
            try:
                current = os.fstat(fd)
                if (meta.st_dev, meta.st_ino) != (current.st_dev, current.st_ino):
                    fail("directory changed during snapshot")
                dirs[relative] = meta.st_mtime_ns
                for entry in sorted(os.listdir(fd)):
                    record(fd, entry, relative / entry)
            finally:
                os.close(fd)
            return
        if not stat.S_ISREG(meta.st_mode) or meta.st_nlink != 1:
            fail("title data contains a link or non-regular file")
        total += meta.st_size
        if len(files) >= MAX_FILES or total > MAX_BYTES:
            fail("title data file limit exceeded")
        def identity(s):
            return s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns, s.st_mode, s.st_nlink
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        with os.fdopen(fd, "rb") as src:
            if identity(meta) != identity(os.fstat(src.fileno())):
                fail("file changed during snapshot")
            data = src.read(meta.st_size + 1)
            if len(data) != meta.st_size or identity(meta) != identity(os.fstat(src.fileno())):
                fail("file changed during snapshot")
        files[relative] = (data, hashlib.sha256(data).digest(), identity(meta))

    start = open_absolute_directory(path)
    try:
        for name in ("saves", "storage", "settings.ini"):
            mode = os.stat(name, dir_fd=start, follow_symlinks=False).st_mode
            if not (stat.S_ISREG(mode) if name.endswith(".ini") else stat.S_ISDIR(mode)):
                fail("unexpected title data layout")
            record(start, name, Path(name))
    finally:
        os.close(start)
    if not any(p.parts[0] == "saves" for p in files):
        fail("no save files found")
    return files, dirs


def equivalence(files, dirs):
    return ({p: (item[1], item[2][2], item[2][3]) for p, item in files.items()}, dirs)


def write_copy(target, files, dirs):
    target.mkdir(mode=0o700)
    for relative in dirs:
        (target / relative).mkdir(mode=0o700)
    for relative, (data, _, meta) in files.items():
        dst = target / relative
        fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as out:
            out.write(data)
        os.utime(dst, ns=(meta[3], meta[3]), follow_symlinks=False)
    for relative in reversed(list(dirs)):
        t = dirs[relative]
        os.utime(target / relative, ns=(t, t), follow_symlinks=False)


def verify_arm(raw_path, expected):
    # Only an existing selected arm under this user's literal private pair root.
    root = Path.home() / "Library" / "Application Support" / "WinMac Beta Diagnostics"
    arm = Path(raw_path)
    if (not arm.is_absolute() or raw_path != os.path.normpath(raw_path)
            or arm.parent.parent != root or arm.name not in ("A", "B")
            or not re.fullmatch(r"pair-[a-z0-9_]{8}", arm.parent.name)):
        fail("invalid diagnostic arm path")
    if not re.fullmatch(r"[0-9a-f]{64}", expected):
        fail("invalid checkpoint manifest SHA256")
    title = arm / TITLE
    private_dirs = (root, arm.parent, arm, title)
    for private in private_dirs:
        fd = open_absolute_directory(private)
        try:
            info = os.fstat(fd)
            if info.st_uid != UID or stat.S_IMODE(info.st_mode) != 0o700:
                fail("diagnostic arm directories must remain private")
        finally:
            os.close(fd)
    files, dirs = snapshot(title, private=True)
    # APFS ACLs can grant access despite POSIX bits. Use a single bounded
    # metadata listing only for paths in the selected checkpoint.
    paths = [*private_dirs, *(title / p for p in dirs), *(title / p for p in files)]
    listing = subprocess.run(["/bin/ls", "-ldeq", *paths], stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, env={"LC_ALL": "C"}, check=True, timeout=2)
    if len(listing.stdout.splitlines()) != len(paths):
        fail("unexpected ACL in private checkpoint")
    doc = {"dirs": sorted(p.as_posix() for p in dirs),
           "files": sorted((p.as_posix(), v[2][2], v[1].hex()) for p, v in files.items())}
    encoded = json.dumps(doc, ensure_ascii=True, separators=(",", ":"), sort_keys=True).encode("ascii")
    if hashlib.sha256(encoded).hexdigest() != expected:
        fail("checkpoint manifest does not match")
    print("Verified selected private checkpoint (read-only).")


def main():
    if sys.argv[2] == "--verify-arm":
        verify_arm(*sys.argv[3:])
        return
    repo = Path(os.path.abspath(sys.argv[1])).parent.parent
    source = repo / "target/wineprefix-play/drive_c/users/crossover/AppData/Local/winmac/data" / TITLE
    parent = Path.home() / "Library" / "Application Support"
    root = parent / "WinMac Beta Diagnostics"
    if root == repo or repo in root.parents:
        fail("diagnostics must remain outside the repository")
    before, dirs = snapshot(source)
    owner = open_absolute_directory(parent)
    try:
        try:
            os.mkdir(root.name, mode=0o700, dir_fd=owner)
        except FileExistsError:
            pass
        fd = os.open(root.name, DIRFLAGS, dir_fd=owner)
        try:
            info = os.fstat(fd)
            if info.st_uid != UID or stat.S_IMODE(info.st_mode) != 0o700:
                fail("diagnostic directory must be private and user-owned")
        finally:
            os.close(fd)
    finally:
        os.close(owner)
    with tempfile.TemporaryDirectory(prefix=".pending-ab-", dir=root) as pending:
        stage = Path(pending) / "pair"
        stage.mkdir(mode=0o700)
        for name in ("A", "B"):
            data_root = stage / name
            data_root.mkdir(mode=0o700)
            write_copy(data_root / TITLE, before, dirs)
        after, after_dirs = snapshot(source)
        if after_dirs != dirs or any(before.get(p, ()) != item for p, item in after.items()) or before.keys() != after.keys():
            fail("original data changed during copy; no test pair published")
        copies = [snapshot(stage / name / TITLE) for name in ("A", "B")]
        expected = equivalence(before, dirs)
        if any(equivalence(*copy) != expected for copy in copies):
            fail("copy validation failed; no test pair published")
        for relative, item in before.items():
            ids = [item[2][:2], *(copy[0][relative][2][:2] for copy in copies)]
            if len(set(ids)) != 3:
                fail("copy shares a file inode; no test pair published")
        # Atomic publication after all checks; no existing user file is written.
        pair = root / ("pair-" + Path(pending).name.removeprefix(".pending-ab-"))
        if pair.exists() or pair.is_symlink():
            fail("diagnostic destination already exists")
        stage.rename(pair)
    print(f"A={pair / 'A'}")
    print(f"B={pair / 'B'}")
    print(f"Verified {len(before)} independent files per copy; source content/metadata unchanged.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        # Never print save paths, IDs or exception operands.
        print(f"WinMac Beta copy refused: {error if isinstance(error, ValueError) else type(error).__name__}", file=sys.stderr)
        sys.exit(1)
PY
