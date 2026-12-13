// Deno: libcomb through Deno.dlopen.

import { createFfiApi } from "./ffi.js";

export { CombError } from "./store.js";
export const { open, version, abiVersion } = createFfiApi({
  dlopen(path, functions) {
    const symbols = {};
    for (const [name, [parameters, result]] of Object.entries(functions)) {
      symbols[name] = { parameters, result };
    }
    return Deno.dlopen(path, symbols).symbols;
  },
  pointer: (address) => Deno.UnsafePointer.create(address),
  bytes: (pointer, length) => new Uint8Array(Deno.UnsafePointerView.getArrayBuffer(pointer, length)),
  cstring: (pointer) => Deno.UnsafePointerView.getCString(pointer),
});
