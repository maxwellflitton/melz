import assert from "node:assert/strict";
import { test } from "node:test";
import { CombError, load } from "comb-wasm";
import { coreVersion, otherAbi, wasm } from "./support.js";

const comb = await load();
const note = { key: "a.md", body: "# A\n\nSee [[b]].\n", modified: 1700000000000000000 };
const memory = (fields) => ({ backend: "memory", notes: [note], ...fields });

/** Checks that `run` throws a CombError, and returns it. */
function combError(run) {
  try {
    run();
  } catch (error) {
    assert.ok(error instanceof CombError, `not a CombError: ${error}`);
    assert.ok(error instanceof Error);
    return error;
  }
  assert.fail("nothing was thrown");
}

test("version and abiVersion come from the module", () => {
  assert.equal(comb.version(), coreVersion);
  assert.equal(comb.abiVersion(), 1);
});

test("the module needs nothing from the host", () => {
  const module = new WebAssembly.Module(wasm);
  assert.deepEqual(WebAssembly.Module.imports(module), []);
  const names = WebAssembly.Module.exports(module).map(({ name }) => name);
  assert.deepEqual(names.sort(), [
    "comb_abi_version", "comb_alloc", "comb_close", "comb_free", "comb_handle", "comb_last_error",
    "comb_open", "comb_set_time", "comb_strerror", "comb_version", "memory",
  ]);
});

test("load takes bytes, a Response, a Module, and a promise of one", async () => {
  const buffer = wasm.buffer.slice(wasm.byteOffset, wasm.byteOffset + wasm.byteLength);
  const sources = [wasm, buffer, new Response(wasm), new WebAssembly.Module(wasm), Promise.resolve(new Response(wasm))];
  for (const source of sources) assert.equal((await load(source)).version(), coreVersion);
});

test("load says why it failed", async () => {
  await assert.rejects(load(new Response("not here", { status: 404 })), /404/);
  await assert.rejects(load(new Uint8Array([1, 2, 3])), WebAssembly.CompileError);
  await assert.rejects(load(otherAbi), /ABI version 999, but this package needs 1/);
});

test("each load is an engine of its own", async () => {
  const other = await load();
  const store = comb.open(memory());
  const second = other.open(memory({ notes: [] }));
  assert.equal(store.callTool("get_note", { path: "a" }).isError ?? false, false);
  assert.equal(second.callTool("get_note", { path: "a" }).isError, true);
  store.close();
  second.close();
});

test("handle answers a request, and returns null for a notification", () => {
  const store = comb.open(memory());
  assert.deepEqual(JSON.parse(store.handle('{"jsonrpc":"2.0","id":7,"method":"ping"}')), {
    jsonrpc: "2.0",
    id: 7,
    result: {},
  });
  assert.equal(store.handle('{"jsonrpc":"2.0","method":"notifications/initialized"}'), null);
  for (const bad of ["", "{", "nul \0 inside"]) {
    assert.equal(JSON.parse(store.handle(bad)).error.code, -32700);
  }
  // Refused, as the native library does, and not a stack overflow.
  assert.equal(JSON.parse(store.handle("[".repeat(1_000_000))).error.code, -32600);
  store.close();
});

test("listTools and callTool", () => {
  const store = comb.open(memory());
  const names = store.listTools().map((tool) => tool.name);
  assert.ok(names.includes("get_note") && names.includes("write_note"), names.join());

  const result = store.callTool("get_note", { path: "a" });
  assert.equal(result.structuredContent.path, "a.md");
  assert.equal(store.callTool("browse").isError ?? false, false);
  assert.equal(store.callTool("get_note", { path: "missing" }).isError, true);

  const error = combError(() => store.callTool("no_such_tool"));
  assert.equal(error.code, -32602);
  assert.equal(error.name, "JSONRPC_ERROR");
  assert.match(error.message, /no_such_tool/);
  store.close();
});

test("a config can be an object or JSON text", () => {
  for (const config of [memory({ read_only: true }), JSON.stringify(memory({ read_only: true }))]) {
    const store = comb.open(config);
    assert.ok(!store.listTools().some((tool) => tool.name === "write_note"));
    store.close();
  }
});

