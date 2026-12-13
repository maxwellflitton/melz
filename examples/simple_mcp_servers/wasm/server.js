// An MCP server over stdin and stdout that serves a folder of notes.

import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { parseArgs } from "node:util";
import { load } from "comb-wasm";

// 1. Read the arguments. --read-only is accepted to match the other languages,
//    but changes nothing: see step 2.
const { values: args } = parseArgs({
  options: { vault: { type: "string" }, "read-only": { type: "boolean", default: false } },
});
if (!args.vault) throw new Error("--vault <path> is required");

// 2. Open the store. The WASM engine cannot reach the disk, so read the notes
//    here and give it copies. Always read-only, because a change would be made
//    to the copy and lost on exit, while the model was told it was saved.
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

// 3. Log to stderr. stdout carries only protocol messages.
console.error(`serving ${args.vault}, read-only`);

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
