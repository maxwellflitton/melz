# OAuth MCP server: WASM

[worker.js](worker.js) is a `fetch` handler that serves notes to whoever has a valid
access token. It uses only what browsers and edge runtimes have, such as WebCrypto.
[server.js](server.js) runs it in Node: it reads the notes from a folder and listens.
Needs Node 20.16 or later, and Zig 0.17.1 to build the `comb-wasm` package.

The engine has copies of the notes in memory, so this is always read-only, whatever
scope a token has, and does not see later changes to the files until you restart it.

## Run it

From this directory, build it:

```sh
../../../scripts/wrappers/wasm/build.sh
npm install --install-links
```

Start the [test issuer](../test_idp/idp.js) in another terminal:

```sh
node ../test_idp/idp.js
```

Then the server:

```sh
VAULT_PATH=~/notes \
OAUTH_ISSUER=http://127.0.0.1:9000 \
OAUTH_JWKS_URL=http://127.0.0.1:9000/jwks.json \
OAUTH_AUDIENCE=http://127.0.0.1:8080/mcp \
node server.js
```

[The group's README](../README.md) explains the settings and how to connect.

## On an edge runtime

Leave out `server.js`, and export the worker. For Cloudflare Workers:

```js
import { env } from "cloudflare:workers";
import { load } from "comb-wasm";
import wasm from "comb-wasm/comb.wasm";
import { createWorker } from "./worker.js";

const notes = [{ key: "hello.md", body: "# Hello\n", modified: 1700000000000000000 }];

export default createWorker(await load(wasm), notes, env);
```

The settings are then variables in `wrangler.toml`, without `VAULT_PATH` and `PORT`.
