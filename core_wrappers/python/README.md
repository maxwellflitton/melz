# libcomb

Python wrapper for Comb, an embedded engine for linked
markdown notes, exposed through MCP. The import name is `comb`.

```sh
pip install libcomb
```

```python
import comb

with comb.open({"backend": "disk", "root": "/path/to/notes"}) as store:
    print([tool["name"] for tool in store.list_tools()])
    print(store.call_tool("get_note", {"path": "a"}))
```

It uses `ctypes` and the standard library only. Platform wheels include the
shared library. To use a `libcomb` installed on your system instead:

```sh
pip install --no-binary libcomb libcomb
```

## Working on the package

From the repository root, with Zig 0.17.1 installed:

```sh
scripts/wrappers/python/build.sh    # every wheel and the sdist -> dist/wrappers/python/
scripts/wrappers/python/test.sh     # from source, from the host wheel, from the sdist
scripts/wrappers/python/publish.sh  # dry run; --upload publishes
```
