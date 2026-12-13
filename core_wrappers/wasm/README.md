# comb-wasm

Comb, an embedded engine for linked markdown notes, as WebAssembly: for browsers,
edge runtimes, and anywhere else that cannot load native code. No dependencies.

```js
import { load } from "comb-wasm";

const comb = await load(); // or load(bytes, a Response or a WebAssembly.Module)
const store = comb.open({ backend: "memory", notes: [{ key: "a.md", body: "# A\n", modified: Date.now() * 1e6 }] });
store.listTools();
store.callTool("get_note", { path: "a" });
store.handle('{"jsonrpc":"2.0","id":1,"method":"ping"}'); // string | null
store.close();
```

Notes are kept in memory only. Saving them is up to your program; the guide's page
on WASM shows how. To open a folder of notes in Node, Bun or Deno, use `libcomb`.

## Working on the package

| Path | Contents |
|---|---|
| `module/` | `comb.wasm`, a Zig package with the core compiled in |
| `index.js`, `index.d.ts` | the loader and its types |
| `test/` | run from an installed tarball, under Node, Bun and Deno |

```sh
scripts/wrappers/wasm/build.sh     # the package -> dist/wrappers/wasm/
scripts/wrappers/wasm/test.sh      # build, install, test
scripts/wrappers/wasm/publish.sh   # a dry run
```

`package.json` here has no version. The build adds the core's.

The module exports the functions of `comb.h` and two more: `comb_alloc`, for memory
to pass text in, and `comb_set_time`, because it has no clock. It imports nothing.
