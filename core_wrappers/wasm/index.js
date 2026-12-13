// Loads comb.wasm and gives it the API of the other wrappers.

/** COMB_ABI_VERSION in the comb.h this package was written for. */
const ABI_VERSION = 1;

const encoder = new TextEncoder();
const decoder = new TextDecoder();

export class CombError extends Error {
  constructor(code, name, message) {
    super(message);
    this.code = code;
    this.name = name;
  }
}

export async function load(source) {
  source = await (source ?? packaged());
  if (typeof source?.arrayBuffer === "function") {
    if (source.ok === false) throw new Error(`cannot load comb.wasm: HTTP status ${source.status} from ${source.url}`);
    source = await source.arrayBuffer();
  }
  // Given a module this resolves to the instance, and given bytes to both.
  const result = await WebAssembly.instantiate(source);
  return new Comb(new Engine((result.instance ?? result).exports));
}

/** The comb.wasm beside this file. */
function packaged() {
  const url = new URL("./comb.wasm", import.meta.url);
  // Node cannot fetch a file. Not an import, which bundlers for browsers reject.
  if (url.protocol === "file:" && globalThis.process?.getBuiltinModule) {
    return process.getBuiltinModule("node:fs/promises").readFile(url);
  }
  return fetch(url);
}

class Comb {
  #engine;

  constructor(engine) {
    this.#engine = engine;
  }

  open(config) {
    const text = typeof config === "string" ? config : JSON.stringify(config);
    if (typeof text !== "string") throw new TypeError("config must be an object or a JSON string");
    return new Store(this.#engine, this.#engine.open(text));
  }

  version() {
    return this.#engine.constant(this.#engine.exports.comb_version());
  }

  abiVersion() {
    return this.#engine.exports.comb_abi_version();
  }
}

class Store {
  #engine;
  #handle;

  constructor(engine, handle) {
    this.#engine = engine;
    this.#handle = handle;
  }

  handle(request) {
    if (typeof request !== "string") throw new TypeError("request must be a string");
    if (this.#handle === 0) throw this.#engine.error(1, "the store is closed");
    return this.#engine.handle(this.#handle, request);
  }

  listTools() {
    return this.#request("tools/list").tools;
  }

  callTool(name, args = {}) {
    return this.#request("tools/call", { name, arguments: args });
  }

  close() {
    const handle = this.#handle;
    this.#handle = 0;
    this.#engine.exports.comb_close(handle); // 0 is NULL, which is ignored
  }

  #request(method, params) {
    const { result, error } = JSON.parse(this.handle(JSON.stringify({ jsonrpc: "2.0", id: 1, method, params })));
    if (error) {
      throw new CombError(error.code, "JSONRPC_ERROR", [error.message, error.data].filter(Boolean).join(": "));
    }
    return result;
  }
}

// Not every browser has it yet.
if (Symbol.dispose) Store.prototype[Symbol.dispose] = Store.prototype.close;

/** The functions of comb.h, with text copied in and out of the module's memory. */
class Engine {
  /** Where the functions put their results: a pointer, then a length or nothing. */
  #out;

  constructor(exports) {
    // First, because nothing else is certain to be there in another version.
    const found = exports.comb_abi_version?.();
    if (found !== ABI_VERSION) {
      throw new Error(`comb.wasm has Comb ABI version ${found}, but this package needs ${ABI_VERSION}`);
    }
    this.exports = exports;
    this.#out = exports.comb_alloc(8);
    if (this.#out === 0) throw this.error(2);
  }

  open(config) {
    const code = this.#withText(config, (text, length) => this.exports.comb_open(text, length, this.#out));
    const handle = this.#word(0);
    if (code === 0) return handle;
    // A failed open may leave a handle that holds only the explanation.
    const error = this.error(code, this.#lastError(handle));
    this.exports.comb_close(handle);
    throw error;
  }

  handle(handle, request) {
    // The module has no clock of its own.
    this.exports.comb_set_time(Date.now());
    const code = this.#withText(request, (text, length) =>
      this.exports.comb_handle(handle, text, length, this.#out, this.#out + 4),
    );
    if (code !== 0) throw this.error(code, this.#lastError(handle));
    return this.#take();
  }

  error(code, message) {
    const name = this.constant(this.exports.comb_strerror(code));
    return new CombError(code, name, message ?? name);
  }

  /** Text that the module keeps, ended by a NUL. */
  constant(pointer) {
    const memory = this.#memory();
    return decoder.decode(memory.subarray(pointer, memory.indexOf(0, pointer)));
  }

  #lastError(handle) {
    this.exports.comb_last_error(handle, this.#out, this.#out + 4);
    return this.#take();
  }

  #withText(text, call) {
    const bytes = encoder.encode(text);
    const pointer = this.exports.comb_alloc(bytes.length);
    if (pointer === 0) throw this.error(2);
    this.#memory().set(bytes, pointer);
    try {
      return call(pointer, bytes.length);
    } finally {
      this.exports.comb_free(pointer, bytes.length);
    }
  }

  /** Copies out the text that a function returned and frees it. */
  #take() {
    const [pointer, length] = [this.#word(0), this.#word(1)];
    if (pointer === 0) return null;
    try {
      return decoder.decode(this.#memory().subarray(pointer, pointer + length));
    } finally {
      this.exports.comb_free(pointer, length);
    }
  }

  #word(index) {
    return new DataView(this.exports.memory.buffer).getUint32(this.#out + 4 * index, true);
  }

  // Never kept: the buffer is another one once the memory has grown.
  #memory() {
    return new Uint8Array(this.exports.memory.buffer);
  }
}
