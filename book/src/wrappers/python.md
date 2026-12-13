# Python

`import comb` gives you a store you can send MCP messages to. The package is
pure Python over `ctypes`, needs Python 3.9 or later and has no dependencies.
On PyPI it is called `libcomb`, because `comb` is another project.

## Install

```sh
pip install libcomb
```

The wheel for your platform contains the shared library. There are wheels for
Linux (glibc and musl), macOS 15 or later, and Windows, each on x86_64 and
arm64.

From a checkout of the repository:

```sh
scripts/wrappers/python/build.sh
pip install --no-index --find-links dist/wrappers/python libcomb
```

## Open a store

```python
import comb

with comb.open({"backend": "disk", "root": "/path/to/notes"}) as store:
    print(comb.version(), comb.abi_version())
```

`open` takes a mapping or a JSON string, with the fields of the
[store config](../reference/c-api.md#store-config). Add `"read_only": True` to
hide the tools that write. The `with` block closes the store; `store.close()`
does the same, and closing twice is fine.

A store may be shared between threads. Calls on one store run one at a time.
Calls block, and release the GIL while they do.

## List tools and call one

```python
with comb.open({"backend": "disk", "root": "/path/to/notes"}) as store:
    for tool in store.list_tools():
        print(tool["name"])

    result = store.call_tool("get_note", {"path": "projects/comb"})
    print(result["content"][0]["text"])
```

`call_tool` returns the MCP tool result: `content`, `isError` and, on success,
`structuredContent`. A tool that fails, say because there is no such note, does
not raise: `isError` is true and the text says what to correct.

Both helpers are a few lines over `handle`, which takes any one JSON-RPC
message as `str` or `bytes`:

```python
    response = store.handle('{"jsonrpc":"2.0","id":1,"method":"tools/list"}')
```

`response` is a `str`, or `None` if the message was a notification.

## Wire it into a model's tool calling

This program answers a question from your notes with Claude. It needs the
Anthropic SDK (`pip install anthropic`), which `comb` itself does not, and
credentials: sign in with `ant auth login`, or set `ANTHROPIC_API_KEY`.

```python
import sys

import anthropic
import comb


def run_tool(store, block):
    """Runs one tool call from the model and returns its tool_result."""
    try:
        result = store.call_tool(block.name, block.input)
        text, is_error = result["content"][0]["text"], result["isError"]
    except comb.CombError as error:  # such as a tool that does not exist
        text, is_error = str(error), True
    return {"type": "tool_result", "tool_use_id": block.id, "content": text, "is_error": is_error}


def ask(store, question):
    client = anthropic.Anthropic()
    # MCP says inputSchema, the Messages API says input_schema.
    tools = [
        {"name": t["name"], "description": t["description"], "input_schema": t["inputSchema"]}
        for t in store.list_tools()
    ]
    messages = [{"role": "user", "content": question}]

    while True:
        response = client.beta.messages.create(
            model="claude-opus-5-5",
            max_tokens=16000,
            tools=tools,
            messages=messages,
            # If the model declines a request, retry it on another model.
            betas=["server-side-fallback-2026-07-01"],
            fallbacks="default",
        )
        messages.append({"role": "assistant", "content": response.content})
        if response.stop_reason == "pause_turn":
            continue
        if response.stop_reason != "tool_use":
            break
        # All the results of one turn go back in one message.
        results = [run_tool(store, b) for b in response.content if b.type == "tool_use"]
        messages.append({"role": "user", "content": results})

    if response.stop_reason != "end_turn":
        raise RuntimeError(f"the model stopped early: {response.stop_reason}")
    return "".join(b.text for b in response.content if b.type == "text")


if __name__ == "__main__":
    notes, question = sys.argv[1], sys.argv[2]
    with comb.open({"backend": "disk", "root": notes, "read_only": True}) as store:
        print(ask(store, question))
```

```sh
python ask_notes.py /path/to/notes "What did I decide about the parser?"
```

The store is read only, so the model cannot change your notes. Drop
`"read_only"` to let it write. The notes the model reads are sent to the API.

## Use a system library instead of the bundled one

The library is looked for in this order:

1. `library_path=`, as in `comb.open(config, library_path="/opt/lib/libcomb.so")`.
2. The `COMB_LIBRARY_PATH` environment variable, a path to the library file.
3. The copy inside the package.
4. The system loader's search for `libcomb.so`, `libcomb.dylib` or `comb.dll`.

A path given in 1 or 2 is used or fails: it never falls back to another copy.

The first two work with any install. To install the package with no bundled
copy at all, tell pip to skip the wheels and build from the source
distribution:

```sh
pip install --no-binary libcomb libcomb
```

In a requirements file, put `--no-binary libcomb` on a line of its own. pip
also does this by itself on a platform that has no wheel of its own, through
the `py3-none-any` wheel.

On macOS the system loader does not search every prefix (Homebrew's
`/opt/homebrew/lib` is one it misses), so set `COMB_LIBRARY_PATH` there. On
Windows the DLL may be anywhere on `PATH`.

## Errors

A call into the library that fails raises `comb.CombError`:

```python
try:
    store = comb.open({"backend": "disk", "root": "/no/such/folder"})
except comb.CombError as error:
    print(error.code, error.name)  # 4 COMB_ERR_ROOT_NOT_FOUND
    print(error)                   # COMB_ERR_ROOT_NOT_FOUND: root does not exist: /no/such/folder
```

`code` and `name` are the [return codes](../reference/c-api.md#return-codes) of
`comb.h`. Calling a closed store raises `COMB_ERR_INVALID_ARGUMENT`.

`list_tools` and `call_tool` also raise `CombError` when the reply is a JSON-RPC
error, such as for an unknown tool; `code` is then the JSON-RPC code and `name`
is `"JSONRPC_ERROR"`. `handle` returns such replies as they are.

A library that cannot be loaded, or has the wrong ABI version, raises
`ImportError` with the path. This happens on first use, not at `import comb`.
