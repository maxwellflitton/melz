import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import process from "node:process";
import { test } from "node:test";
import { bareDirectory, comb, coreVersion, libraryDirectory, otherAbi, packageName, runtime } from "./support.js";

const { abiVersion, CombError, open, version } = comb;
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

test("version and abiVersion come from the library", () => {
  assert.equal(version(), coreVersion);
  assert.equal(abiVersion(), 1);
});

test("handle answers a request, and returns null for a notification", () => {
  const store = open(memory());
  assert.deepEqual(JSON.parse(store.handle('{"jsonrpc":"2.0","id":7,"method":"ping"}')), {
    jsonrpc: "2.0",
    id: 7,
    result: {},
  });
  assert.equal(store.handle('{"jsonrpc":"2.0","method":"notifications/initialized"}'), null);
  for (const bad of ["", "{", "nul \0 inside"]) {
    assert.equal(JSON.parse(store.handle(bad)).error.code, -32700);
  }
  store.close();
});

test("listTools and callTool", () => {
  const store = open(memory());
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
    const store = open(config);
    assert.ok(!store.listTools().some((tool) => tool.name === "write_note"));
    store.close();
  }
});

test("text survives unchanged, whatever its size", () => {
  const store = open(memory());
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

test("a disk store writes files", () => {
  const root = mkdtempSync(join(tmpdir(), "comb-é-"));
  try {
    const store = open({ backend: "disk", root });
    store.callTool("write_note", { path: "dir/n.md", content: "hello\n" });
    store.close();
    assert.equal(readFileSync(join(root, "dir", "n.md"), "utf8"), "hello\n");
  } finally {
    rmSync(root, { recursive: true });
  }
});

test("a failed open throws a CombError with the code, its name and the reason", () => {
  const cases = [
    ["{", 3, "COMB_ERR_INVALID_CONFIG", /not valid JSON/],
    ["", 3, "COMB_ERR_INVALID_CONFIG", /not valid JSON/],
    [memory({ readOnly: true }), 3, "COMB_ERR_INVALID_CONFIG", /readOnly/],
    [{ backend: "disk", root: "/no/such/place" }, 4, "COMB_ERR_ROOT_NOT_FOUND", /\/no\/such\/place/],
  ];
  for (const [config, code, name, message] of cases) {
    const error = combError(() => open(config));
    assert.equal(error.code, code);
    assert.equal(error.name, name);
    assert.match(error.message, message);
  }
});

test("close can be repeated, and nothing works after it", () => {
  const store = open(memory());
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
  const store = open(memory());
  store[Symbol.dispose]();
  assert.match(combError(() => store.handle("{}")).message, /closed/);
});

test("values of the wrong type are TypeErrors", () => {
  assert.throws(() => open(), TypeError);
  assert.throws(() => open(() => {}), TypeError);
  const store = open(memory());
  for (const request of [undefined, null, 1, {}]) assert.throws(() => store.handle(request), TypeError);
  store.close();
});

test("many stores and calls", () => {
  const stores = Array.from({ length: 50 }, (_, i) => open(memory({ notes: [{ ...note, key: `${i}.md` }] })));
  for (let call = 0; call < 5000; call++) {
    const i = call % stores.length;
    const reply = stores[i].handle(`{"jsonrpc":"2.0","id":${call},"method":"ping"}`);
    assert.equal(JSON.parse(reply).id, call);
  }
  stores.forEach((store, i) => {
    assert.equal(store.callTool("get_note", { path: `${i}` }).structuredContent.path, `${i}.md`);
    store.close();
  });
});

// Finding the library. Each of these needs a fresh process, because a process
// keeps the library it has loaded.

const variable = runtime === "node" ? "COMB_ADDON_PATH" : "COMB_LIBRARY_PATH";
const here = import.meta.dirname;

/** Runs a program with `comb` imported. Returns its output, errors included. */
function run(program, env = {}, cwd = here) {
  const source = `const comb = await import(${JSON.stringify(packageName)}); ${program}`;
  const args = { node: ["--input-type=module", "-e"], bun: ["-e"], deno: ["eval"] }[runtime];
  const result = spawnSync(process.execPath, [...args, source], {
    cwd,
    env: { ...process.env, ...env },
    encoding: "utf8",
  });
  return result.stdout + result.stderr;
}

const printVersion = (options) => `console.log("version", comb.version(${JSON.stringify(options) ?? ""}));`;
const worked = `version ${coreVersion}`;

/** The addon or library in the installed platform package. */
function installed() {
  const scope = dirname(join(here, "node_modules", packageName));
  const [platform] = readdirSync(scope).filter((name) => existsSync(join(scope, name, "comb.node")));
  const directory = join(scope, platform);
  const library = readdirSync(directory).find((name) => /\.(so|dylib|dll)$/.test(name));
  return join(directory, runtime === "node" ? "comb.node" : library);
}

test("npm installed the package for this machine and no other", () => {
  const scope = dirname(join(here, "node_modules", packageName));
  const platforms = readdirSync(scope).filter((name) => existsSync(join(scope, name, "comb.node")));
  assert.equal(platforms.length, 1, platforms.join());
  assert.ok(platforms[0].includes(`${process.platform}-${process.arch}`), platforms[0]);
});

test("an explicit path comes before the environment variable", () => {
  assert.ok(run(printVersion({ libraryPath: installed() }), { [variable]: "/no/such/env" }).includes(worked));
  const output = run(printVersion({ libraryPath: "/no/such/explicit" }), { [variable]: installed() });
  assert.ok(output.includes("/no/such/explicit") && !output.includes(worked), output);
});

test("the environment variable comes before the installed library", () => {
  assert.ok(run(printVersion(), { [variable]: installed() }, bareDirectory).includes(worked));
  assert.ok(run(printVersion(), { [variable]: "" }).includes(worked));
  const output = run(printVersion(), { [variable]: "/no/such/env" });
  assert.ok(output.includes("/no/such/env") && !output.includes(worked), output);
});

test("another ABI version is refused, with both versions and the path", () => {
  const path = runtime === "node" ? otherAbi.addon : otherAbi.ffi;
  const output = run(printVersion(), { [variable]: path });
  assert.ok(output.includes(`${path} has Comb ABI version 999, but this package needs 1`), output);
});

test("without the platform package, the error says what is missing", () => {
  const output = run(printVersion(), {}, bareDirectory);
  assert.ok(output.includes("cannot load Comb"), output);
  assert.ok(output.includes(`${process.platform}-${process.arch}`), output);
  assert.ok(output.includes(variable), output);
});

test("the system loader is the last resort", { skip: runtime === "node" || process.platform === "win32" }, () => {
  const search = process.platform === "darwin" ? "DYLD_LIBRARY_PATH" : "LD_LIBRARY_PATH";
  const output = run(printVersion(), { [search]: libraryDirectory }, bareDirectory);
  assert.ok(output.includes(worked), output);
});
