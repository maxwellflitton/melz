# libcomb

Comb, an embedded engine for linked markdown notes, for Node, Bun and Deno. No
dependencies, and nothing to compile when you install it.

```js
import { open } from "libcomb";

const store = open({ backend: "disk", root: "/notes" });
store.listTools();
store.callTool("get_note", { path: "a" });
store.handle('{"jsonrpc":"2.0","id":1,"method":"ping"}'); // string | null
store.close();
```

Everything is synchronous. Errors are `CombError`, with `code` and `name`. The
guide's page on Node has the details.

## Working on the package

| Path | Contents |
|---|---|
| `addon/` | the Node-API addon, a Zig package with the core compiled in |
| `src/node.js`, `src/bun.js`, `src/deno.js` | one entry point per runtime |
| `src/ffi.js` | what Bun and Deno share |
| `src/store.js` | the API, the same everywhere |
| `src/load.js` | finding the library |
| `src/platforms.js` | the platform packages |
| `test/` | run from an installed tarball, under each runtime |

```sh
scripts/wrappers/node/build.sh     # every package -> dist/node/
scripts/wrappers/node/test.sh      # build, install, test
scripts/wrappers/node/publish.sh   # a dry run
```

`package.json` here has no version and no `optionalDependencies`. The build adds
them, from `core/build.zig.zon` and `src/platforms.js`. The name in it is the
only place the code takes the package names from.
