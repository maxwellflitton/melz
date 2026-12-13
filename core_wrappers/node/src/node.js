// Node: a Node-API addon with the engine compiled in.

import { checkAbi, createLoader, require } from "./load.js";
import { createApi } from "./store.js";

export { CombError } from "./store.js";
export const { open, version, abiVersion } = createApi(
  createLoader({
    // Not COMB_LIBRARY_PATH, which names a libcomb. This is a .node file.
    variable: "COMB_ADDON_PATH",
    file: "comb.node",
    load(path) {
      const addon = require(path);
      checkAbi(addon.abiVersion(), path);
      return addon;
    },
  }),
);
