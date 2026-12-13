"""Uploads the files in a directory to PyPI. Run it through publish.sh.

PyPI's upload API is one multipart POST per file, so the standard library is
enough and twine is not needed.
"""

from __future__ import annotations

import argparse
import base64
import email.parser
import hashlib
import os
import sys
import tarfile
import urllib.error
import urllib.request
import uuid
import zipfile
from pathlib import Path
from typing import List, Tuple

PYPI = "https://upload.pypi.org/legacy/"
Fields = List[Tuple[str, str]]


def read_metadata(path: Path) -> bytes:
    if path.suffix == ".whl":
        with zipfile.ZipFile(path) as wheel:
            name = next(n for n in wheel.namelist() if n.endswith(".dist-info/METADATA"))
            return wheel.read(name)
    with tarfile.open(path) as sdist:
        member = sdist.extractfile(path.name[: -len(".tar.gz")] + "/PKG-INFO")
        assert member is not None
        return member.read()


def form_fields(path: Path) -> Fields:
    message = email.parser.BytesParser().parsebytes(read_metadata(path))
    wheel = path.suffix == ".whl"
    fields = [
        (":action", "file_upload"),
        ("protocol_version", "1"),
        ("filetype", "bdist_wheel" if wheel else "sdist"),
        ("pyversion", "py3" if wheel else "source"),
        ("sha256_digest", hashlib.sha256(path.read_bytes()).hexdigest()),
        ("description", message.get_payload(decode=True).decode("utf-8")),
    ]
    for header, value in message.items():
        key = "classifiers" if header == "Classifier" else header.lower().replace("-", "_")
        fields.append((key, value))
    return fields


def upload(url: str, token: str, path: Path, fields: Fields) -> None:
    boundary = uuid.uuid4().hex
    body = bytearray()
    for key, value in fields:
        body += f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"\r\n\r\n'.encode()
        body += value.encode("utf-8") + b"\r\n"
    body += (
        f'--{boundary}\r\nContent-Disposition: form-data; name="content"; '
        f'filename="{path.name}"\r\nContent-Type: application/octet-stream\r\n\r\n'
    ).encode()
    body += path.read_bytes() + f"\r\n--{boundary}--\r\n".encode()
    credentials = base64.b64encode(f"__token__:{token}".encode()).decode("ascii")
    request = urllib.request.Request(
        url,
        data=bytes(body),
        headers={
            "Authorization": f"Basic {credentials}",
            "Content-Type": f"multipart/form-data; boundary={boundary}",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=300):
            pass
    except urllib.error.HTTPError as error:
        detail = error.read().decode("utf-8", "replace")[:2000]
        sys.exit(f"upload of {path.name} failed: {error.code} {error.reason}\n{detail}")


def main() -> None:
    parser = argparse.ArgumentParser(prog="publish.sh", description="Upload to PyPI.")
    parser.add_argument("directory", type=Path, help=argparse.SUPPRESS)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--upload", action="store_true", help="really upload")
    mode.add_argument("--dry-run", action="store_true", help="check and list only (default)")
    parser.add_argument("--repository-url", default=PYPI)
    args = parser.parse_args()

    files = sorted(args.directory.glob("*.tar.gz")) + sorted(args.directory.glob("*.whl"))
    if not files:
        sys.exit(f"nothing to upload in {args.directory}; run build.sh first")
    forms = [(path, form_fields(path)) for path in files]
    releases = {(dict(fields)["name"], dict(fields)["version"]) for _, fields in forms}
    if len(releases) != 1:
        sys.exit(f"the files are from more than one release: {sorted(releases)}")
    token = os.environ.get("PYPI_TOKEN", "")
    if args.upload and not token:
        sys.exit("set PYPI_TOKEN to an API token")

    name, version = releases.pop()
    print(f"{name} {version} -> {args.repository_url}")
    for path, fields in forms:
        print(f"  {path.name}  {path.stat().st_size / 1e6:.2f} MB")
        if args.upload:
            upload(args.repository_url, token, path, fields)
    print("uploaded" if args.upload else "dry run: nothing was uploaded (pass --upload)")


if __name__ == "__main__":
    main()
