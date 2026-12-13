"""Writes the wheels and the sdist, using only the standard library.

pip calls build_wheel and build_sdist (PEP 517); both make files with no shared
library in them. scripts/wrappers/python/build.sh runs this file to make the
platform wheels as well:

    python3 build_backend.py OUT_DIR DIST_CORE_DIR TARGET...
"""

from __future__ import annotations

import base64
import gzip
import hashlib
import io
import re
import struct
import sys
import tarfile
import zipfile
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

#: The name on PyPI. The import name is always `comb`.
DIST_NAME = "libcomb"
SUMMARY = "Embedded engine for linked markdown notes, exposed through MCP"

ROOT = Path(__file__).resolve().parent
Files = Dict[str, Tuple[bytes, int]]  # path in the archive -> (content, mode)


def version() -> str:
    """The core's version. An sdist has no core beside it and records it."""
    if (ROOT / "PKG-INFO").exists():
        source, pattern = ROOT / "PKG-INFO", r"^Version: (\S+)"
    else:
        source, pattern = ROOT.parents[1] / "core" / "build.zig.zon", r'^\s*\.version\s*=\s*"([^"]+)"'
    match = re.search(pattern, source.read_text(encoding="utf-8"), re.MULTILINE)
    if not match:
        raise RuntimeError(f"no version in {source}")
    return match.group(1)


def metadata() -> bytes:
    headers = [
        "Metadata-Version: 2.1",
        f"Name: {DIST_NAME}",
        f"Version: {version()}",
        f"Summary: {SUMMARY}",
        "Requires-Python: >=3.9",
        "Classifier: Programming Language :: Python :: 3",
        "Classifier: Typing :: Typed",
        "Description-Content-Type: text/markdown",
    ]
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    return ("\n".join(headers) + "\n\n" + readme).encode("utf-8")


def package_files() -> Files:
    paths = sorted((ROOT / "comb").glob("*.py")) + [ROOT / "comb" / "py.typed"]
    return {f"comb/{path.name}": (path.read_bytes(), 0o644) for path in paths}


def write_wheel(out: Path, platform: str = "any", library: Optional[Path] = None) -> str:
    files = package_files()
    if library is not None:
        files[f"comb/{library.name}"] = (library.read_bytes(), 0o755)
    info = f"{DIST_NAME}-{version()}.dist-info"
    tag = f"py3-none-{platform}"
    wheel = (
        "Wheel-Version: 1.0\nGenerator: comb build_backend\n"
        f"Root-Is-Purelib: {'true' if library is None else 'false'}\nTag: {tag}\n"
    )
    files[f"{info}/METADATA"] = (metadata(), 0o644)
    files[f"{info}/WHEEL"] = (wheel.encode("ascii"), 0o644)

    record = []
    for name, (content, _) in files.items():
        digest = base64.urlsafe_b64encode(hashlib.sha256(content).digest()).rstrip(b"=")
        record.append(f"{name},sha256={digest.decode('ascii')},{len(content)}\n")
    record.append(f"{info}/RECORD,,\n")
    files[f"{info}/RECORD"] = ("".join(record).encode("utf-8"), 0o644)

    filename = f"{DIST_NAME}-{version()}-{tag}.whl"
    with zipfile.ZipFile(out / filename, "w") as archive:
        for name, (content, mode) in files.items():
            # A fixed date, so the same inputs give the same file.
            entry = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
            entry.create_system = 3  # Unix, so that the mode is honoured
            entry.external_attr = (0o100000 | mode) << 16
            entry.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(entry, content)
    return filename


def write_sdist(out: Path) -> str:
    stem = f"{DIST_NAME}-{version()}"
    files = package_files()
    for name in ("pyproject.toml", "build_backend.py", "README.md"):
        files[name] = ((ROOT / name).read_bytes(), 0o644)
    files["PKG-INFO"] = (metadata(), 0o644)
    filename = f"{stem}.tar.gz"
    with open(out / filename, "wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode="w", format=tarfile.PAX_FORMAT) as archive:
                for name, (content, mode) in sorted(files.items()):
                    entry = tarfile.TarInfo(f"{stem}/{name}")
                    entry.size, entry.mode = len(content), mode
                    archive.addfile(entry, io.BytesIO(content))
    return filename


def macos_minimum(library: Path) -> str:
    """The oldest macOS a 64-bit Mach-O file runs on, as a wheel tag has it."""
    data = library.read_bytes()
    if data[:4] != b"\xcf\xfa\xed\xfe":
        raise RuntimeError(f"{library} is not a 64-bit Mach-O file")
    offset = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, size = struct.unpack_from("<II", data, offset)
        # LC_BUILD_VERSION and LC_VERSION_MIN_MACOSX.
        field = {0x32: 12, 0x24: 8}.get(command)
        if field is not None:
            packed = struct.unpack_from("<I", data, offset + field)[0]
            major, minor = packed >> 16, (packed >> 8) & 0xFF
            # From macOS 11 on, pip only knows tags with a minor version of 0.
            return f"{major}_{0 if major >= 11 else minor}"
        offset += size
    raise RuntimeError(f"{library} does not say which macOS it needs")


def platform_library(dist_core: Path, target: str) -> Tuple[str, Path]:
    """The wheel platform tag and shared library of a target in targets.sh."""
    arch, system = target.split("-", 1)
    built = dist_core / target
    if system in ("linux-gnu", "linux-musl"):
        family = "manylinux_2_17" if system == "linux-gnu" else "musllinux_1_2"
        return f"{family}_{arch}", built / "lib" / "libcomb.so"
    if system == "macos":
        library = built / "lib" / "libcomb.dylib"
        machine = {"aarch64": "arm64", "x86_64": "x86_64"}[arch]
        return f"macosx_{macos_minimum(library)}_{machine}", library
    if system == "windows-gnu":
        machine = {"aarch64": "arm64", "x86_64": "amd64"}[arch]
        return f"win_{machine}", built / "bin" / "comb.dll"
    raise RuntimeError(f"no wheel platform is known for target {target}")


# The PEP 517 hooks.


def build_wheel(wheel_directory: str, config_settings: Any = None, metadata_directory: Any = None) -> str:
    return write_wheel(Path(wheel_directory))


def build_sdist(sdist_directory: str, config_settings: Any = None) -> str:
    return write_sdist(Path(sdist_directory))


def main(out_dir: str, dist_core: str, *targets: str) -> None:
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    names = [write_sdist(out), write_wheel(out)]
    for target in targets:
        platform, library = platform_library(Path(dist_core), target)
        names.append(write_wheel(out, platform, library))
    for name in names:
        print(f"built {out / name}")


if __name__ == "__main__":
    main(*sys.argv[1:])
