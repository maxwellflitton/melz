#!/usr/bin/env bash
# Zig target triples, grouped by who ships them. Source this file.
# Every script and CI job reads the lists from here so they cannot drift.

# Desktop and server: bundled into the Python, Node, Rust and Go wrappers and
# published as system-install tarballs.
DESKTOP_TARGETS=(
  x86_64-linux-gnu
  aarch64-linux-gnu
  x86_64-linux-musl
  aarch64-linux-musl
  x86_64-macos
  aarch64-macos
  x86_64-windows-gnu
  aarch64-windows-gnu
)

# Apple mobile: packaged into the Swift XCFramework.
IOS_TARGETS=(
  aarch64-ios
  aarch64-ios-simulator
)

# Android: packaged into the Kotlin AAR, one per ABI.
ANDROID_TARGETS=(
  aarch64-linux-android
  x86_64-linux-android
)

ALL_NATIVE_TARGETS=("${DESKTOP_TARGETS[@]}" "${IOS_TARGETS[@]}" "${ANDROID_TARGETS[@]}")

# Pinned tool versions. CI reads the same values from .github/workflows/.
ZIG_VERSION="0.17.1"
MDBOOK_VERSION="0.5.4"
