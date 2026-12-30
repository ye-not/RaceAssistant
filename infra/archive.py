"""Private staging directory required. Input dump via stdin."""
import hashlib
import os
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile

import pyrage
from pyrage.x25519 import Identity, Recipient


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


CONFIG = {"conf/" + name for name in ("app-key", "db-key", "domain", "recipient")}


def add(tar, path, name):
    if path.is_symlink() or not (path.is_dir() or path.is_file()):
        raise ValueError("Unsupported backup entry")
    if path.is_file() and path.stat().st_nlink != 1:
        raise ValueError("Unexpected hard link")
    tar.add(path, arcname=name, recursive=False)
    if path.is_dir():
        for child in path.iterdir():
            add(tar, child, name + "/" + child.name)


def pack(state, output, revision):
    recipient = Recipient.from_str((state / "conf/recipient").read_text().strip())
    with tempfile.TemporaryDirectory(dir=state) as work:
        staging = Path(work)
        dump = staging / "db.dump"
        with dump.open("wb") as f:
            shutil.copyfileobj(sys.stdin.buffer, f)
        (staging / "revision").write_text(revision + "\n")
        plain = staging / "backup.tar"
        with tarfile.open(plain, "w") as tar:
            add(tar, dump, "db.dump")
            add(tar, staging / "revision", "revision")
            add(tar, state / "media", "media")
            for name in CONFIG:
                if not (state / name).is_file():
                    raise ValueError("Missing configuration")
                add(tar, state / name, name)
        encrypted = staging / "backup.age"
        pyrage.encrypt_file(str(plain), str(encrypted), [recipient])
        checksum = digest(encrypted)
        os.link(encrypted, output)
        print(checksum)


def unpack(state, source, key, revision, checksum):
    if digest(source) != checksum:
        raise ValueError("Invalid archive checksum")
    identity = Identity.from_str(next(line for line in key.read_text().splitlines()
                                      if line.startswith("AGE-SECRET-KEY-")))
    state.mkdir(mode=0o700)
    (state / "incomplete").touch()
    try:
        extract(state, source, identity, revision)
    except BaseException:
        (state / "db.dump").unlink(missing_ok=True)
        raise


def extract(state, source, identity, revision):
    with tempfile.TemporaryDirectory(dir=state) as work:
        plain = Path(work) / "backup.tar"
        pyrage.decrypt_file(str(source), str(plain), [identity])
        with tarfile.open(plain) as tar:
            for entry in tar:
                if not (entry.isfile() or entry.isdir()):
                    raise ValueError("Unexpected archive member")
                if ".." in Path(entry.name).parts or (
                    entry.name not in CONFIG | {"media", "db.dump", "revision"}
                    and not entry.name.startswith("media/")
                ):
                    raise ValueError("Unexpected archive path")
                tar.extract(entry, path=state, filter="data")
        if not (state / "media").is_dir() or not all(
            (state / name).is_file() for name in CONFIG | {"db.dump", "revision"}
        ):
            raise ValueError("Incomplete backup")
        if (state / "revision").read_text().strip() != revision:
            raise ValueError("Checkout the original revision first")


if __name__ == "__main__":
    os.umask(0o077)
    command, root, archive, sha, *args = sys.argv[1:]
    if command == "pack":
        pack(Path(root), Path(archive), sha)
    elif command == "unpack":
        key, checksum = args
        unpack(Path(root), Path(archive), Path(key), sha, checksum)
    else:
        raise SystemExit(2)
