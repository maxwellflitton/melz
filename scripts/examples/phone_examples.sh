#!/usr/bin/env bash
# Build both phone apps, for the simulator and the emulator, and run the tests of
# the type through which each one uses Comb. No emulator is started: the Android
# tests run on this machine.
#
#   scripts/examples/phone_examples.sh
#
# The iOS app needs a Mac with Xcode. The Android app needs Gradle and the Android
# SDK in ANDROID_HOME, and downloads Compose. An app whose tools are missing is
# skipped.
set -euo pipefail

source "$(dirname "$0")/common.sh"

# Built in a copy, so that nothing is left in the checkout. The links beside it
# keep the relative paths in the projects working.
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
apps="$work/examples/phone_examples"
mkdir -p "$apps" "$root/dist"
ln -s "$root/core" "$root/core_wrappers" "$root/dist" "$work/"
(cd "$root/examples/phone_examples" &&
  tar -cf - --exclude build --exclude .gradle --exclude .kotlin --exclude xcuserdata .) |
  tar -xf - -C "$apps"

xcode() {
  xcodebuild "$@" -project "$apps/swift_ios/CombNotes.xcodeproj" -scheme CombNotes \
    -derivedDataPath "$work/derived"
}

# The id of an iPhone simulator that can run the app, or nothing.
iphone() {
  xcode -showdestinations 2> /dev/null |
    sed -n 's/.*platform:iOS Simulator,.* id:\([0-9A-F-]*\),.* name:iPhone.*/\1/p' |
    sed -n 1p
}

build_swift_ios() {
  "$root/scripts/wrappers/swift_ios/build.sh" &&
    xcode build -quiet -destination "generic/platform=iOS Simulator"
}

build_kotlin_android() {
  "$root/scripts/wrappers/kotlin_android/build.sh" &&
    # The AAR has the engine for Android only, and the tests run here.
    (cd "$root/core_wrappers/kotlin_android/jni" &&
      zig build -Doptimize=ReleaseSafe --prefix "$apps/kotlin_android/build/host") &&
    (cd "$apps/kotlin_android" &&
      gradle --console=plain --quiet assembleDebug testDebugUnitTest)
}

if have swift_ios xcodebuild zig; then
  echo "== swift_ios"
  if ! xcodebuild -version > /dev/null 2>&1; then
    skip swift_ios "xcodebuild needs Xcode, not only the command line tools"
  elif ! build_swift_ios; then
    fail swift_ios
  else
    simulator="$(iphone)"
    if [[ -z "$simulator" ]]; then
      skip swift_ios "the app builds, but there is no iPhone simulator to test it in"
    elif xcode test -quiet -destination "id=$simulator"; then
      pass swift_ios
    else
      fail swift_ios
    fi
  fi
fi

if have kotlin_android gradle zig; then
  echo "== kotlin_android"
  if [[ ! -d "${ANDROID_HOME:-}" ]]; then
    skip kotlin_android "ANDROID_HOME is not the directory of an Android SDK"
  elif [[ ! -f "$root/scripts/wrappers/kotlin_android/build.sh" ]]; then
    skip kotlin_android "scripts/wrappers/kotlin_android/build.sh does not exist yet"
  elif build_kotlin_android; then
    pass kotlin_android
  else
    fail kotlin_android
  fi
fi

report phone_examples
