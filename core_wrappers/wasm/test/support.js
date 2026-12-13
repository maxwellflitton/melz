// Set by scripts/wrappers/wasm/test.sh, which installs the package and copies
// these files next to it.

import { readFileSync } from "node:fs";
import process from "node:process";

/** Where the engine's conformance cases are. */
export const casesDirectory = process.env.COMB_TEST_CASES;
/** The version in core/build.zig.zon. */
export const coreVersion = process.env.COMB_TEST_VERSION;
/** The installed comb.wasm. */
export const wasm = readFileSync(`${import.meta.dirname}/node_modules/comb-wasm/comb.wasm`);
/** A module that says it has ABI version 999, and has nothing else. */
export const otherAbi = readFileSync(`${import.meta.dirname}/other_abi.wasm`);
