# Comb for Swift

Swift package for Comb, an embedded engine for linked markdown notes, exposed
through MCP. Needs iOS 18 or macOS 15.

```swift
import Comb

let store = try Comb.Store(config: ["backend": "disk", "root": "/path/to/notes"])
let tools = try store.listTools()
let note = try store.callTool("get_note", arguments: ["path": "a"])
```

The engine is a static library inside an XCFramework, which is not in git. The
guide has the rest: `book/src/wrappers/swift-ios.md`.

## Working on the package

From the repository root, on a Mac with Xcode and Zig 0.17.1:

```sh
scripts/wrappers/swift_ios/build.sh   # -> dist/wrappers/swift_ios/Comb.xcframework
scripts/wrappers/swift_ios/test.sh    # build, test on macOS, link for iOS
```

`Package.swift` uses that XCFramework until `release` in it is set to the URL and
checksum of a published one. `Tests/CombTests/cases` is a link to the shared
conformance cases.
