// Finds the native library: an explicit path, then an environment variable,
// then the platform package, then the system loader.

import { createRequire } from "node:module";
import { resolve } from "node:path";
import process from "node:process";
import { packageName, platforms } from "./platforms.js";

/** COMB_ABI_VERSION in the comb.h this package was written for. */
const ABI_VERSION = 1;

export const require = createRequire(import.meta.url);
const main = require("../package.json").name;

// On Linux there are two, for glibc and musl. npm installs the one that fits,
// and the files in them work with either, so whichever is there will do.
const candidates = platforms.filter(
  ({ os, cpu }) => os === process.platform && cpu === process.arch,
);

export function checkAbi(found, path) {
  if (found !== ABI_VERSION) {
    throw new Error(`${path} has Comb ABI version ${found}, but this package needs ${ABI_VERSION}`);
  }
}

/**
 * Returns a function from an optional explicit path to the loaded library.
 *
 *   variable  environment variable that may hold a path
 *   file      its name in the platform package
 *   system    name to give the system loader, or undefined to skip that step
 *   load      (path) => the library; throws if it cannot be used
 */
export function createLoader({ variable, file, system, load }) {
  const loaded = new Map();

  // A path that was asked for and does not work is an error. Going on to the
  // next place would run a library other than the one intended.
  function find(given) {
    if (given) return load(resolve(given));
    const missing = [];
    for (const platform of candidates) {
      const name = packageName(main, platform);
      let path;
      try {
        path = require.resolve(`${name}/${file}`);
      } catch (error) {
        if (error.code !== "MODULE_NOT_FOUND") throw error;
        missing.push(name);
        continue;
      }
      return load(path);
    }
    const reasons = [
      missing.length > 0
        ? `${missing.join(" or ")} is not installed`
        : `there is no prebuilt library for ${process.platform} ${process.arch}`,
    ];
    let cause;
    if (system) {
      try {
        return load(system);
      } catch (error) {
        cause = error;
        reasons.push(`the system loader failed (${error.message})`);
      }
    }
    throw new Error(`cannot load Comb: ${reasons.join(", and ")}. Set ${variable} to use your own build.`, { cause });
  }

  return (explicit) => {
    const given = explicit ?? process.env[variable] ?? "";
    let library = loaded.get(given);
    if (!library) loaded.set(given, (library = find(given)));
    return library;
  };
}
