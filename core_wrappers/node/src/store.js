// The public API, the same in every runtime. It sits on a `native` object that
// mirrors the C API:
//
//   open(config) -> [code, handle or null]
//   handle(handle, request) -> [code, response or null]
//   close(handle)
//   lastError(handle) -> message or null
//   strerror(code), version(), abiVersion()

export class CombError extends Error {
  constructor(code, name, message) {
    super(message);
    this.code = code;
    this.name = name;
  }
}

function fail(native, code, message) {
  const name = native.strerror(code);
  throw new CombError(code, name, message ?? name);
}

class Store {
  #native;
  #handle;

  constructor(native, handle) {
    this.#native = native;
    this.#handle = handle;
    abandoned.register(this, () => native.close(handle), this);
  }

  handle(request) {
    if (typeof request !== "string") throw new TypeError("request must be a string");
    if (this.#handle === null) fail(this.#native, 1, "the store is closed");
    const [code, response] = this.#native.handle(this.#handle, request);
    if (code !== 0) fail(this.#native, code, this.#native.lastError(this.#handle));
    return response;
  }

  listTools() {
    return this.#request("tools/list").tools;
  }

  callTool(name, args = {}) {
    return this.#request("tools/call", { name, arguments: args });
  }

  close() {
    if (this.#handle === null) return;
    const handle = this.#handle;
    this.#handle = null;
    abandoned.unregister(this);
    this.#native.close(handle);
  }

  [Symbol.dispose]() {
    this.close();
  }

  #request(method, params) {
    const { result, error } = JSON.parse(this.handle(JSON.stringify({ jsonrpc: "2.0", id: 1, method, params })));
    if (error) {
      throw new CombError(error.code, "JSONRPC_ERROR", [error.message, error.data].filter(Boolean).join(": "));
    }
    return result;
  }
}

// Closes stores that were garbage collected without being closed.
const abandoned = new FinalizationRegistry((close) => close());

/** `load` takes an optional library path and returns a `native` object. */
export function createApi(load) {
  return {
    open(config, { libraryPath } = {}) {
      const text = typeof config === "string" ? config : JSON.stringify(config);
      if (typeof text !== "string") throw new TypeError("config must be an object or a JSON string");
      const native = load(libraryPath);
      const [code, handle] = native.open(text);
      if (code === 0) return new Store(native, handle);
      // A failed open may leave a handle that holds only the explanation.
      const message = handle === null ? null : native.lastError(handle);
      if (handle !== null) native.close(handle);
      return fail(native, code, message);
    },
    version: ({ libraryPath } = {}) => load(libraryPath).version(),
    abiVersion: ({ libraryPath } = {}) => load(libraryPath).abiVersion(),
  };
}
