# Node

One package, `libcomb`, for Node, Bun and Deno. The API is the same in all
three. How it reaches the engine is not:

| Runtime | Engine |
|---|---|
| Node 20.9 or later | a Node-API addon with the engine compiled in |
| Bun | the C library, `libcomb`, as a shared library through `bun:ffi` |
| Deno 2 | the same shared library, through `Deno.dlopen` |

It is an ES module with TypeScript types. It has no dependencies and no install
script.

## Install

```sh
npm install libcomb
bun add libcomb
deno add npm:libcomb
```

This also installs one package with the binaries for your machine, such as
`libcomb-darwin-arm64`. There are packages for Linux (glibc and musl), macOS
and Windows, each for x64 and arm64.

Deno needs two permissions:

```sh
deno run --allow-ffi --allow-env=COMB_LIBRARY_PATH main.js
```

Native code is outside Deno's sandbox. A disk store reads and writes its files
whether or not you pass `--allow-read` and `--allow-write`.

Bun describes `bun:ffi` as experimental.

## Open a store

```js
import { open } from "libcomb";

const store = open({ backend: "disk", root: "/path/to/notes" });
// ...
store.close();
```

The object is the [store config](../reference/c-api.md#store-config), with the
same field names, so it is `read_only` and not `readOnly`. It may also be JSON
text. Use text for a memory store whose `modified` times must be exact, because
JavaScript rounds integers that large.

Closing twice is harmless. Where the language has `using`, it closes for you:

```js
using store = open({ backend: "disk", root: "/path/to/notes", read_only: true });
```

Calls are synchronous: they block the thread until the engine answers.

## List tools and call one

```js
for (const tool of store.listTools()) console.log(tool.name, tool.description);

const result = store.callTool("get_note", { path: "projects/comb" });
console.log(result.structuredContent.title);
```

`callTool` returns the MCP tool result. `structuredContent` is the data,
`content` the same as text, and `isError` is true if the tool failed.

Both are short forms of `handle`, which takes any JSON-RPC message as text and
returns the response as text, or `null` for a notification:

```js
store.handle('{"jsonrpc":"2.0","id":1,"method":"tools/list"}');
```

That is all an MCP server needs: pass each message to `handle`, and send back
what is not `null`.

## Wire it into a model's tool calling

Model APIs take tools as a name, a description and a JSON Schema, which is what
`listTools` returns. Only the field names differ:

```js
const tools = store.listTools().map(({ name, description, inputSchema }) => ({
  name,
  description,
  input_schema: inputSchema, // or `parameters`, depending on the API
}));
```

When the model asks for a tool, run it and send the text back:

```js
function runTool(name, args) {
  const { content, isError = false } = store.callTool(name, args);
  return { text: content[0].text, isError };
}
```

Send failures back too. The text says what was wrong, and the model can usually
correct itself.

## Use a system library instead of the bundled one

### Bun and Deno

The wrapper uses the first of these:

1. `open(config, { libraryPath: "/path/to/libcomb.so" })`
2. the `COMB_LIBRARY_PATH` environment variable
3. the installed platform package
4. the system loader's search for `libcomb.so`, `libcomb.dylib` or `comb.dll`

If you give a path and it cannot be loaded, that is an error. The wrapper does
not go on to the next place.

To use a system library without setting anything, leave out the platform package:

```sh
bun add --omit=optional libcomb
```

### Node

The engine is inside the addon, so there is no library to replace, and
`COMB_LIBRARY_PATH` has no effect. Build the addon from a source checkout
instead. It needs Zig 0.17.1 and nothing else:

```sh
cd core_wrappers/node/addon
zig build -Doptimize=ReleaseSafe      # writes zig-out/comb.node
export COMB_ADDON_PATH="$PWD/zig-out/comb.node"
```

`open(config, { libraryPath })` takes the path of a `.node` file too, and comes
before the variable.

### Which one is loaded

`version()` and `abiVersion()` report on the loaded library. They take the same
`{ libraryPath }` option. A library with another ABI version is refused, with an
error that names both versions and the path.

## Errors

| Thrown | When |
|---|---|
| `CombError` | the engine refused: a bad config, a missing folder, a closed store |
| `TypeError` | a config or a request of the wrong type |
| `Error` | the library could not be found or loaded |

A `CombError` has a `code` and a `name` from the
[return codes](../reference/c-api.md#return-codes), and a `message` for people:

```js
import { CombError, open } from "libcomb";

try {
  open({ backend: "disk", root: "/nowhere" });
} catch (error) {
  if (!(error instanceof CombError)) throw error;
  console.log(error.code, error.name); // 4 COMB_ERR_ROOT_NOT_FOUND
}
```

`callTool` throws one if there is no tool of that name. Its `code` is then the
JSON-RPC error code, `-32602`, and its `name` is `JSONRPC_ERROR`. A tool that ran
and failed does not throw: see `isError` above.

`handle` does not throw for mistakes in a message. They are in the response.
