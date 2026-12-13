// Checked, not run: that index.d.ts describes how the package is used.
import { type Comb, CombError, load, type Store, type Tool } from "comb-wasm";

const comb: Comb = await load();
await load(fetch("./comb.wasm"));
await load(new Uint8Array());
const store: Store = comb.open({ backend: "memory", notes: [{ key: "a.md", body: "", modified: 0 }] });
comb.open("{}");
// @ts-expect-error: there is no disk
comb.open({ backend: "disk", root: "/notes" });
// @ts-expect-error: misspelt
comb.open({ backend: "memory", notes: [], readOnly: true });

const tools: Tool[] = store.listTools();
const text: string | undefined = store.callTool("get_note", { path: tools[0].name }).content[0].text;
const reply: string | null = store.handle("{}");
const code = (error: CombError): number => error.code;
store.close();
export { code, reply, text };
