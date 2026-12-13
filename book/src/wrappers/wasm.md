# WASM

One package, `comb-wasm`, for browsers, for edge runtimes such as Cloudflare
Workers, and for anywhere else that cannot load native code. It holds the engine
as one file, `comb.wasm`, and a small ES module with TypeScript types. It has no
dependencies.

In Node, Bun or Deno on a desktop or server, use [`libcomb`](node.md) instead. It
can open a folder of notes, and this package cannot.

## What is different

- **Notes are kept in memory only.** There is no disk backend. You pass the notes
  in when you open a store, and they are gone when it closes. See
  [Keep the notes](#keep-the-notes).
- **You load the engine first.** Loading is asynchronous. Every call after that is
  synchronous, as in the other wrappers.

## Install

```sh
npm install comb-wasm
```

It is not on npm yet. Build it from a checkout of the repository, with Zig 0.17.1
and npm, and install the file that makes:

```sh
scripts/wrappers/wasm/build.sh
npm install /path/to/melz/dist/wrappers/wasm/comb-wasm-0.0.0.tgz
```

`comb.wasm` is about 310 KB, or 120 KB compressed.

## Open a store

```js
import { load } from "comb-wasm";

const comb = await load();
const store = comb.open({
  backend: "memory",
  notes: [
    { key: "a.md", body: "# A\n\nSee [[b]].\n", modified: Date.now() * 1e6 },
    { key: "b.md", body: "# B\n", modified: Date.now() * 1e6 },
  ],
});
// ...
store.close();
```

The object is the [store config](../reference/c-api.md#store-config). `notes` is
required but may be empty. `body` is the whole note, frontmatter included, and
`modified` is in nanoseconds since 1970. Add `read_only: true` to refuse writes
and hide the tools that write.

Close stores you no longer need, to free their memory for others. Closing twice is
harmless.

Without an argument, `load` takes the `comb.wasm` beside its own file: it reads it
from the disk in Node (20.16 or later), Bun and Deno, and fetches it elsewhere.
Deno needs `--allow-read` for that.

### In a browser

Serve `comb.wasm` with your other files and pass the response to `load`:

```html
<script type="module">
  import { load } from "./comb-wasm/index.js";

  const comb = await load(await fetch("./comb-wasm/comb.wasm"));
  const store = comb.open({
    backend: "memory",
    notes: [{ key: "hello.md", body: "# Hello\n", modified: Date.now() * 1e6 }],
  });

  const { structuredContent } = store.callTool("get_note", { path: "hello" });
  document.body.textContent = structuredContent.body;
</script>
```

Calls block the page until they finish. With many notes, run the engine in a Web
Worker.

### In an edge worker

These runtimes do not compile WebAssembly from bytes while running. Import the
file, which gives a compiled module, and pass that. This Cloudflare Worker
answers MCP messages about a fixed set of notes:

```js
import { load } from "comb-wasm";
import wasm from "comb-wasm/comb.wasm";

const comb = await load(wasm);
const store = comb.open({
  backend: "memory",
  read_only: true,
  notes: [{ key: "hello.md", body: "# Hello\n", modified: 1700000000000000000 }],
});

export default {
  async fetch(request) {
    if (request.method !== "POST") return new Response(null, { status: 405 });
    const response = store.handle(await request.text());
    // A notification has no response.
    if (response === null) return new Response(null, { status: 202 });
    return new Response(response, { headers: { "content-type": "application/json" } });
  },
};
```

Anyone who can reach this worker can read the notes. Check who is asking before
you put private ones in it.

A worker can be stopped at any time, and several copies may run at once, each
with its own store. Do not rely on a store to remember writes between requests.

## List tools and call one

```js
for (const tool of store.listTools()) console.log(tool.name, tool.description);

const result = store.callTool("get_note", { path: "a" });
console.log(result.structuredContent.title);
```

`callTool` returns the MCP tool result. `structuredContent` is the data,
`content` the same as text, and `isError` is true if the tool failed.

Both are short forms of `handle`, which takes any JSON-RPC message as text and
returns the response as text, or `null` for a notification:

```js
store.handle('{"jsonrpc":"2.0","id":1,"method":"tools/list"}');
```

## Keep the notes

Saving is up to your program. Keep your own copy of the notes, update it when a
write succeeds, and pass it to `open` next time. Here `saved` is a `Map`; replace
it with IndexedDB, a key-value store or your server:

```js
const saved = new Map();

function callTool(name, args) {
  const result = store.callTool(name, args);
  if (!result.isError) {
    if (name === "write_note") {
      const { path } = result.structuredContent;
      saved.set(path, { body: args.content, modified: Date.now() * 1e6 });
    }
    if (name === "delete_note") saved.delete(result.structuredContent.path);
  }
  return result;
}

function reopen() {
  const notes = [...saved].map(([key, note]) => ({ key, ...note }));
  return comb.open({ backend: "memory", notes });
}
```

Fill `saved` with the notes you open the store with, too. Writes sent through
`handle` do not pass through this function.

**Do not save what `get_note` returns.** It is made for reading. It gives the
frontmatter apart from the body, trims the body, and cuts long ones short. The
`content` given to `write_note` is the exact text.

**New notes do not get the current time.** The memory backend gives each write a
`modified` just after the newest note it was opened with. Until you reopen the
store with real times, `recent_changes` with a `since` such as `24h` can miss
notes that were just written.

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

When the model asks for a tool, run it with the `callTool` function above, so that
writes are saved, and send the text back:

```js
function runTool(name, args) {
  const { content, isError = false } = callTool(name, args);
  return { text: content[0].text, isError };
}
```

Send failures back too. The text says what was wrong, and the model can usually
correct itself.

Do not put a model API key in a web page. Call the model from your server.

## Use your own build

The other wrappers search for a library in
[several places](node.md#use-a-system-library-instead-of-the-bundled-one). This
one does not: `comb.wasm` is the library, and it comes with the package. There is
no environment variable and no system copy.

To use another build, pass it to `load` as bytes, a `Response` or a
`WebAssembly.Module`:

```js
const comb = await load(bytes);
console.log(comb.version(), comb.abiVersion());
```

A build with another ABI version is refused, with an error that names both
versions.

## Errors

When the engine refuses something, such as a bad config or a call on a closed
store, it throws a `CombError`. It has a `code` and a `name` from the
[return codes](../reference/c-api.md#return-codes), and a `message` for people.
Asking for a disk store is one example:

```js
import { CombError } from "comb-wasm";

try {
  comb.open({ backend: "disk", root: "/notes" });
} catch (error) {
  if (!(error instanceof CombError)) throw error;
  console.log(error.name); // COMB_ERR_INVALID_CONFIG
  console.log(error.message); // unknown backend: "disk"; use "memory"
}
```

`callTool` throws one if there is no tool of that name. Its `code` is then the
JSON-RPC error code, `-32602`, and its `name` is `JSONRPC_ERROR`. A tool that ran
and failed does not throw: see `isError` above.

`handle` does not throw for mistakes in a message. They are in the response.
