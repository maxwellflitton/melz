# Simple MCP HTTP server: Python

[server.py](server.py) serves a folder of notes over HTTP, with
[Flask](https://flask.palletsprojects.com) and
[Waitress](https://docs.pylonsproject.org/projects/waitress/). Needs Python 3.9 or
later, and Zig 0.17.1 to build the `libcomb` package.

## Run it

From this directory:

```sh
../../../scripts/wrappers/python/build.sh
python3 -m venv .venv
.venv/bin/pip install "flask>=3.1,<4" "waitress>=3.0.1,<4"
.venv/bin/pip install --no-index --find-links ../../../dist/wrappers/python libcomb
.venv/bin/python server.py --vault ~/notes
```

`libcomb` is installed separately, with `--no-index`, so that pip takes the one you
built and does not look for it on PyPI.

It listens on `http://127.0.0.1:8080/mcp`. `--port` picks another port, and
`--read-only` refuses changes.

> **There is no authentication.** Any program on this machine can use the server.
> Do not make it listen on other addresses without putting something in front that
> checks who is asking.

## Add it to Claude Code

While the server is running:

```sh
claude mcp add --transport http notes http://127.0.0.1:8080/mcp
```
