# Swift (iOS)

`import Comb` puts the engine inside an iOS or macOS app. The package is a thin
Swift layer over an XCFramework that holds the static library. It needs iOS 18
or macOS 15, uses only Foundation, and works on devices and on both kinds of
simulator.

## Install

There is no published release yet, so build the XCFramework from a checkout of
the repository. This needs a Mac with Xcode and the pinned Zig version:

```sh
scripts/wrappers/swift_ios/build.sh
```

In Xcode, choose **File > Add Package Dependencies > Add Local** and pick
`core_wrappers/swift_ios`. In a `Package.swift`, add it by path. The package
takes its name from the directory:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AskNotes",
    platforms: [.iOS(.v18), .macOS(.v15)],
    dependencies: [
        .package(path: "../melz/core_wrappers/swift_ios")
    ],
    targets: [
        .executableTarget(
            name: "AskNotes",
            dependencies: [.product(name: "Comb", package: "swift_ios")])
    ]
)
```

Run `build.sh` again after changing the core.

## Open a store

```swift
import Comb

let store = try Comb.Store(config: ["backend": "disk", "root": "/path/to/notes"])
print(Comb.version, Comb.abiVersion)
```

The config is a dictionary or a JSON string, with the fields of the
[store config](../reference/c-api.md#store-config). Add `"read_only": true` to
hide the tools that write.

The store closes when the last reference to it goes away. `store.close()` closes
it sooner, and closing twice is fine.

### In an app

An app may only use its own directories. Its Documents directory suits notes: it
is kept between launches and included in backups. The root has to exist before
you open it:

```swift
import Comb
import Foundation

func openNotes() throws -> Comb.Store {
    let root = URL.documentsDirectory.appending(path: "Notes")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return try Comb.Store(config: ["backend": "disk", "root": root.path(percentEncoded: false)])
}
```

To show the folder in the Files app, set `UIFileSharingEnabled` and
`LSSupportsOpeningDocumentsInPlace` in the app's `Info.plist`.

Do not open a folder in iCloud Drive. Comb does not coordinate its reads and
writes with other processes, which iCloud needs.

### Threads

Calls block until they finish, so make them off the main thread. `Store` is
`Sendable` and may be shared between threads; calls on one store run one at a
time. Tool results are dictionaries, which are not `Sendable`, so take what you
need from them before you return to the main actor:

```swift
func readNote(_ path: String, in store: Comb.Store) async throws -> String? {
    try await Task.detached {
        let result = try store.callTool("get_note", arguments: ["path": path])
        let note = result["structuredContent"] as? [String: Any]
        return note?["body"] as? String
    }.value
}
```

## List tools and call one

```swift
for tool in try store.listTools() {
    print(tool["name"] ?? "")
}

let result = try store.callTool("get_note", arguments: ["path": "projects/comb"])
print(result["content"] ?? "")
```

`callTool` returns the MCP tool result: `content`, `isError` and, on success,
`structuredContent`. A tool that fails, say because there is no such note, does
not throw: `isError` is true and the text says what to correct.

Both are a few lines over `handle`, which takes any one JSON-RPC message:

```swift
let response = try store.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
```

`response` is a `String?`, and `nil` if the message was a notification.

## Wire it into a model's tool calling

This command-line program answers a question from your notes with Claude. There
is no official Anthropic SDK for Swift, so it calls the HTTP API. Put it in
`Sources/AskNotes/main.swift` of the package above:

```swift
import Comb
import Foundation

struct AskError: Error { let message: String }

/// Sends one request to the Messages API.
func send(_ body: [String: Any], key: String) async throws -> [String: Any] {
    var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 600
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.setValue(key, forHTTPHeaderField: "x-api-key")
    request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
    // If the model declines a request, retry it on another model.
    request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
    var body = body
    body["fallbacks"] = "default"
    request.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
        let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw AskError(message: String(decoding: data, as: UTF8.self)) }
    return reply
}

