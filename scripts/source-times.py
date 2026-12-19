#!/usr/bin/env python3
"""Records and restores source file mtimes keyed by content digest for incremental Ninja builds."""

import gzip
import hashlib
import os
import sys

SKIP_DIRS = {".git", "out"}


def digest_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        while chunk := fh.read(131072):
            h.update(chunk)
    return h.hexdigest()


def iter_sources(root: str):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for fname in filenames:
            full = os.path.join(dirpath, fname)
            if os.path.islink(full) or not os.path.isfile(full):
                continue
            rel = os.path.relpath(full, root).replace("\\", "/")
            yield full, rel


def cmd_record(root: str, out_gz: str) -> None:
    count = 0
    with gzip.open(out_gz, "wt", encoding="utf-8") as gz:
        for full, rel in iter_sources(root):
            try:
                st = os.stat(full)
                sha = digest_file(full)
            except OSError:
                continue
            gz.write(f"{st.st_mtime_ns}\t{st.st_size}\t{sha}\t{rel}\n")
            count += 1
    print(f"Recorded timestamps for {count} source files -> {out_gz}")


def cmd_apply(root: str, in_gz: str) -> None:
    restored = 0
    with gzip.open(in_gz, "rt", encoding="utf-8") as gz:
        for line in gz:
            parts = line.rstrip("\n").split("\t", 3)
            if len(parts) != 4:
                continue
            mtime_ns_str, size_str, expected_sha, rel = parts
            full = os.path.join(root, rel.replace("/", os.sep))
            try:
                st = os.stat(full)
                if st.st_size != int(size_str):
                    continue
                if digest_file(full) != expected_sha:
                    continue
                mtime_ns = int(mtime_ns_str)
                os.utime(full, ns=(st.st_atime_ns, mtime_ns))
                restored += 1
            except OSError:
                continue
    print(f"Restored unchanged timestamps on {restored} source files")


def main() -> None:
    if len(sys.argv) != 4 or sys.argv[1] not in ("record", "apply"):
        sys.stderr.write(f"usage: {sys.argv[0]} <record|apply> <src_dir> <manifest.gz>\n")
        sys.exit(2)
    mode, src_dir, manifest = sys.argv[1], sys.argv[2], sys.argv[3]
    if mode == "record":
        cmd_record(src_dir, manifest)
    else:
        cmd_apply(src_dir, manifest)


if __name__ == "__main__":
    main()
