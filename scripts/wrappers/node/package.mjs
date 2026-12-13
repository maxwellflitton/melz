// Puts the npm packages together from dist/core/ and dist/node/addon/, and packs
// them. Run by build.sh, which passes the targets.

import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { libraryName, packageName, platforms } from "../../../core_wrappers/node/src/platforms.js";

const root = join(import.meta.dirname, "../../..");
const source = join(root, "core_wrappers/node");
const out = join(root, "dist/node");
const tarballs = join(out, "tarballs");

const targets = process.argv.slice(2);
const known = platforms.map(({ target }) => target);
if (targets.toSorted().join() !== known.toSorted().join()) {
  throw new Error(`src/platforms.js lists ${known}, but scripts/targets.sh lists ${targets}`);
}

const manifest = JSON.parse(readFileSync(join(source, "package.json"), "utf8"));
const [, version] = readFileSync(join(root, "core/build.zig.zon"), "utf8").match(/^\s*\.version = "([^"]+)"/m);

/** `fill` puts the files in the package's directory. */
function pack({ name, ...fields }, fill) {
  const directory = join(out, "packages", name);
  mkdirSync(directory, { recursive: true });
  fill(directory);
  writeFileSync(join(directory, "package.json"), `${JSON.stringify({ name, version, ...fields }, null, 2)}\n`);
  execFileSync("npm", ["pack", "--silent", "--pack-destination", tarballs], {
    cwd: directory,
    shell: process.platform === "win32", // npm is a .cmd file there
    stdio: ["ignore", "ignore", "inherit"],
  });
  console.log(`packed ${name} ${version}`);
}

mkdirSync(tarballs, { recursive: true });
const optionalDependencies = {};
for (const platform of platforms) {
  const { target, os, cpu, libc } = platform;
  const name = packageName(manifest.name, platform);
  const library = libraryName(os);
  optionalDependencies[name] = version;
  const fields = {
    name,
    description: `Comb for ${[os, cpu, libc].filter(Boolean).join(" ")}. Installed by ${manifest.name}.`,
    os: [os],
    cpu: [cpu],
    libc: libc && [libc],
    files: ["comb.node", library],
    repository: manifest.repository,
  };
  pack(fields, (directory) => {
    cpSync(join(out, "addon", target, "comb.node"), join(directory, "comb.node"));
    cpSync(join(root, "dist/core", target, os === "win32" ? "bin" : "lib", library), join(directory, library));
  });
}

pack({ ...manifest, optionalDependencies }, (directory) => {
  cpSync(join(source, "src"), join(directory, "src"), { recursive: true });
  cpSync(join(source, "README.md"), join(directory, "README.md"));
});
