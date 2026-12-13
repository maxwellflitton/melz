import Comb
import Foundation
import XCTest

/// Runs core/tests/conformance. The case format is documented in the book under
/// Reference, Conformance Suite.
final class ConformanceTests: XCTestCase {
    func testCases() throws {
        let files = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        XCTAssertFalse(files.isEmpty, "no cases found")
        for file in files.sorted(by: { $0.path < $1.path }) {
            let text = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "{{comb_version}}", with: Comb.version)
            let root = try XCTUnwrap(parse(text) as? [String: Any])
            let steps = try XCTUnwrap(root["steps"] as? [[String: Any]])
            XCTAssertFalse(steps.isEmpty, file.lastPathComponent)

            let store = try Comb.Store(config: serialize(XCTUnwrap(root["config"])))
            for (index, step) in steps.enumerated() {
                let reply = try store.handle(serialize(XCTUnwrap(step["request"])))
                let got = try reply.map { try markStructured(parse($0)) } ?? NSNull()
                XCTAssert(
                    matches(try XCTUnwrap(step["response"]), got),
                    "\(file.lastPathComponent) step \(index + 1): \(reply?.prefix(2000) ?? "no response")")
            }
        }
    }

    /// Replaces the text of a result with a placeholder if it says the same as
    /// `structuredContent`.
    private func markStructured(_ response: Any) throws -> Any {
        guard var response = response as? [String: Any],
            var result = response["result"] as? [String: Any],
            let structured = result["structuredContent"],
            var content = result["content"] as? [[String: Any]],
            let text = content.first?["text"] as? String
        else { return response }
        if try matches(structured, parse(text)) { content[0]["text"] = "{{structured}}" }
        result["content"] = content
        response["result"] = result
        return response
    }

    /// Stricter than `isEqual`, which takes 1, 1.0 and true for the same.
    private func matches(_ want: Any, _ got: Any) -> Bool {
        switch (want, got) {
        case (let want as [String: Any], let got as [String: Any]):
            return want.count == got.count
                && want.allSatisfy { key, value in got[key].map { matches(value, $0) } ?? false }
        case (let want as [Any], let got as [Any]):
            return want.count == got.count && zip(want, got).allSatisfy { matches($0, $1) }
        case (let want as String, let got as String):
            // By bytes, because == ignores how accents are encoded.
            return want == "{{since}}" || want.utf8.elementsEqual(got.utf8)
        case (let want as NSNumber, let got as NSNumber):
            return CFGetTypeID(want) == CFGetTypeID(got)
                && isFloat(want) == isFloat(got) && want == got
        default:
            return want is NSNull && got is NSNull
        }
    }

    private func isFloat(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFNumberGetTypeID() && CFNumberIsFloatType(number)
    }

    private func parse(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }

    private func serialize(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        return String(decoding: data, as: UTF8.self)
    }
}
