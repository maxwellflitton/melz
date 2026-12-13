import Foundation

/// A value in a note's frontmatter, which Obsidian calls properties.
enum Property: Decodable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case list([Property])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? value.decode(Int.self) {
            self = .int(int)
        } else if let double = try? value.decode(Double.self) {
            self = .double(double)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else {
            self = .list(try value.decode([Property].self))
        }
    }

    var yaml: String {
        switch self {
        case .null: "null"
        case .bool(let bool): "\(bool)"
        case .int(let int): "\(int)"
        case .double(let double): "\(double)"
        case .string(let string): quotedIfNeeded(string)
        case .list(let list): "[" + list.map(\.yaml).joined(separator: ", ") + "]"
        }
    }
}

/// Writes frontmatter back as YAML. `write_note` replaces the whole file, but
/// `get_note` returns the frontmatter as values and not as it was written. So
/// comments and layout are lost, and a nested map becomes text.
///
/// The title comes first, then the rest by name: JSON objects have no order here.
func properties(_ fields: [String: Property]) -> String {
    if fields.isEmpty { return "" }
    let names = fields.keys.sorted { $0 == "title" || ($1 != "title" && $0 < $1) }
    let lines = names.map { "\(quotedIfNeeded($0)): \(fields[$0]!.yaml)\n" }
    return "---\n" + lines.joined() + "---\n"
}

/// Plain words and dates stay as they are. The rest is quoted as in JSON, which
/// YAML reads the same way.
private func quotedIfNeeded(_ text: String) -> String {
    let date = /\d{4}-\d\d-\d\d(T\d\d:\d\d:\d\d)?/
    let words = /[A-Za-z][A-Za-z0-9_\/-]*( [A-Za-z0-9_\/-]+)*/
    // What YAML would not read as text.
    let reserved = ["true", "false", "yes", "no", "on", "off", "null", "y", "n"]
    if text.wholeMatch(of: date) != nil { return text }
    if text.wholeMatch(of: words) != nil, !reserved.contains(text.lowercased()) { return text }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return String(decoding: try! encoder.encode(text), as: UTF8.self)
}

extension String {
    /// The last part of a path, without `.md`.
    var fileName: String {
        let name = split(separator: "/").last.map(String.init) ?? self
        return name.hasSuffix(".md") ? String(name.dropLast(3)) : name
    }
}
