"""Notes that cross every cap in the reference. Too large to commit as files.

Each function returns ``{key: body}``. ``python3 generate.py OUTDIR`` writes them all
to disk, for backend tests that want a real directory.
"""

from __future__ import annotations

import sys
from pathlib import Path


def listing() -> dict[str, str]:
    """205 notes in one directory, 41 in another, and a tree five levels deep."""
    notes = {
        f"many/note-{i:03}.md": f"---\ntags: [bulk]\n---\nshared term number {i}\n"
        for i in range(205)
    }
    for i in range(41):
        notes[f"batch/item-{i:02}.md"] = f"item {i}\n"
    notes["many/sub/inner.md"] = "a directory takes one of the 200 entries\n"
    notes["deep/one/two/three/four.md"] = "bottom\n"
    notes["deep/top.md"] = "top\n"
    return notes


def links() -> dict[str, str]:
    """201 backlinks, 501 unresolved links, 101 ambiguous links."""
    notes = {"hub.md": "the hub\n"}
    for i in range(201):
        notes[f"spokes/spoke-{i:03}.md"] = "see [[hub]]\n"
    notes["broken.md"] = "".join(f"[[ghost-{i:03}]]\n" for i in range(501))
    for i in range(101):
        notes[f"left/dup-{i:03}.md"] = "left\n"
        notes[f"right/dup-{i:03}.md"] = "right\n"
    notes["picker.md"] = "".join(f"[[dup-{i:03}]]\n" for i in range(101))
    return notes


def _lines(chars: int) -> str:
    """Exactly `chars` characters of 100-character lines, ending without a newline."""
    text = ("x" * 99 + "\n") * (chars // 100 + 1)
    return text[: chars - 1] + "y"


def body() -> dict[str, str]:
    """Bodies at and over 60,000 characters."""
    return {
        "exact.md": _lines(60_000),
        "over.md": _lines(60_250),
        "one-line.md": "é" * 60_010,
        "section.md": "# Small\n\nshort\n\n# Big\n\n" + _lines(60_500),
    }


def total() -> dict[str, str]:
    """Five notes whose bodies add up to more than 200,000 characters."""
    sizes = {"a": 39_000, "b": 45_000, "c": 41_000, "d": 44_000, "e": 43_000}
    return {f"heavy/{name}.md": _lines(size) for name, size in sizes.items()}


def outline() -> dict[str, str]:
    """301 headings, and more than 30 distinct names for the error listing."""
    return {
        "headings.md": "".join(f"## Heading {i:03}\n\ntext\n\n" for i in range(301)),
        "thirty.md": "".join(f"## Part {i:02}\n\ntext\n\n" for i in range(30)),
        "thirty-one.md": "".join(f"## Part {i:02}\n\ntext\n\n" for i in range(31)),
        "hits.md": "needle " * 40 + "\n",
        "snippets.md": " ".join(
            f"{word} " + "filler " * 40 for word in ["needle", "thread", "needle", "thread"]
        )
        + "\n",
    }


GROUPS = {"listing": listing, "links": links, "body": body, "total": total, "outline": outline}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: generate.py OUTDIR")
    for group, make in GROUPS.items():
        for key, text in make().items():
            path = Path(sys.argv[1]) / group / key
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
