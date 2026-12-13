import Foundation
import XCTest

@testable import Comb

final class StoreTests: XCTestCase {
    private let empty: [String: Any] = ["backend": "memory", "notes": [Any]()]

    func testVersion() throws {
        XCTAssertFalse(Comb.version.isEmpty)
        XCTAssertEqual(Comb.abiVersion, 1)
    }

    func testABIMismatch() throws {
        XCTAssertNil(checkABI(found: supportedABIVersion))
        let error = try XCTUnwrap(checkABI(found: 99))
        XCTAssertEqual(error.name, "COMB_ERR_OPEN_FAILED")
        XCTAssert(error.message.contains("ABI version 99"), error.message)
        XCTAssert(error.message.contains("ABI version 1"), error.message)
        // The test bundle, which is what the library is linked into here.
        XCTAssert(error.message.contains("/CombPackageTests") || error.message.contains("/CombTests"), error.message)
    }

    // MARK: Errors

    func testOpenErrors() {
        let cases: [([String: Any], Int, String)] = [
            (["backend": "disk", "root": "/no/such/folder"], 4, "COMB_ERR_ROOT_NOT_FOUND"),
            (["backend": "nope"], 3, "COMB_ERR_INVALID_CONFIG"),
            (["backend": "memory", "notes": [Any](), "read_olny": true], 3, "COMB_ERR_INVALID_CONFIG"),
            (["backend": "disk", "root": Date()], 3, "COMB_ERR_INVALID_CONFIG"),
        ]
        for (config, code, name) in cases {
            assertThrows(code, name) { try Comb.Store(config: config) }
        }
        assertThrows(3, "COMB_ERR_INVALID_CONFIG") { try Comb.Store(config: "not json") }
        assertThrows(3, "COMB_ERR_INVALID_CONFIG") { try Comb.Store(config: "") }
    }

    func testErrorText() {
        XCTAssertThrowsError(try Comb.Store(config: ["backend": "disk", "root": "/no/such/folder"])) {
            let text = "COMB_ERR_ROOT_NOT_FOUND: root does not exist: /no/such/folder"
            XCTAssertEqual("\($0)", text)
            XCTAssertEqual($0.localizedDescription, text)
        }
    }

    func testUnknownToolThrows() throws {
        let store = try Comb.Store(config: empty)
        assertThrows(-32602, "JSONRPC_ERROR") { try store.callTool("nope") }
    }

    func testArgumentsThatAreNotJSONThrow() throws {
        let store = try Comb.Store(config: empty)
        assertThrows(1, "COMB_ERR_INVALID_ARGUMENT") {
            try store.callTool("get_note", arguments: ["path": Date()])
        }
        assertThrows(1, "COMB_ERR_INVALID_ARGUMENT") {
            try store.callTool("search", arguments: ["query": "a", "limit": Double.nan])
        }
    }

    func testFailingToolDoesNotThrow() throws {
        let store = try Comb.Store(config: empty)
        let result = try store.callTool("get_note", arguments: ["path": "missing"])
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertFalse(text(of: result).isEmpty)
    }

    // MARK: Messages

    func testHandle() throws {
        let store = try Comb.Store(config: #"{"backend":"memory","notes":[]}"#)
        XCTAssertNil(try store.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNotNil(try store.handle(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#))
        // Bad text is answered, not thrown.
        XCTAssert(try XCTUnwrap(store.handle("")).contains("-32700"))
        XCTAssert(try XCTUnwrap(store.handle("{\0}")).contains("-32700"))
    }

    func testListTools() throws {
        func names(readOnly: Bool) throws -> [String] {
            let config = empty.merging(["read_only": readOnly]) { $1 }
            return try Comb.Store(config: config).listTools().compactMap { $0["name"] as? String }
        }
        XCTAssert(try names(readOnly: false).contains("write_note"))
        XCTAssert(try names(readOnly: true).contains("get_note"))
        XCTAssertFalse(try names(readOnly: true).contains("write_note"))
    }

    // MARK: Closing

    func testClose() throws {
        let store = try Comb.Store(config: empty)
        store.close()
        store.close()
        assertThrows(1, "COMB_ERR_INVALID_ARGUMENT") { try store.handle("{}") }
        assertThrows(1, "COMB_ERR_INVALID_ARGUMENT") { try store.listTools() }
    }

    /// Opens 400 MB of notes in total, so a store that is not freed shows up.
    func testDeinitFreesTheStore() throws {
        let note: [String: Any] = ["key": "a.md", "body": String(repeating: "a", count: 4 << 20), "modified": 0]
        let config = try String(
            decoding: JSONSerialization.data(withJSONObject: ["backend": "memory", "notes": [note]]), as: UTF8.self)
        func openAndDrop(_ times: Int) throws {
            for _ in 0..<times {
                weak var dropped: Comb.Store?
                try autoreleasepool {
                    let store = try Comb.Store(config: config)
                    dropped = store
                    _ = try store.callTool("get_note", arguments: ["path": "a"])
                }
                XCTAssertNil(dropped)
            }
        }
        try openAndDrop(5)
        let before = memoryInUse()
        try openAndDrop(100)
        XCTAssertLessThan(memoryInUse() - before, 100 << 20)
    }

    private func memoryInUse() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(result, KERN_SUCCESS)
        return Int(info.phys_footprint)
    }

    // MARK: Threads

    func testConcurrentUse() throws {
        let store = try Comb.Store(config: empty)
        DispatchQueue.concurrentPerform(iterations: 200) { number in
            do {
                let result = try store.callTool(
                    "write_note", arguments: ["path": "\(number % 8)/\(number).md", "content": "text"])
                XCTAssertEqual(result["isError"] as? Bool, false)
            } catch {
                XCTFail("\(error)")
            }
        }
        let report = try store.callTool("link_report")["structuredContent"] as? [String: Any]
        XCTAssertEqual(report?["notes_checked"] as? Int, 200)
    }

    func testCloseDuringUse() throws {
        for _ in 0..<50 {
            let store = try Comb.Store(config: empty)
            DispatchQueue.concurrentPerform(iterations: 16) { number in
                if number == 8 { return store.close() }
                do {
                    _ = try store.listTools()
                } catch {
                    XCTAssertEqual((error as? CombError)?.message, "the store is closed")
                }
            }
        }
    }

    // MARK: Disk

    func testDisk() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "comb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let content = "# Café\n\nSee [[b]]. 🐝\n"

        do {
            let store = try Comb.Store(config: ["backend": "disk", "root": root.path])
            let written = try store.callTool("write_note", arguments: ["path": "notes/a.md", "content": content])
            XCTAssertEqual(written["isError"] as? Bool, false, text(of: written))
        }
        let file = root.appending(path: "notes/a.md")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), content)

        let store = try Comb.Store(config: ["backend": "disk", "root": root.path, "read_only": true])
        let note = try store.callTool("get_note", arguments: ["path": "notes/a"])["structuredContent"] as? [String: Any]
        XCTAssertEqual(note?["body"] as? String, "# Café\n\nSee [[b]]. 🐝")
    }

    // MARK: Helpers

    private func text(of result: [String: Any]) -> String {
        (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
    }

    private func assertThrows<T>(
        _ code: Int, _ name: String, line: UInt = #line, _ body: () throws -> T
    ) {
        XCTAssertThrowsError(try body(), line: line) {
            let error = $0 as? CombError
            XCTAssertEqual(error?.code, code, "\($0)", line: line)
            XCTAssertEqual(error?.name, name, line: line)
            XCTAssertNotEqual(error?.message, "", line: line)
        }
    }
}
