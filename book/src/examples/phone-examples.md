# Phone Apps

A small notes app for iOS and the same one for Android, with the engine inside. The
notes are files on the phone, and no server or network is involved.

| | Browse | Note | Edit |
|---|---|---|---|
| iOS | <img src="../img/phone-examples/ios-browse.png" width="200" alt="Folders and notes on iOS"> | <img src="../img/phone-examples/ios-note.png" width="200" alt="A note with its links and backlinks on iOS"> | <img src="../img/phone-examples/ios-edit.png" width="200" alt="The editor on iOS"> |
| Android | <img src="../img/phone-examples/android-browse.png" width="200" alt="Folders and notes on Android"> | <img src="../img/phone-examples/android-note.png" width="200" alt="A note with its links and backlinks on Android"> | <img src="../img/phone-examples/android-edit.png" width="200" alt="The editor on Android"> |

They are in `examples/phone_examples/`. They show how to use the engine in an app and
are not meant as a finished product: notes are shown as plain text, and there is no
way to create or delete one.

## What each screen calls

| Screen | Tools |
|---|---|
| Browse | `browse` for the folder, `search` for the search field, within that folder |
| Note | `get_note` for the text and its links, `backlinks` for the notes that link to it |
| Edit | `get_note` to load, `write_note` to save |

A link's `resolved` is the path of the note to open. When it is null, the row says
"No such note" and cannot be tapped.

The app never reads a note's file itself. One type, `NotesClient`, makes every
[tool](../reference/tools.md) call and returns plain values for the screens. It also
keeps calls off the main thread, since they block: on a queue on iOS, on
`Dispatchers.IO` on Android.

## iOS app

Uses SwiftUI and [the Swift package](../wrappers/swift-ios.md). Build the engine, then
open the project and press Run:

```sh
scripts/wrappers/swift_ios/build.sh
open examples/phone_examples/swift_ios/CombNotes.xcodeproj
```

```swift
{{#include ../../../examples/phone_examples/swift_ios/CombNotes/NotesClient.swift}}
```

## Android app

Uses Jetpack Compose and [the AAR](../wrappers/kotlin-android.md). With `ANDROID_HOME`
set and an emulator running:

```sh
scripts/wrappers/kotlin_android/build.sh
cd examples/phone_examples/kotlin_android
gradle installDebug
```

```kotlin
{{#include ../../../examples/phone_examples/kotlin_android/src/main/kotlin/io/github/maxwellflitton/comb/notes/NotesClient.kt}}
```

## Storing a vault on the device

The engine needs a real directory that the app may write to: `Documents/Notes` on iOS
and `notes` in the app's `filesDir` on Android.

The apps come with a few sample notes. An app's own resources are read-only, so the
first launch copies them to that directory. It copies to a temporary name and renames
at the end. If the app is stopped half way, the next launch starts over and does not
open half a vault.

```swift
{{#include ../../../examples/phone_examples/swift_ios/CombNotes/Vault.swift}}
```

The store stays open for as long as the app runs.

## Saving without losing changes

Something else may change a note while it is being edited. `write_note` takes an
`expected_version` and refuses to write if the note is at another one. The app then
keeps your text, and offers to go on editing or to load the new version.

Three things to know if you build an editor of your own:

- **`get_note` does not return the version.** The apps ask for it by calling
  `write_note` with an empty `expected_version`. No note has that version, so nothing
  is written, and the error names the current one. They do this before reading the
  note, so a change in between leads to a conflict and not to a lost edit.
- **`get_note` returns frontmatter as values, not as text**, and `write_note` replaces
  the whole file. So the apps write the frontmatter again from the values. Comments,
  layout and the order of fields are lost, and a nested map becomes text. The editor
  shows the result and says so.
- **`get_note` shortens bodies over 60,000 characters.** Saving one would delete the
  rest, so the apps refuse to edit it.

## Check them both

```sh
scripts/examples/phone_examples.sh
```

This builds both apps and runs the tests of `NotesClient` against the real engine: in
a simulator for iOS, and on the computer itself for Android. An app whose tools are
missing is reported as skipped.
