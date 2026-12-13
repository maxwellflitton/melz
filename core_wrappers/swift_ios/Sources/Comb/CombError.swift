import CComb
import Foundation

/// A call that failed.
///
/// `code` and `name` are a return code of comb.h, such as 3 and
/// `"COMB_ERR_INVALID_CONFIG"`. `Store.listTools` and `Store.callTool` also
/// throw this for a JSON-RPC error response, with its code, which is negative,
/// and the name `"JSONRPC_ERROR"`.
public struct CombError: Error, Equatable {
    public let code: Int
    public let name: String
    /// An explanation for people. The text may change in any release.
    public let message: String

    /// For a return code of comb.h.
    init(code: Int, message: String?) {
        self.code = code
        name = String(cString: comb_strerror(Int32(code)))
        self.message = message ?? "the call into libcomb failed"
    }

    /// For the `error` object of a JSON-RPC response.
    init(response error: [String: Any]) {
        code = error["code"] as? Int ?? 0
        name = "JSONRPC_ERROR"
        let parts = [error["message"], error["data"]].compactMap { $0 }
        message = parts.map { "\($0)" }.joined(separator: ": ")
    }
}

extension CombError: LocalizedError, CustomStringConvertible {
    public var description: String { "\(name): \(message)" }
    public var errorDescription: String? { description }
}
