#!/usr/bin/env bash
# Build the XCFramework, test the Swift package on this Mac, then link its tests
# for the iOS simulator and for a device. Needs macOS with Xcode.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
build="$root/dist/wrappers/swift_ios/build"

"$root/scripts/wrappers/swift_ios/build.sh"
cd "$root/core_wrappers/swift_ios"

echo "== swift test"
swift test --scratch-path "$build/macos"

# A library on its own is not linked, so this builds the test bundle as well.
# Nothing is run, so the device build needs no signing identity.
for platform in "iOS Simulator" "iOS"; do
  echo "== build for $platform"
  xcodebuild build-for-testing -quiet -scheme Comb \
    -destination "generic/platform=$platform" \
    -derivedDataPath "$build/ios" \
    CODE_SIGNING_ALLOWED=NO
done
echo "swift_ios: all passed"
