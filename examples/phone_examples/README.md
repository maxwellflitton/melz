# phone_examples

An on-device notes app with the engine embedded, once per platform:

| Directory | Built with |
|---|---|
| [swift_ios/](swift_ios/) | SwiftUI |
| [kotlin_android/](kotlin_android/) | Jetpack Compose |

Both browse folders, search, show a note with its links and backlinks, and edit.
There is no server: the notes and the engine are on the phone. Each directory's
README says how to build and run it.

```sh
scripts/examples/phone_examples.sh
```

builds both and runs their tests, skipping an app whose tools are missing.
