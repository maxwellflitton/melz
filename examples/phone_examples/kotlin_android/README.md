# Comb Notes for Android

A notes app with the Comb engine inside. Needs a JDK, Gradle 9, the Android SDK with
platform 36, and Zig 0.17.1 to build the engine. Runs on Android 10 or later.

## Run it

From the repository root, build the engine's AAR, then install the app on a running
emulator or a connected phone:

```sh
export ANDROID_HOME=/path/to/android/sdk
scripts/wrappers/kotlin_android/build.sh
cd examples/phone_examples/kotlin_android
gradle installDebug
```

If that script does not exist, the Android wrapper is not finished yet, and the app
cannot be built.

Or open this directory in Android Studio after building the AAR. Build the AAR again
after changing the engine.

## Test it

The tests run on this machine and not on a phone, so they need the engine built for
it too. From the repository root:

```sh
app="$PWD/examples/phone_examples/kotlin_android"
(cd core_wrappers/kotlin_android/jni && zig build --prefix "$app/build/host")
(cd "$app" && gradle testDebugUnitTest)
```

## Where things are

| File | |
|---|---|
| `NotesClient.kt` | The only code that calls Comb's tools |
| `Models.kt` | What the tools return, as the screens need it |
| `Properties.kt` | Writes a note's frontmatter back when saving |
| `Vault.kt`, `NotesApplication.kt` | Copy in the sample notes and open the store |
| `BrowseScreen.kt`, `NoteScreen.kt`, `EditScreen.kt` | The three screens |

The sample notes are those in `core/tests/fixtures/vaults/basic`, which Gradle copies
into the app's assets. On first launch the app copies them to `files/notes`. Clear
the app's storage to start again.

## See a conflict

Open a note's editor and change the same file from the computer:

```sh
adb shell "run-as io.github.maxwellflitton.comb.notes sh -c 'echo Changed > files/notes/index.md'"
```

Saving now says that the note has changed, and writes nothing.
