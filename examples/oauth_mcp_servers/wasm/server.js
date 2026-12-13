// Runs worker.js in Node. An edge runtime needs neither part of this: it listens by
// itself, and the notes come from somewhere else than a disk.

import { readdirSync, readFileSync, statSync } from "node:fs";
import { createServer } from "node:http";
import { join, relative, sep } from "node:path";
import { Readable } from "node:stream";
import { load } from "comb-wasm";
import { createWorker } from "./worker.js";

const vault = process.env.VAULT_PATH;
if (!vault) throw new Error("set VAULT_PATH");
const port = Number(process.env.PORT || 8080);

// The WASM engine cannot reach the disk, so read the notes here and give it copies.
const notes = readdirSync(vault, { recursive: true, withFileTypes: true })
  .filter((entry) => entry.isFile() && entry.name.endsWith(".md"))
  .map((entry) => join(entry.parentPath, entry.name))
  .map((path) => ({
    key: relative(vault, path).replaceAll(sep, "/"),
    body: readFileSync(path, "utf8"),
    // Nanoseconds. JavaScript rounds a number this large, by under a microsecond.
    modified: Number(statSync(path, { bigint: true }).mtimeNs),
  }));
const worker = createWorker(await load(), notes, process.env);

// Turns Node's request into a standard one, and the standard response into Node's.
async function serve(incoming, outgoing) {
  const hasBody = !["GET", "HEAD"].includes(incoming.method);
  const request = new Request(`http://127.0.0.1:${port}${incoming.url}`, {
    method: incoming.method,
    headers: incoming.headers,
    body: hasBody ? Readable.toWeb(incoming) : null,
    duplex: "half",
  });
  const response = await worker.fetch(request);
  outgoing.writeHead(response.status, Object.fromEntries(response.headers));
  outgoing.end(Buffer.from(await response.arrayBuffer()));
}

// 9. Listen on this machine only. Others connect through a proxy that adds HTTPS,
//    without which tokens could be read on the way.
const server = createServer((incoming, outgoing) => {
  serve(incoming, outgoing).catch((error) => {
    console.error(error);
    if (outgoing.headersSent) outgoing.destroy();
    else outgoing.writeHead(500).end();
  });
});
server.listen(port, "127.0.0.1", () => console.error(`listening on http://127.0.0.1:${port}/mcp`));
