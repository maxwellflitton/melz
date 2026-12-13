#!/usr/bin/env python3
"""Write tools.json, tools.read_only.json and the reference-derived conformance cases.

    <reference venv>/bin/python generate.py            # regenerate
    <reference venv>/bin/python generate.py --verify   # check the committed files

The reference package (vault_mcp) must be importable; nothing is written to its repo.
--verify also works with a bare python3, but then skips the comparison with the reference.
Hand-written case files are never touched.
"""

from __future__ import annotations

import sys

sys.dont_write_bytecode = True  # keep __pycache__ out of this repo and the reference's

import asyncio
import importlib.util
import json
import os
import tempfile
from datetime import UTC, datetime, timedelta
from pathlib import Path

CONFORMANCE = Path(__file__).resolve().parent.parent
CASES = CONFORMANCE / "cases"
VAULTS = CONFORMANCE.parent / "fixtures" / "vaults"

# Every case file this script owns. Anything else in cases/ is hand-written.
HAND_WRITTEN = {
    "arguments.json",
    "delete_note.json",
    "protocol.json",
    "read_only.json",
    "write_note.json",
}

READ_TOOLS = [
    "browse",
    "get_note",
    "get_outline",
    "get_notes",
    "backlinks",
    "search",
    "search_meta",
    "recent_changes",
    "link_report",
]
WRITE_TOOLS = ["write_note", "delete_note"]

# The only edits to the reference's descriptions: the engine has no git history.
_OLD_NOTE = "`modified` is the note's last change: its git\ncommit date when known, else the file's mtime."
DESCRIPTION_CHANGES = {
    "browse": (
        _OLD_NOTE,
        "`modified` is the note's last change: the\nmodified time the storage backend reports.",
    ),
    "get_note": (
        "`modified` is the note's last change: its git commit date when known, else the\nfile's mtime.",
        "`modified` is the note's last change: the modified time the storage backend\nreports.",
    ),
    "get_notes": (
        "`modified` is the note's last change: its git commit date when known, else the file's\nmtime.",
        "`modified` is the note's last change: the modified time the storage backend\nreports.",
    ),
    "recent_changes": (
        "Dates are git commit dates when\navailable, else file mtimes, so a redeploy without edits does not bump anything.",
        "Dates are the modified times the\nstorage backend reports.",
    ),
}

WRITE_DOC = """Create or replace one note at a vault-relative path, which must end in `.md`.

`content` is the whole note, frontmatter included, and is stored exactly as given: it
replaces the previous text and is never merged or appended. get_note returns frontmatter
apart from the body, so put the `---` block back when rewriting a note, and never write back
a body that was cut with a `[truncated: N more chars]` marker.

Omit `expected_version` to create the note or overwrite it unconditionally. Pass the
`version` an earlier write_note returned to write only if the note is unchanged since. If it
has changed or is gone, nothing is written and the call returns an error naming the current
version: read the note again, reapply your edit, and retry with that version. Returns `path`,
the new `version`, and `created` (true if the note did not exist).
"""

DELETE_DOC = """Delete the note at a vault-relative path, which must end in `.md`.

Links to it are not rewritten; they become unresolved, so check backlinks first. Omit
`expected_version` to delete unconditionally. Pass the `version` an earlier write_note
returned to delete only if the note is unchanged since; if it has changed, nothing is deleted
and the call returns an error naming the current version. Deleting a note that does not exist
is an error. Returns `path` and `deleted`.
"""

# -- fixtures ------------------------------------------------------------------------------

_EPOCH = datetime(1970, 1, 1, tzinfo=UTC)


