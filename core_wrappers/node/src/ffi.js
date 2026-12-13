// What Bun and Deno share: libcomb called through the runtime's FFI.

import process from "node:process";
import { checkAbi, createLoader } from "./load.js";
import { libraryName } from "./platforms.js";
import { createApi } from "./store.js";

// [parameters, result]. `buffer` is a typed array, `pointer` whatever the
// runtime uses for an address, `usize` a BigInt.
const functions = {
  comb_open: [["buffer", "usize", "buffer"], "i32"],
  comb_close: [["pointer"], "void"],
  comb_handle: [["pointer", "buffer", "usize", "buffer", "buffer"], "i32"],
  comb_free: [["pointer", "usize"], "void"],
  comb_version: [[], "pointer"],
  comb_strerror: [["i32"], "pointer"],
  comb_last_error: [["pointer", "buffer", "buffer"], "i32"],
};

/**
 *   dlopen   (path, functions) => the functions, callable
 *   pointer  (address) => pointer, null for 0n
 *   bytes    (pointer, length) => a view of that memory
 *   cstring  (pointer) => a copy of NUL-terminated text
 */
export function createFfiApi({ dlopen, pointer, bytes, cstring }) {
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();

  function load(path) {
    // On its own first, because another ABI may lack the other functions.
    const abi = dlopen(path, { comb_abi_version: [[], "u32"] }).comb_abi_version();
    checkAbi(abi, path);
    const lib = dlopen(path, functions);

    /** Calls a function that returns text through its last two parameters. */
    function withText(name, ...args) {
      const out = new BigUint64Array(1);
      const len = new BigUint64Array(1);
      const code = lib[name](...args, out, len);
      const text = pointer(out[0]);
      if (text === null) return [code, null];
      try {
        return [code, decoder.decode(bytes(text, Number(len[0])))];
      } finally {
        lib.comb_free(text, len[0]);
      }
    }

    return {
      open(config) {
        const input = encoder.encode(config);
        const out = new BigUint64Array(1);
        const code = lib.comb_open(input, BigInt(input.length), out);
        return [code, pointer(out[0])];
      },
      handle(store, request) {
        const input = encoder.encode(request);
        return withText("comb_handle", store, input, BigInt(input.length));
      },
      close: (store) => lib.comb_close(store),
      lastError: (store) => withText("comb_last_error", store)[1],
      strerror: (code) => cstring(lib.comb_strerror(code)),
      version: () => cstring(lib.comb_version()),
      abiVersion: () => abi,
    };
  }

  const library = libraryName(process.platform);
  return createApi(
    createLoader({
      variable: "COMB_LIBRARY_PATH",
      file: library,
      system: library,
      load,
    }),
  );
}
