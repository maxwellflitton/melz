// Bun: libcomb through bun:ffi.

import { CString, dlopen, toArrayBuffer } from "bun:ffi";
import { createFfiApi } from "./ffi.js";

const types = { buffer: "ptr", pointer: "ptr" };
const type = (name) => types[name] ?? name;

export { CombError } from "./store.js";
export const { open, version, abiVersion } = createFfiApi({
  dlopen(path, functions) {
    const symbols = {};
    for (const [name, [args, returns]] of Object.entries(functions)) {
      symbols[name] = { args: args.map(type), returns: type(returns) };
    }
    return dlopen(path, symbols).symbols;
  },
  pointer: (address) => (address === 0n ? null : Number(address)),
  bytes: (pointer, length) => new Uint8Array(toArrayBuffer(pointer, 0, length)),
  cstring: (pointer) => new CString(pointer).toString(),
});
