// An MCP server over HTTP that serves a folder of notes. No authentication.

import { parseArgs } from "node:util";
import express from "express";
import { open } from "libcomb";

// 1. Read the arguments. Unknown ones are refused, so that a misspelt
//    --read-only cannot leave the notes writable.
const { values: args } = parseArgs({
  options: {
    vault: { type: "string" },
    "read-only": { type: "boolean", default: false },
    port: { type: "string", default: "8080" },
  },
});
if (!args.vault) throw new Error("--vault <path> is required");

// 2. Open the store. All requests share it.
const store = open({ backend: "disk", root: args.vault, read_only: args["read-only"] });

const app = express();
const body = express.text({ type: "application/json", limit: "16mb" }); // the engine's own limit

// 3. Each POST to /mcp is one JSON-RPC message.
app.post("/mcp", body, (request, response) => {
  // 4. Refuse web pages. Browsers send an Origin with every POST, and without
  //    this any page you visit could reach the server on your machine.
  if (request.get("origin")) return response.status(403).end();
  if (!request.is("application/json")) return response.status(415).end();

  // 5. Answer with JSON, or with an empty 202 if it was a notification.
  const answer = store.handle(request.body ?? "");
  if (answer === null) return response.status(202).end();
  response.type("application/json").send(answer);
});

// Other methods get a 405, which tells clients that there are no event streams.
app.all("/mcp", (request, response) => response.set("Allow", "POST").status(405).end());

// 6. Listen on this machine only, because anyone who can connect can use the notes.
app.listen(Number(args.port), "127.0.0.1", (error) => {
  if (error) throw error;
  console.error(`listening on http://127.0.0.1:${args.port}/mcp`);
});
