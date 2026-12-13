# Simple MCP server: Python

[server.py](server.py) serves a folder of notes over stdin and stdout. Needs
Python 3.9 or later, and Zig 0.17.1 to build the package.

## Run it

From this directory:

```sh
../../../scripts/wrappers/python/build.sh
python3 -m venv .venv && .venv/bin/pip install --no-index --find-links ../../../dist/wrappers/python libcomb
.venv/bin/python server.py --vault ~/notes
```

Add `--read-only` to refuse changes. The program then waits for an MCP client on
stdin, so in a terminal it appears to do nothing.

## Add it to Claude Code

Use absolute paths:

```sh
claude mcp add notes -- /path/to/python/.venv/bin/python /path/to/python/server.py --vault /path/to/notes
```
