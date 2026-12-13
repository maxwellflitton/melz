# Conformance Suite

The suite in `core/tests/conformance/` fixes the engine's behaviour as data. The
Zig core runs it, and so does every wrapper.

| Path | Contents |
|---|---|
| `cases/*.json` | request and expected response pairs |
| `tools.json`, `tools.read_only.json` | the two `tools/list` results |
| `generate/generate.py` | writes the two files above and the cases taken from the Python server |

## Case files

One case per file:

```json
{
 "name": "get_note: section read",
 "config": {"backend": "memory", "notes": [
   {"key": "a.md", "body": "# A\n", "modified": 1700000000000000000}]},
 "steps": [
   {"request":  {"jsonrpc": "2.0", "id": 1, "method": "ping"},
    "response": {"jsonrpc": "2.0", "id": 1, "result": {}}}
 ]
}
```

- `config` goes unchanged to the store-open call. It may set `"read_only": true`.
  `modified` is in nanoseconds since the Unix epoch.
- Steps run in order against one store, so a step can read what an earlier one
  wrote.
- `"response": null` means the engine must return nothing (a zero-length output).
- Responses are compared as parsed JSON. Object key order does not matter; array
  order does.

### Placeholders

Three expected values cannot be written down literally. Each is a whole string:

| In the expected response | Meaning |
|---|---|
| `{{structured}}` | the actual text must be JSON equal to the actual `structuredContent` |
| `{{comb_version}}` | the library's version, as `comb_version()` reports it |
| `{{since}}` | any string: the time a relative `since` such as `24h` resolved to |

So the engine may format the JSON in `content[0].text` as it likes.

## Writing a runner

A runner needs three things from your binding: open a store from a config
string, handle one message, and report the version. In Python:

```python
import json, pathlib

def matches(want, got):
    if want == "{{since}}":
        return isinstance(got, str)
    if isinstance(want, dict):
        return isinstance(got, dict) and want.keys() == got.keys() and all(matches(want[k], got[k]) for k in want)
    if isinstance(want, list):
        return isinstance(got, list) and len(want) == len(got) and all(map(matches, want, got))
    return type(want) is type(got) and want == got

def run(cases_dir, open_store, version):
    paths = sorted(pathlib.Path(cases_dir).glob("*.json"))
    assert paths, "no cases found"
    for path in paths:
        text = path.read_text(encoding="utf-8").replace("{{comb_version}}", version)
        case = json.loads(text)
        store = open_store(json.dumps(case["config"]))
        for number, step in enumerate(case["steps"], 1):
            out = store.handle(json.dumps(step["request"]))  # "" for no response
            got = json.loads(out) if out else None
            result = (got or {}).get("result", {})
            if "structuredContent" in result:
                block = result["content"][0]
                if json.loads(block["text"]) == result["structuredContent"]:
                    block["text"] = "{{structured}}"
            assert matches(step["response"], got), f"{path.name} step {number}: {out[:2000]}"
        store.close()
```

Fail if no case files are found, so a wrong path cannot pass silently.

## Fixture vaults

In `core/tests/fixtures/vaults/`:

- `basic/`: folders, frontmatter, every link form, a backlink cycle.
- `links/`: unresolved and ambiguous links, aliases, an orphan, links in code.
- `limits/generate.py`: builds the notes that cross each size limit. Run
  `python3 generate.py OUTDIR` to get them as files.

Cases carry their notes inside `config`, so a runner does not read these.

## Changing the cases

The generator needs the Python reference. Run it with the Python of the
reference's virtual environment:

```sh
<venv>/bin/python core/tests/conformance/generate/generate.py
<venv>/bin/python core/tests/conformance/generate/generate.py --verify
```

`--verify` checks that every case file is well formed, that every tool is
called, and that the generated files match a fresh run. With a plain `python3` it
skips that last check.

Five files are written by hand, because the Python server has no equivalent:
`protocol.json`, `arguments.json`, `write_note.json`, `delete_note.json` and
`read_only.json`. The generator never touches them. Edit any other file only by
changing the generator.
