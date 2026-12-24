#!/usr/bin/env python3
# PlanEngine: Microsoft Project XML plans in Swift
# Copyright (c) 2026 Ashley Baksa. MIT licence; see LICENSE.
"""Packs and unpacks what Microsoft Project saved (docs/CONFORMANCE.md, section 2).

    python3 Tools/conformance/results.py unpack    # archives -> folders, only what changed
    python3 Tools/conformance/results.py pack      # folders -> archives, only what changed

The results are some 190 MB of XML that compress to a few MB, so the repository holds
Conformance/archives, one archive for each folder and case family. Git ignores the folders
they unpack to: Conformance/project, Conformance/opened and Conformance/probes/project.
The tests unpack them. After adding or changing results, pack them and commit the archives.
"""

import collections
import fcntl
import hashlib
import io
import json
import lzma
import os
import sys
import tarfile

ROOT = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "Conformance")
ARCHIVES = os.path.join(ROOT, "archives")
FOLDERS = {"project": "project", "opened": "opened", "probes": os.path.join("probes", "project")}
STAMP = ".unpacked.json"  # In each folder: for each archive, its digest and that of the files it holds.


def digest(data):
    return hashlib.sha256(data).hexdigest()


def contents(files):
    """One digest for the names and contents of these files."""
    return digest("".join(f"{name} {digest(data)}\n" for name, data in sorted(files.items())).encode())


def family(name):
    """H-101.xml is of H; run-log-2.txt of run."""
    return name.split("-")[0]


def loose(folder):
    """The files in a folder, by family."""
    out = collections.defaultdict(dict)
    for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        path = os.path.join(folder, name)
        if not name.startswith(".") and os.path.isfile(path):
            with open(path, "rb") as f:
                out[family(name)][name] = f.read()
    return out


def archives(kind):
    """The archives of a folder, by family."""
    names = [n for n in sorted(os.listdir(ARCHIVES)) if n.startswith(kind + "-") and n.endswith(".tar.xz")]
    return {n[len(kind) + 1:-len(".tar.xz")]: os.path.join(ARCHIVES, n) for n in names}


def read_archive(data):
    files = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:xz") as tar:
        for member in tar:
            if not member.isfile() or os.path.basename(member.name) != member.name or member.name.startswith("."):
                sys.exit(f"Unexpected entry in an archive: {member.name}")
            files[member.name] = tar.extractfile(member).read()
    return files


def write_archive(path, files):
    """The same files always give the same archive: no dates, owners or order of the disk."""
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for name, data in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    packed = lzma.compress(raw.getvalue(), preset=9 | lzma.PRESET_EXTREME)
    write(path, packed)
    return packed


def write(path, data):
    """Never leaves half a file behind."""
    with open(path + ".new", "wb") as f:
        f.write(data)
    os.replace(path + ".new", path)


def read_stamp(folder):
    try:
        with open(os.path.join(folder, STAMP), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def write_stamp(folder, stamp):
    write(os.path.join(folder, STAMP), json.dumps(stamp, indent=1, sort_keys=True).encode())


def unpack():
    for kind, place in FOLDERS.items():
        folder = os.path.join(ROOT, place)
        os.makedirs(folder, exist_ok=True)
        stamp, packed = read_stamp(folder), {}
        for name, path in archives(kind).items():
            with open(path, "rb") as f:
                packed[name] = f.read()
        changed = [n for n, data in packed.items() if stamp.get(n, {}).get("archive") != digest(data)]
        gone = [n for n in stamp if n not in packed]
        here = loose(folder)
        waiting = [n for n, files in here.items() if n not in changed + gone and stamp.get(n, {}).get("files") != contents(files)]
        if waiting:
            print(f"Not packed yet: {', '.join(waiting)} in Conformance/{place} (Tools/conformance/results.py pack)")
        if not changed and not gone:
            continue
        for name in changed + gone:
            files = read_archive(packed[name]) if name in packed else {}
            mine = here.get(name, {})
            # Results someone put here and hasn't packed are not to be lost.
            if mine and contents(mine) not in (stamp.get(name, {}).get("files"), contents(files)):
                sys.exit(f"Conformance/{place} has {name} results that are not in Conformance/archives, which changed too. "
                         "Move them away, unpack, put them back and pack.")
            for old in set(mine) - set(files):
                os.remove(os.path.join(folder, old))
            for new, data in files.items():
                if mine.get(new) != data:
                    write(os.path.join(folder, new), data)
            stamp.pop(name, None)
            if files:
                stamp[name] = {"archive": digest(packed[name]), "files": contents(files)}
        write_stamp(folder, stamp)
        print(f"Unpacked {', '.join(changed + gone)} in Conformance/{place}")


def pack():
    os.makedirs(ARCHIVES, exist_ok=True)
    for kind, place in FOLDERS.items():
        stamp = read_stamp(os.path.join(ROOT, place))
        for name, path in archives(kind).items():
            with open(path, "rb") as f:
                if stamp.get(name, {}).get("archive") != digest(f.read()):
                    sys.exit(f"Unpack first: {os.path.basename(path)} is not what is in Conformance/{place}.")
    for kind, place in FOLDERS.items():
        folder = os.path.join(ROOT, place)
        stamp, here, had = read_stamp(folder), loose(folder), archives(kind)
        for name, files in here.items():
            if name in had and stamp.get(name, {}).get("files") == contents(files):
                continue
            path = os.path.join(ARCHIVES, f"{kind}-{name}.tar.xz")
            data = write_archive(path, files)
            stamp[name] = {"archive": digest(data), "files": contents(files)}
            print(f"{os.path.relpath(path, ROOT)}: {len(files)} files, {len(data) // 1024} KB")
        for name in set(had) - set(here):
            os.remove(had[name])
            stamp.pop(name, None)
            print(f"{os.path.relpath(had[name], ROOT)}: removed")
        if os.path.isdir(folder):
            write_stamp(folder, stamp)


def main():
    if sys.argv[1:] not in (["pack"], ["unpack"]):
        sys.exit(__doc__)
    if sys.argv[1] == "unpack" and not os.path.isdir(ARCHIVES):
        sys.exit("Conformance/archives is missing.")
    # Two test processes may want to unpack at once.
    os.makedirs(ARCHIVES, exist_ok=True)
    lock = os.open(ARCHIVES, os.O_RDONLY)
    fcntl.flock(lock, fcntl.LOCK_EX)
    (pack if sys.argv[1] == "pack" else unpack)()


if __name__ == "__main__":
    main()
