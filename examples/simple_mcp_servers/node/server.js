// An MCP server over stdin and stdout that serves a folder of notes.

import { parseArgs } from "node:util";
import { open } from "libcomb";

// 1. Read the arguments. Unknown ones are refused, so that a misspelt
//    --read-only cannot leave the notes writable.
const { values: args } = parseArgs({
  options: { vault: { type: "string" }, "read-only": { type: "boolean", default: false } },
});
if (!args.vault) throw new Error("--vault <path> is required");

// 2. Open the store.
const store = open({ backend: "disk", root: args.vault, read_only: args["read-only"] });

// 3. Log to stderr. stdout carries only protocol messages.
console.error(`serving ${args.vault}`);

// 4. Each line of stdin is one JSON-RPC message. node:readline would also split
//    at U+2028 and U+2029, which may appear inside a message.
let rest = "";
for await (const chunk of process.stdin.setEncoding("utf8")) {
  const lines = (rest + chunk).split("\n");
  rest = lines.pop();
  lines.forEach(answer);
}
if (rest) answer(rest);
store.close();

function answer(line) {
  const response = store.handle(line);
  // 5. Answer with one line, unless it was a notification.
  if (response !== null) process.stdout.write(response + "\n");
}