def ns(iso: str, extra_ns: int = 0) -> int:
    delta = datetime.fromisoformat(iso) - _EPOCH
    return (delta // timedelta(microseconds=1)) * 1000 + extra_ns


BASIC_TIMES = {
    "index.md": ns("2001-01-15T12:00:00+00:00"),
    "journal/monday.md": ns("2026-09-21T08:30:00+00:00"),
    "math/determinants.md": ns("2026-09-20T00:00:00+00:00"),
    "math/eigenvalues.md": ns("2026-09-20T09:00:00+00:00"),
    "math/matrices.md": ns("2026-09-20T09:00:00+00:00"),  # a tie: ordered by path
    "projects/comb.md": ns("2100-01-01T00:00:00+00:00"),  # always inside a relative `since`
    "projects/ideas/parser.md": ns("2026-09-19T23:59:59+00:00", 123_456_789),
}


def vault(name: str) -> dict[str, str]:
    root = VAULTS / name
    keys = sorted(p.relative_to(root).as_posix() for p in root.rglob("*.md"))
    return {k: (root / k).read_bytes().decode("utf-8") for k in keys}


def limit_vaults():
    spec = importlib.util.spec_from_file_location("limits_vault", VAULTS / "limits" / "generate.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def seeded(notes: dict[str, str], times: dict[str, int] | None = None) -> list[dict]:
    """The memory backend's note list, in key order."""
    base = ns("2026-01-01T00:00:00+00:00")
    return [
        {"key": key, "body": notes[key], "modified": (times or {}).get(key, base + i * 10**9)}
        for i, key in enumerate(sorted(notes))
    ]


# -- the case list: (file, title, notes, [(tool, arguments)]) ---------------------------------


def case_groups():
    basic = seeded(vault("basic"), BASIC_TIMES)
    links = seeded(vault("links"))
    limits = {name: seeded(make()) for name, make in limit_vaults().GROUPS.items()}

    def calls(tool, *arguments):
        return [(tool, a) for a in arguments]

    yield "browse_basic", "browse: listings, depth and paths", basic, calls(
        "browse",
        {},
        {"path": ""},
        {"path": "math"},
        {"path": "/math"},
        {"path": "math/"},
        {"path": "./projects//ideas"},
        {"path": "projects\\ideas"},
        {"depth": 2},
        {"depth": 3},
        {"depth": 0},
        {"depth": -5},
        {"depth": 99},
        {"depth": "2"},
        {"depth": 2.0},
        {"unknown_argument": 1},
        {"path": "nope"},
        {"path": "index.md"},
        {"path": "../math"},
        {"path": ".obsidian"},
    )
    yield "get_note_basic", "get_note: whole notes, sections and errors", basic, calls(
        "get_note",
        {"path": "index.md"},
        {"path": "index"},
        {"path": "math/eigenvalues"},
        {"path": "math/determinants.md"},
        {"path": "math/matrices"},
        {"path": "projects/comb"},
        {"path": "projects/ideas/parser"},
        {"path": "journal/monday"},
        {"path": "math//./matrices"},
        {"path": "math/eigenvalues", "section": None},
        {"path": "math/eigenvalues", "section": "Definition"},
        {"path": "math/eigenvalues", "section": "  ## definition "},
        {"path": "math/eigenvalues", "section": "definition-1"},
        {"path": "math/eigenvalues", "section": "worked example"},
        {"path": "math/eigenvalues", "section": "characteristic-equation"},
        {"path": "math/eigenvalues", "section": "Eigenvalues"},
        {"path": "math/eigenvalues", "section": "Proof"},
        {"path": "math/eigenvalues", "section": ""},
        {"path": "projects/ideas/parser", "section": "Anything"},
        {"path": "eigenvalues"},
        {"path": "Math/matrices"},
        {"path": "math"},
        {"path": ""},
        {"path": "../index"},
        {"path": "/etc/passwd"},
        {"path": "nope", "section": "Definition"},
    )
    yield "get_outline_basic", "get_outline: headings, anchors and sizes", basic, calls(
        "get_outline",
        {"path": "math/eigenvalues"},
        {"path": "math/eigenvalues.md"},
        {"path": "math/matrices"},
        {"path": "math/determinants"},
        {"path": "projects/comb"},
        {"path": "projects/ideas/parser"},
        {"path": "nope"},
    )
    yield "get_notes_basic", "get_notes: a directory at a time", basic, calls(
        "get_notes",
        {"path": "math"},
        {"path": "math/", "include_body": False},
        {"path": "math", "include_body": "false"},
        {"path": "math", "max_notes": 2},
        {"path": "math", "max_notes": 3},
        {"path": "math", "max_notes": 0},
        {"path": "math", "max_notes": "2"},
        {"path": ""},
        {"path": "projects"},
        {"path": "nope"},
        {"path": "math/matrices"},
        {"path": "../math"},
    )
    yield "backlinks_basic", "backlinks: including a cycle", basic, calls(
        "backlinks",
        {"path": "math/eigenvalues"},
        {"path": "math/determinants.md"},
        {"path": "math/matrices"},
        {"path": "index"},
        {"path": "journal/monday"},
        {"path": "nope"},
    )
    yield "search_basic", "search: terms, ranking, scope and limits", basic, calls(
        "search",
        {"query": "matrix"},
        {"query": "MATRIX"},
        {"query": "matrix vector"},
        {"query": "matrix matrix"},
        {"query": "eigen"},
        {"query": "linear-algebra"},
        {"query": "comb"},
        {"query": "characters:"},
        {"query": "zebra"},
        {"query": "matrix", "path": "math"},
        {"query": "matrix", "path": "math/matrices"},
        {"query": "matrix", "path": "math/matrices.md"},
        {"query": "matrix", "limit": 1},
        {"query": "matrix", "limit": 0},
        {"query": "matrix", "limit": "2"},
        {"query": ""},
        {"query": "   "},
        {"query": "matrix", "path": "nope"},
        {"query": "matrix", "path": "../math"},
        {"query": "matrix", "path": "/etc"},
    )
    yield "search_meta_basic", "search_meta: tags, fields and errors", basic, calls(
        "search_meta",
        {"tag": "math"},
        {"tag": "#Math"},
        {"tag": "math/linear-algebra"},
        {"tag": "zig"},
        {"tag": "linear-algebra"},
        {"field": "status"},
        {"field": "Status", "value": "LEARNING"},
        {"field": "status", "value": "draft"},
        {"field": "priority", "value": "2"},
        {"field": "title", "value": "matrices"},
        {"field": "absent"},
        {"tag": "math", "path": "math"},
        {"tag": "math", "path": "math/determinants"},
        {"tag": "math", "limit": 1},
        {"tag": "math", "limit": -1},
        {},
        {"tag": "math", "field": "status"},
        {"tag": "math", "value": "x"},
        {"value": "x"},
        {"tag": "#"},
        {"tag": "  "},
        {"tag": "math", "path": "nope"},
    )
    yield "recent_changes_basic", "recent_changes: order, since and scope", basic, calls(
        "recent_changes",
        {},
        {"since": None},
        {"since": "2026-09-20"},
        {"since": "2026-09-20T09:00:00Z"},
        {"since": "2026-09-20T11:00:00+02:00"},
        {"since": "2026-09-20T09:00:00"},
        {"since": "2026-09-20 09:00:01"},
        {"since": " 2026-09-21 "},
        {"since": "2026-09-19T23:59:59.123456Z"},
        {"since": "2026-09-19T23:59:59.123457Z"},
        {"since": "2101-01-01"},
        {"since": "24h"},
        {"since": "7D"},
        {"since": "2w"},
        {"path": "math"},
        {"path": "math/matrices"},
        {"limit": 2},
        {"limit": 0},
        {"limit": "3"},
        {"since": "yesterday"},
        {"since": "5m"},
        {"since": "2026-13-01"},
        {"since": ""},
        {"path": "nope"},
    )
    yield "link_report_basic", "link_report: a mostly tidy vault", basic, calls(
        "link_report", {}, {"path": "math"}, {"path": "journal"}
    )
    yield "link_report_links", "link_report: unresolved, orphaned and ambiguous", links, calls(
        "link_report",
        {},
        {"path": "b"},
        {"path": "b/c"},
        {"path": "unresolved"},
        {"path": "orphan.md"},
        {"limit": 1},
        {"limit": 0},
        {"limit": "2"},
        {"path": "nope"},
        {"path": "../b"},
    )
    yield "get_note_links", "get_note: how links resolve", links, calls(
        "get_note",
        {"path": "start"},
        {"path": "b/near"},
        {"path": "b/c/near"},
        {"path": "unresolved"},
        {"path": "code"},
        {"path": "aliased"},
        {"path": "orphan"},
    ) + [("backlinks", {"path": p}) for p in ("a/topic", "b/topic", "b/c/topic", "orphan", "start")] + calls(
        "search_meta", {"tag": "fencedtag"}, {"tag": "inlinetag"}, {"tag": "mathtag"}, {"tag": "123"}, {"tag": "b"}
    )

    hidden = seeded(
        {
            "seen.md": "[[secret]] and [[diagram.png]] word\n",
            ".obsidian/secret.md": "word [[seen]]\n",
            "notes/.draft.md": "word [[seen]]\n",
            "assets/diagram.png": "word",
            "notes/upper.MD": "word",
        }
    )
    yield "hidden_keys", "keys that are not notes: dot segments and other extensions", hidden, [
        ("browse", {"depth": 3}),
        ("browse", {"path": "assets"}),
        ("browse", {"path": "notes"}),
        ("get_note", {"path": "seen"}),
        ("get_note", {"path": ".obsidian/secret"}),
        ("search", {"query": "word"}),
        ("recent_changes", {}),
        ("link_report", {}),
    ]

    yield "limits_listing", "caps: listings, result limits and clamps", limits["listing"], [
        ("browse", {"path": "many"}),
        ("browse", {"path": "", "depth": 9}),
        ("get_notes", {"path": "many"}),
        ("get_notes", {"path": "batch"}),
        ("get_notes", {"path": "batch", "max_notes": 999}),
        ("search", {"query": "shared"}),
        ("search", {"query": "shared", "limit": 999}),
        ("search_meta", {"tag": "bulk"}),
        ("search_meta", {"tag": "bulk", "limit": 999}),
        ("recent_changes", {}),
        ("recent_changes", {"limit": 999}),
        ("link_report", {}),
        ("link_report", {"limit": 999}),
    ]
    yield "limits_links", "caps: backlinks and link_report rows", limits["links"], [
        ("backlinks", {"path": "hub"}),
        ("get_note", {"path": "hub"}),
        ("link_report", {}),
        ("link_report", {"limit": 999}),
    ]
    yield "limits_body", "caps: 60,000-character bodies", limits["body"], calls(
        "get_note",
        {"path": "exact"},
        {"path": "over"},
        {"path": "one-line"},
        {"path": "section", "section": "Big"},
        {"path": "section", "section": "Small"},
    )
    yield "limits_total", "caps: 200,000 characters across get_notes", limits["total"], calls(
        "get_notes", {"path": "heavy"}
    )
    yield "limits_outline", "caps: headings, anchor lists, search scores and snippets", limits["outline"], [
        ("get_outline", {"path": "headings"}),
        ("get_note", {"path": "thirty", "section": "Missing"}),
        ("get_note", {"path": "thirty-one", "section": "Missing"}),
        ("search", {"query": "needle", "path": "hits"}),
        ("search", {"query": "needle thread", "path": "snippets"}),
    ]


# -- running the reference -----------------------------------------------------------------


def make_server():
    os.environ["VAULT_MCP_SKIP_APP_INIT"] = "1"
    from mcp.server.mcpserver import MCPServer
    from vault_mcp.tools import register_tools

    class Holder:
        current = None

    holder = Holder()
    server = MCPServer("reference", log_level="CRITICAL")
    register_tools(server, holder)
    return server, holder


def aliases_of(note) -> set[str]:
    """A note's aliases, lower-cased. Nested lists and maps are not aliases."""
    value = note.frontmatter.get("aliases")
    items = value if isinstance(value, list) else [value]
    names = {str(v).strip().lower() for v in items if v is not None and not isinstance(v, (list, dict))}
    return names - {""}


def index_class():
    """The reference's index plus the one rule it lacks: a bare link target that
    matches no file name is looked up in the notes' aliases."""
    from vault_mcp.index import VaultIndex

    class AliasIndex(VaultIndex):
        by_alias = None

        def _stem_candidates(self, target: str) -> list[str]:
            found = super()._stem_candidates(target)
            if found or "/" in target:
                return found
            if self.by_alias is None:  # first called once every note is in
                self.by_alias = {}
                for path, note in self.notes.items():
                    for alias in aliases_of(note):
                        self.by_alias.setdefault(alias, []).append(path)
            return self.by_alias.get(target.lower(), [])

    return AliasIndex


def build_index(notes: list[dict], root: Path):
    from vault_mcp.config import Settings
    from vault_mcp.dates import NoteChange

    for note in notes:
        path = root / note["key"]
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(note["body"].encode("utf-8"))
    index = index_class().build(Settings.for_tests(root))
    visible = [
        n["key"]
        for n in notes
        if n["key"].endswith(".md") and not any(s.startswith(".") for s in n["key"].split("/"))
    ]
    assert sorted(index.notes) == visible, "the reference skipped a note"
    index.modified = {
        n["key"]: NoteChange(_EPOCH + timedelta(microseconds=n["modified"] // 1000), "mtime")
        for n in notes
        if n["key"] in index.notes
    }
    return index


async def call_reference(server, name: str, arguments: dict) -> dict:
    from mcp.server.mcpserver.exceptions import ToolError, UnexpectedToolError

    try:
        result = await server.call_tool(name, arguments)
    except UnexpectedToolError:
        raise
    except ToolError as exc:
        return {"content": [{"type": "text", "text": str(exc)}], "isError": True}
    structured = result.structured_content
    since = str(arguments.get("since") or "").strip().lower()
    if name == "recent_changes" and since[-1:] in ("h", "d", "w"):
        structured["since"] = "{{since}}"  # depends on the clock
    return {
        "content": [{"type": "text", "text": "{{structured}}"}],
        "structuredContent": structured,
        "isError": False,
    }


def request(request_id: int, method: str, params: dict | None = None) -> dict:
    message = {"jsonrpc": "2.0", "id": request_id, "method": method}
    if params is not None:
        message["params"] = params
    return message


def response(request_id: int, result: dict) -> dict:
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def dump(value) -> str:
    return json.dumps(value, indent=1, ensure_ascii=False) + "\n"


async def tool_definitions(server) -> list[dict]:
    """The reference's read tools as it emits them, then the two write tools."""
    from mcp.server.mcpserver import MCPServer

    def write_note(path: str, content: str, expected_version: str | None = None):
        pass

    def delete_note(path: str, expected_version: str | None = None):
        pass

    writer = MCPServer("writes", log_level="CRITICAL")
    writer.tool(name="write_note", description=WRITE_DOC, structured_output=False)(write_note)
    writer.tool(name="delete_note", description=DELETE_DOC, structured_output=False)(delete_note)

    emitted = {t.name: t for s in (server, writer) for t in await s.list_tools()}
    assert set(emitted) == set(READ_TOOLS + WRITE_TOOLS + ["sync_vault"]), sorted(emitted)
    tools = []
    # The reference's registration order, then the write tools.
    for name in [n for n in emitted if n != "sync_vault"]:
        tool = emitted[name]
        description = tool.description
        if name in DESCRIPTION_CHANGES:
            old, new = DESCRIPTION_CHANGES[name]
            assert description.count(old) == 1, f"{name}: description changed upstream"
            description = description.replace(old, new)
        assert "git" not in description, name
        tools.append({"name": name, "description": description, "inputSchema": tool.input_schema})
    assert [t["name"] for t in tools] == READ_TOOLS + WRITE_TOOLS
    return tools


async def generate() -> dict[Path, str]:
    server, holder = make_server()
    tools = await tool_definitions(server)
    read_only = [t for t in tools if t["name"] not in WRITE_TOOLS]
    files = {
        CONFORMANCE / "tools.json": dump({"tools": tools}),
        CONFORMANCE / "tools.read_only.json": dump({"tools": read_only}),
    }

    for file, is_read_only, listed in (
        ("tools_list", False, tools),
        ("tools_list_read_only", True, read_only),
    ):
        config = {"backend": "memory", "notes": [], "read_only": is_read_only}
        step = {"request": request(1, "tools/list"), "response": response(1, {"tools": listed})}
        files[CASES / f"{file}.json"] = dump(
            {"name": file.replace("_", " "), "config": config, "steps": [step]}
        )

    for file, title, notes, calls in case_groups():
        with tempfile.TemporaryDirectory() as tmp:
            holder.current = build_index(notes, Path(tmp))
            steps = []
            for i, (tool, arguments) in enumerate(calls, 1):
                params = {"name": tool, "arguments": arguments}
                result = await call_reference(server, tool, arguments)
                steps.append(
                    {"request": request(i, "tools/call", params), "response": response(i, result)}
                )
        config = {"backend": "memory", "notes": notes}
        files[CASES / f"{file}.json"] = dump({"name": title, "config": config, "steps": steps})
    return files


# -- verification --------------------------------------------------------------------------


def check_cases() -> list[str]:
    """Every case file parses, has the documented shape, and every tool is exercised."""
    problems: list[str] = []
    exercised: set[str] = set()
    paths = sorted(CASES.glob("*.json"))
    if not paths:
        return ["cases/ is empty"]
    for path in paths:
        try:
            case = json.loads(path.read_text(encoding="utf-8"))
            assert set(case) == {"name", "config", "steps"}, "top-level keys"
            assert case["config"]["backend"] == "memory", "backend"
            keys = [n["key"] for n in case["config"]["notes"]]
            assert len(keys) == len(set(keys)), "duplicate note key"
            assert case["steps"], "no steps"
            for step in case["steps"]:
                assert set(step) == {"request", "response"}, "step keys"
                req, res = step["request"], step["response"]
                if res is None:
                    assert "id" not in req, "null response to a request"
                else:
                    assert res["id"] == req["id"], "id mismatch"
                    assert ("result" in res) != ("error" in res), "result xor error"
                if req["method"] == "tools/call" and res and "result" in res:
                    exercised.add(req["params"]["name"])
        except (AssertionError, KeyError, TypeError, ValueError) as exc:
            problems.append(f"{path.name}: {exc!r}")
    problems += [f"no case calls {t}" for t in READ_TOOLS + WRITE_TOOLS if t not in exercised]
    problems += [f"missing hand-written {n}" for n in HAND_WRITTEN if not (CASES / n).exists()]
    return problems


def main() -> int:
    verify = sys.argv[1:] == ["--verify"]
    if sys.argv[1:] and not verify:
        print(__doc__, file=sys.stderr)
        return 2
    have_reference = bool(importlib.util.find_spec("vault_mcp") and importlib.util.find_spec("mcp"))
    if not have_reference and not verify:
        print("vault_mcp is not importable; run with the reference venv's python", file=sys.stderr)
        return 1

    files = asyncio.run(generate()) if have_reference else {}
    if not verify:
        CASES.mkdir(exist_ok=True)
        for path, text in files.items():
            path.write_bytes(text.encode("utf-8"))
        print(f"wrote {len(files)} files")

    problems = check_cases()
    if verify:
        for path, text in files.items():
            if not path.exists() or path.read_bytes() != text.encode("utf-8"):
                problems.append(f"{path.name}: differs from a fresh generation")
        generated = {p.name for p in files} | HAND_WRITTEN
        if files:
            problems += [f"stray file {p.name}" for p in CASES.glob("*.json") if p.name not in generated]
        else:
            print("note: vault_mcp not importable, skipped the comparison with the reference")
    for problem in problems:
        print(problem, file=sys.stderr)
    if not problems:
        print(f"ok: {len(list(CASES.glob('*.json')))} case files")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
