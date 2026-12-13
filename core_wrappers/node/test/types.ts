// Never run. `deno check` compares it with index.d.ts.
// PACKAGE is replaced by test.sh.

import { abiVersion, CombError, open, type Store, type ToolResult, version } from "PACKAGE";

using store: Store = open({ backend: "disk", root: "/notes", read_only: true });
open({ backend: "memory", notes: [{ key: "a.md", body: "", modified: 0 }] }, { libraryPath: "/x" }).close();
open("{}");

const response: string | null = store.handle("{}");
const names: string[] = store.listTools().map((tool) => tool.name);
const result: ToolResult = store.callTool("get_note", { path: "a" });
store.callTool("browse");
const about: [string, number] = [version(), abiVersion()];

// @ts-expect-error: a misspelt field
open({ backend: "disk", root: "/notes", readOnly: true });
// @ts-expect-error: a memory store needs notes
open({ backend: "memory" });

try {
  store.close();
} catch (error) {
  if (error instanceof CombError) console.log(error.code.toFixed(), error.name, response, names, result, about);
}
