import CComb
import Foundation

/// An open store of notes. It closes when the last reference to it goes away.
///
/// A store may be shared between threads. Calls on one store run one at a time,
/// and block until they finish.
//
// Unchecked because the compiler cannot see that `lock` guards `pointer`, the
// only mutable state. libcomb allows calls from any thread, except that nothing
// may use a store during or after comb_close. The lock ensures that for
// `close`, and `deinit` runs only when no call is left to hold a reference.
public final class Store: @unchecked Sendable {
    private let lock = NSLock()
    /// The `comb_store *`, or `nil` once closed.
    private var pointer: OpaquePointer?

    /// Opens a store from a config, such as
    /// `["backend": "disk", "root": path, "read_only": true]`.
    public convenience init(config: [String: Any]) throws {
        guard let text = encode(config) else {
            throw CombError(
                code: Int(COMB_ERR_INVALID_CONFIG.rawValue), message: "the config cannot be written as JSON")
        }
        try self.init(config: text)
    }

    /// Opens a store from a config that is already JSON text.
    public init(config: String) throws {
        if let abiProblem { throw abiProblem }
        var opened: OpaquePointer?
        let code = withCharacters(of: config) { comb_open($0, $1, &opened) }
        if code != 0 {
            // A failed open may still return a handle, which holds the explanation.
            defer { comb_close(opened) }
            throw CombError(code: Int(code), message: lastError(of: opened))
        }
        pointer = opened
    }

    deinit { comb_close(pointer) }

    /// Closes the store now. Closing it again does nothing. Later calls throw
    /// `COMB_ERR_INVALID_ARGUMENT`.
    public func close() {
        lock.withLock {
            comb_close(pointer)
            pointer = nil
        }
    }

    /// Handles one JSON-RPC message. Returns the response, or `nil` if there is
    /// none because the message was a notification.
    public func handle(_ request: String) throws -> String? {
        try lock.withLock {
            guard let pointer else {
                throw CombError(code: Int(COMB_ERR_INVALID_ARGUMENT.rawValue), message: "the store is closed")
            }
            var out: UnsafeMutablePointer<CChar>?
            var length = 0
            let code = withCharacters(of: request) { comb_handle(pointer, $0, $1, &out, &length) }
            if code != 0 { throw CombError(code: Int(code), message: lastError(of: pointer)) }
            return take(out, length)
        }
    }

    /// The tools, each with `name`, `description` and `inputSchema`.
    public func listTools() throws -> [[String: Any]] {
        guard let tools = try call("tools/list", [:])["tools"] as? [[String: Any]] else { throw badResponse() }
        return tools
    }

    /// Calls a tool and returns its result: `content`, `isError` and, on
    /// success, `structuredContent`. A tool that fails does not throw.
    public func callTool(_ name: String, arguments: [String: Any] = [:]) throws -> [String: Any] {
        try call("tools/call", ["name": name, "arguments": arguments])
    }

    private func call(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        guard let request = encode(["jsonrpc": "2.0", "id": 1, "method": method, "params": params]) else {
            throw CombError(
                code: Int(COMB_ERR_INVALID_ARGUMENT.rawValue), message: "the arguments cannot be written as JSON")
        }
        let text = try handle(request) ?? ""
        let response = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        if let error = response?["error"] as? [String: Any] { throw CombError(response: error) }
        guard let result = response?["result"] as? [String: Any] else { throw badResponse() }
        return result
    }
}

private func badResponse() -> CombError {
    CombError(code: Int(COMB_ERR_INTERNAL.rawValue), message: "unexpected response from libcomb")
}

/// `nil` if there is something in the object that JSON does not have, which
/// JSONSerialization would otherwise stop the program for.
private func encode(_ object: [String: Any]) -> String? {
    guard JSONSerialization.isValidJSONObject(object),
        let data = try? JSONSerialization.data(withJSONObject: object)
    else { return nil }
    return String(decoding: data, as: UTF8.self)
}

private func withCharacters(of text: String, _ body: (UnsafePointer<CChar>?, Int) -> Int32) -> Int32 {
    var text = text
    return text.withUTF8 { utf8 in
        utf8.withMemoryRebound(to: CChar.self) { body($0.baseAddress, $0.count) }
    }
}

/// Copies a buffer the library returned, then frees it.
private func take(_ buffer: UnsafeMutablePointer<CChar>?, _ length: Int) -> String? {
    guard let buffer, length > 0 else { return nil }
    defer { comb_free(buffer, length) }
    return String(decoding: UnsafeRawBufferPointer(start: buffer, count: length), as: UTF8.self)
}

private func lastError(of store: OpaquePointer?) -> String? {
    var out: UnsafeMutablePointer<CChar>?
    var length = 0
    _ = comb_last_error(store, &out, &length)
    return take(out, length)
}
