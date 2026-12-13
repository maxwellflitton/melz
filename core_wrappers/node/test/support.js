// Set by scripts/wrappers/node/test.sh, which installs the packages and copies
// these files next to them.

import process from "node:process";

/** Where the engine's conformance cases are. */
export const casesDirectory = process.env.COMB_TEST_CASES;
/** An installation without the platform package. */
export const bareDirectory = process.env.COMB_TEST_BARE;
/** Something that loads, but reports ABI version 999. */
export const otherAbi = { ffi: process.env.COMB_TEST_OTHER_ABI, addon: `${import.meta.dirname}/other_abi.cjs` };
/** Directory of a libcomb for this machine. */
export const libraryDirectory = process.env.COMB_TEST_LIBRARY_DIRECTORY;
/** The version in core/build.zig.zon. */
export const coreVersion = process.env.COMB_TEST_VERSION;

export const packageName = process.env.COMB_TEST_PACKAGE;
export const comb = await import(packageName);

export const runtime = globalThis.Deno ? "deno" : globalThis.Bun ? "bun" : "node";
