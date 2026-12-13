"""Writes the release archives and SHA256SUMS. Run by package_core.sh.

    python3 archive.py OUT_DIR DIST_DIR VERSION TARGET...

The same files give the same archive: entries are sorted, and their times,
owners and modes are fixed.
"""

from __future__ import annotations

import gzip
import hashlib
import io
import sys
import tarfile
import zipfile
from pathlib import Path
from typing import List, Tuple

#: 1980-01-01, the earliest time a zip can record.
EPOCH = 315532800

Entries = List[Tuple[str, bytes, int]]  # path in the archive, content, mode


def entries(dist: Path, target: str) -> Entries:
    core = dist / "core" / target
    interfaces = dist / "interfaces" / target
    windows = "-windows-" in target
    if windows:
        libraries = [("lib/comb_static.lib", 0o644), ("lib/comb.lib", 0o644), ("bin/comb.dll", 0o755)]
        stdio = "bin/comb-stdio.exe"
    else:
        shared = "libcomb.dylib" if target.endswith("-macos") else "libcomb.so"
        libraries = [("lib/libcomb.a", 0o644), (f"lib/{shared}", 0o755)]
        stdio = "bin/comb-stdio"
    wanted = [(core, name, mode) for name, mode in libraries]
    wanted += [
        (core, "include/comb.h", 0o644),
        (core, "lib/pkgconfig/comb.pc", 0o644),
        (interfaces, stdio, 0o755),
    ]
    found = []
    for base, name, mode in wanted:
        path = base / name
        if not path.is_file():
            sys.exit(f"error: {path} is missing")
        found.append((name, path.read_bytes(), mode))
    return sorted(found)


def write_tar_gz(path: Path, files: Entries) -> None:
    with open(path, "wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode="w", format=tarfile.USTAR_FORMAT) as archive:
                for name, content, mode in files:
                    entry = tarfile.TarInfo(name)
                    entry.size, entry.mode, entry.mtime = len(content), mode, EPOCH
                    archive.addfile(entry, io.BytesIO(content))


def write_zip(path: Path, files: Entries) -> None:
    with zipfile.ZipFile(path, "w") as archive:
        for name, content, mode in files:
            entry = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
            entry.create_system = 3  # Unix, so that the mode is honoured
            entry.external_attr = (0o100000 | mode) << 16
            entry.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(entry, content)


def main(out_dir: str, dist_dir: str, version: str, *targets: str) -> None:
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    sums = []
    for target in sorted(set(targets)):
        windows = "-windows-" in target
        path = out / f"comb-{version}-{target}.{'zip' if windows else 'tar.gz'}"
        (write_zip if windows else write_tar_gz)(path, entries(Path(dist_dir), target))
        sums.append(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n")
        print(f"built {path}")
    (out / "SHA256SUMS").write_bytes("".join(sums).encode("ascii"))
    print(f"built {out / 'SHA256SUMS'}")


if __name__ == "__main__":
    main(*sys.argv[1:])
