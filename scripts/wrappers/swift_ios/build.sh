#!/usr/bin/env bash
# Build the XCFramework behind the Swift package:
# dist/wrappers/swift_ios/Comb.xcframework. Needs macOS with Xcode.
#
# OPTIMIZE (default ReleaseSafe) picks the Zig optimise mode.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
core="$root/dist/core"
out="$root/dist/wrappers/swift_ios"

# The Intel simulator is not in IOS_TARGETS, but Xcode builds for it whenever
# the destination is "any simulator".
"$root/scripts/build_core.sh" ios x86_64-ios-simulator aarch64-macos x86_64-macos

rm -rf "$out"
work="$out/work"
mkdir -p "$work/macos" "$work/simulator" "$work/include/CComb"

# An XCFramework holds one library per platform, so architectures are merged.
lipo -create "$core"/{aarch64,x86_64}-macos/lib/libcomb.a -output "$work/macos/libcomb.a"
lipo -create "$core"/{aarch64,x86_64}-ios-simulator/lib/libcomb.a -output "$work/simulator/libcomb.a"

# In a directory named after the module, because Xcode puts the headers of every
# XCFramework in one place, where two files called module.modulemap would clash.
cp "$root/core/include/comb.h" "$work/include/CComb/"
cat > "$work/include/CComb/module.modulemap" <<'EOF'
module CComb {
    header "comb.h"
    export *
}
EOF

xcodebuild -create-xcframework \
  -library "$core/aarch64-ios/lib/libcomb.a" -headers "$work/include" \
  -library "$work/simulator/libcomb.a" -headers "$work/include" \
  -library "$work/macos/libcomb.a" -headers "$work/include" \
  -output "$out/Comb.xcframework"
rm -rf "$work"
