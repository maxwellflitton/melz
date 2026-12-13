// The platform packages: one per entry of DESKTOP_TARGETS in scripts/targets.sh.
// The packaging script reads this too. `os`, `cpu` and `libc` are npm's values.

export const platforms = [
  { target: "x86_64-linux-gnu", os: "linux", cpu: "x64", libc: "glibc" },
  { target: "aarch64-linux-gnu", os: "linux", cpu: "arm64", libc: "glibc" },
  { target: "x86_64-linux-musl", os: "linux", cpu: "x64", libc: "musl" },
  { target: "aarch64-linux-musl", os: "linux", cpu: "arm64", libc: "musl" },
  { target: "x86_64-macos", os: "darwin", cpu: "x64" },
  { target: "aarch64-macos", os: "darwin", cpu: "arm64" },
  { target: "x86_64-windows-gnu", os: "win32", cpu: "x64" },
  { target: "aarch64-windows-gnu", os: "win32", cpu: "arm64" },
];

/** File name of the shared library on an operating system. */
export function libraryName(os) {
  return { win32: "comb.dll", darwin: "libcomb.dylib" }[os] ?? "libcomb.so";
}

/** `main` is the name of the main package, which package.json alone decides. */
export function packageName(main, { os, cpu, libc }) {
  return [main, os, cpu, libc].filter(Boolean).join("-");
}