/// Runs one tool call from the model and returns its tool_result.
func runTool(_ block: [String: Any], in store: Comb.Store) -> [String: Any] {
    var result: [String: Any] = ["type": "tool_result", "tool_use_id": block["id"] ?? ""]
    do {
        let output = try store.callTool(
            block["name"] as? String ?? "", arguments: block["input"] as? [String: Any] ?? [:])
        let content = output["content"] as? [[String: Any]]
        result["content"] = content?.first?["text"] ?? ""
        result["is_error"] = output["isError"] ?? false
    } catch {  // such as a tool that does not exist
        result["content"] = "\(error)"
        result["is_error"] = true
    }
    return result
}

func ask(_ question: String, store: Comb.Store, key: String) async throws -> String {
    // MCP says inputSchema, the Messages API says input_schema.
    let tools = try store.listTools().map { tool in
        ["name": tool["name"], "description": tool["description"], "input_schema": tool["inputSchema"]]
            .compactMapValues { $0 }
    }
    var messages: [[String: Any]] = [["role": "user", "content": question]]

    while true {
        let reply = try await send(
            ["model": "claude-opus-5-5", "max_tokens": 16000, "tools": tools, "messages": messages], key: key)
        let content = reply["content"] as? [[String: Any]] ?? []
        let stopReason = reply["stop_reason"] as? String
        if stopReason == "end_turn" {
            return content.compactMap { $0["text"] as? String }.joined()
        }
        guard stopReason == "tool_use" else {
            throw AskError(message: "the model stopped early: \(stopReason ?? "no reason")")
        }
        // Everything the model sent goes back unchanged, and all the results of
        // one turn go in one message.
        messages.append(["role": "assistant", "content": content])
        let calls = content.filter { $0["type"] as? String == "tool_use" }
        messages.append(["role": "user", "content": calls.map { runTool($0, in: store) }])
    }
}

let arguments = CommandLine.arguments
guard arguments.count == 3, let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] else {
    print("usage: ANTHROPIC_API_KEY=... AskNotes <folder> <question>")
    exit(2)
}
let store = try Comb.Store(config: ["backend": "disk", "root": arguments[1], "read_only": true])
print(try await ask(arguments[2], store: store, key: key))
```

```sh
export ANTHROPIC_API_KEY=...
swift run AskNotes /path/to/notes "What did I decide about the parser?"
```

The store is read only, so the model cannot change your notes. Drop
`"read_only"` to let it write. The notes the model reads are sent to the API.

Do not put an API key in an app you give to other people, because they can
extract it. Have the app send the messages to a server of yours that holds the
key. The notes and the tool calls stay on the phone.

## Use a system library instead of the bundled one

The Swift package does not offer this. iOS has no system-wide libraries to
install into, and an XCFramework of a static library is the form Xcode links the
same way for devices, simulators and the Mac. The library becomes part of your
app, so there is nothing to find or load at run time.

A command-line program on macOS that has to share an installed `libcomb` can use
the [C API](c.md#use-the-shared-or-a-system-library) directly.

## Errors

A call that fails throws `CombError`:

```swift
do {
    _ = try Comb.Store(config: ["backend": "disk", "root": "/no/such/folder"])
} catch let error as CombError {
    print(error.code, error.name)  // 4 COMB_ERR_ROOT_NOT_FOUND
    print(error.message)  // root does not exist: /no/such/folder
}
```

`code` and `name` are the [return codes](../reference/c-api.md#return-codes) of
`comb.h`. Calling a closed store, or passing arguments that cannot be written as
JSON, throws `COMB_ERR_INVALID_ARGUMENT`.

`listTools` and `callTool` also throw `CombError` when the reply is a JSON-RPC
error, such as for an unknown tool; `code` is then the JSON-RPC code and `name`
is `"JSONRPC_ERROR"`. `handle` returns such replies as they are.

The first store you open checks the library's ABI version. If the package was
written for another one, opening throws `COMB_ERR_OPEN_FAILED` with both
versions and the file the library is in.
