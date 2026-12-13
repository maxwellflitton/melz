// An MCP server over HTTP that serves a folder of notes. No authentication.

import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { parseArgs } from "node:util";
import { serve } from "@hono/node-server";
import { load } from "comb-wasm";
import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";

// 1. Read the arguments. --read-only is accepted to match the other languages,
//    but changes nothing: see step 2.
const { values: args } = parseArgs({
  options: {
    vault: { type: "string" },
    "read-only": { type: "boolean", default: false },
    port: { type: "string", default: "8080" },
  },
});
if (!args.vault) throw new Error("--vault <path> is required");

// 2. Open the store. All requests share it. The WASM engine cannot reach the
//    disk, so read the notes here and give it copies. Always read-only, because a
//    change would be made to the copy and lost on exit, while the model was told
//    it was saved.
const notes = readdirSync(args.vault, { recursive: true, withFileTypes: true })
  .filter((entry) => entry.isFile() && entry.name.endsWith(".md"))
  .map((entry) => join(entry.parentPath, entry.name))
  .map((path) => ({
    key: relative(args.vault, path).replaceAll(sep, "/"),
    body: readFileSync(path, "utf8"),
    // Nanoseconds. JavaScript rounds a number this large, by under a microsecond.
    modified: Number(statSync(path, { bigint: true }).mtimeNs),
  }));
const comb = await load();
const store = comb.open({ backend: "memory", notes, read_only: true });

const app = new Hono();
const limit = bodyLimit({ maxSize: 16 * 1024 * 1024 }); // the engine's own limit

// 3. Each POST to /mcp is one JSON-RPC message.
app.post("/mcp", limit, async (c) => {
  // 4. Refuse web pages. Browsers send an Origin with every POST, and without
  //    this any page you visit could reach the server on your machine.
  if (c.req.header("origin")) return c.body(null, 403);
  if (c.req.header("content-type")?.split(";")[0] !== "application/json") return c.body(null, 415);

  // 5. Answer with JSON, or with an empty 202 if it was a notification.
  const answer = store.handle(await c.req.text());
  if (answer === null) return c.body(null, 202);
  return c.body(answer, 200, { "Content-Type": "application/json" });
});

// Other methods get a 405, which tells clients that there are no event streams.
app.all("/mcp", (c) => c.body(null, 405, { Allow: "POST" }));

// 6. Listen on this machine only, because anyone who can connect can use the notes.
serve({ fetch: app.fetch, hostname: "127.0.0.1", port: Number(args.port) }, () => {
  console.error(`listening on http://127.0.0.1:${args.port}/mcp`);
});
