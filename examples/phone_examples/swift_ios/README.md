# Comb Notes for iOS

A notes app with the Comb engine inside. Needs a Mac with Xcode 16 or later, Zig
0.17.1 to build the engine, and iOS 18 or later to run on.

## Run it

From the repository root, build the engine and open the project:

```sh
scripts/wrappers/swift_ios/build.sh
open examples/phone_examples/swift_ios/CombNotes.xcodeproj
```

Pick an iPhone simulator and press Run. For a real phone, first choose your team
under **Signing & Capabilities**; keep that change out of git.

Run `build.sh` again after changing the engine.

## Where things are

| File | |
|---|---|
| `NotesClient.swift` | The only code that calls Comb's tools |
| `Models.swift` | What the tools return, as the screens need it |
| `Properties.swift` | Writes a note's frontmatter back when saving |
| `Vault.swift` | Copies in the sample notes and opens the store |
| `BrowseView.swift`, `NoteView.swift`, `EditView.swift` | The three screens |

The sample notes are those in `core/tests/fixtures/vaults/basic`, which Xcode copies
into the app. On first launch the app copies them to `Documents/Notes`. Delete the
app to start again.

## See a conflict

Open a note's editor in the simulator and change the same file from the Mac:

```sh
data="$(xcrun simctl get_app_container booted io.github.maxwellflitton.comb.notes data)"
echo "Changed outside the app" > "$data/Documents/Notes/index.md"
```

Saving now says that the note has changed, and writes nothing.