test("text survives unchanged, whatever its size", () => {
  const store = comb.open(memory());
  for (const content of ["", "é ü 漢字 🐝", "nul \0 inside", "🐝 é".repeat(100_000)]) {
    assert.ok(!store.callTool("write_note", { path: "t.md", content }).isError);
    // get_note trims and shortens, so look at the beginning.
    const { body } = store.callTool("get_note", { path: "t.md" }).structuredContent;
    assert.equal(body.slice(0, 1000), content.slice(0, 1000));
  }
  // Half of a surrogate pair is not text. It becomes U+FFFD.
  const reply = store.handle('{"jsonrpc":"2.0","id":"\ud83d","method":"ping"}');
  assert.equal(JSON.parse(reply).id, "�");
  store.close();
});

test("a response larger than the initial memory", async () => {
  const { instance } = await WebAssembly.instantiate(wasm);
  const initial = instance.exports.memory.buffer.byteLength;
  const fresh = await load(); // whose memory has not grown yet
  const store = fresh.open(memory());
  const id = "é🐝".repeat(Math.ceil((2 * initial) / 6));
  const reply = store.handle(JSON.stringify({ jsonrpc: "2.0", id, method: "ping" }));
  assert.ok(new TextEncoder().encode(reply).length > 2 * initial);
  assert.equal(JSON.parse(reply).id, id);
  // What was opened before the memory grew still works.
  assert.equal(store.callTool("get_note", { path: "a" }).structuredContent.path, "a.md");
  store.close();
});

test("a relative `since` counts from the host's clock", () => {
  const hour = 3_600_000;
  const notes = [1, 48].map((hours) => ({
    key: `${hours}h.md`,
    body: "x",
    modified: (Date.now() - hours * hour) * 1e6,
  }));
  const store = comb.open(memory({ notes }));
  const { structuredContent } = store.callTool("recent_changes", { since: "24h" });
  const text = JSON.stringify(structuredContent);
  assert.ok(text.includes("1h.md") && !text.includes("48h.md"), text);
  store.close();
});

test("a failed open throws a CombError with the code, its name and the reason", () => {
  const cases = [
    ["{", /not valid JSON/],
    ["", /not valid JSON/],
    [memory({ readOnly: true }), /readOnly/],
    [{ backend: "memory" }, /notes/],
    [{ backend: "disk", root: "/" }, /unknown backend: "disk"; use "memory"/],
    [{ backend: "s3" }, /unknown backend: "s3"/],
  ];
  for (const [config, message] of cases) {
    const error = combError(() => comb.open(config));
    assert.equal(error.code, 3);
    assert.equal(error.name, "COMB_ERR_INVALID_CONFIG");
    assert.match(error.message, message);
  }
});

test("close can be repeated, and nothing works after it", () => {
  const store = comb.open(memory());
  store.close();
  store.close();
  for (const use of [() => store.handle("{}"), () => store.listTools(), () => store.callTool("browse")]) {
    const error = combError(use);
    assert.equal(error.code, 1);
    assert.equal(error.name, "COMB_ERR_INVALID_ARGUMENT");
    assert.match(error.message, /closed/);
  }
});

test("Symbol.dispose closes", () => {
  const store = comb.open(memory());
  store[Symbol.dispose]();
  assert.match(combError(() => store.handle("{}")).message, /closed/);
});

test("values of the wrong type are TypeErrors", () => {
  assert.throws(() => comb.open(), TypeError);
  assert.throws(() => comb.open(() => {}), TypeError);
  const store = comb.open(memory());
  for (const request of [undefined, null, 1, {}]) assert.throws(() => store.handle(request), TypeError);
  store.close();
});

test("nothing leaks: memory settles while stores and calls come and go", async () => {
  // Watched through the module that load is given.
  const { instantiate } = WebAssembly;
  let exports;
  WebAssembly.instantiate = async (source) => {
    const result = await instantiate(source);
    exports = (result.instance ?? result).exports;
    return result;
  };
  const engine = await load(wasm).finally(() => (WebAssembly.instantiate = instantiate));
  const round = () => {
    const store = engine.open(memory());
    store.callTool("write_note", { path: "n.md", content: "x".repeat(50_000) });
    store.callTool("get_note", { path: "n" });
    store.handle('{"jsonrpc":"2.0","method":"notifications/initialized"}');
    store.close();
    combError(() => engine.open("{"));
  };
  for (let i = 0; i < 50; i++) round();
  const settled = exports.memory.buffer.byteLength;
  for (let i = 0; i < 500; i++) round();
  assert.equal(exports.memory.buffer.byteLength, settled);
});
