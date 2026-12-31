#if OpenAPIGenerator
import Foundation
import Yams

public struct Diagnostic: Equatable, Sendable {
    public enum Severity: String, Sendable { case error, warning, note }
    public let path: String
    public let line: Int
    public let column: Int
    public let pointer: String
    public let severity: Severity
    public let message: String
    var includesPointer = true
    public var formatted: String {
        let singleLine =
            message
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        let suffix = includesPointer ? " [#\(pointer)]" : ""
        return "\(path):\(line):\(column): \(severity.rawValue): \(singleLine)" + suffix
    }
    static func less(_ lhs: Self, _ rhs: Self) -> Bool {
        if !wireEqual(lhs.path, rhs.path) { return utf8Less(lhs.path, rhs.path) }
        if lhs.line != rhs.line { return lhs.line < rhs.line }
        if lhs.column != rhs.column { return lhs.column < rhs.column }
        if !wireEqual(lhs.pointer, rhs.pointer) { return utf8Less(lhs.pointer, rhs.pointer) }
        if !wireEqual(lhs.message, rhs.message) { return utf8Less(lhs.message, rhs.message) }
        return utf8Less(lhs.severity.rawValue, rhs.severity.rawValue)
    }
}

func pointerPart(_ value: String) -> String {
    guard value.utf8.contains(where: { $0 == UInt8(ascii: "~") || $0 == UInt8(ascii: "/") })
    else { return value }
    return value.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
}

private func unescapedPointerPart(_ part: Substring) -> String {
    guard part.utf8.contains(UInt8(ascii: "~")) else { return String(part) }
    return part.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
}

/// A document node whose children are indexed the first time they're looked up, so
/// resolving a pointer doesn't rescan every sibling. Keys compare as UTF-8 bytes.
private final class IndexedNode {
    let key: Node?
    let value: Node
    private lazy var members: [[UInt8]: IndexedNode] = {
        var members: [[UInt8]: IndexedNode] = [:]
        for pair in value.mapping ?? [:] {
            guard let name = pair.key.string.map({ Array($0.utf8) }), members[name] == nil
            else { continue }
            members[name] = IndexedNode(key: pair.key, value: pair.value)
        }
        return members
    }()
    private lazy var elements: [IndexedNode] = (value.sequence ?? []).map {
        IndexedNode(key: nil, value: $0)
    }

    init(key: Node?, value: Node) {
        self.key = key
        self.value = value
    }

    func child(_ name: String) -> IndexedNode? {
        if value.mapping != nil { return members[Array(name.utf8)] }
        guard value.sequence != nil, let index = Int(name), elements.indices.contains(index)
        else { return nil }
        return elements[index]
    }
}

struct Source {
    let path: String
    let root: Node?
    var swiftText: String?
    private let index: IndexedNode?

    init(path: String, root: Node?, swiftText: String? = nil) {
        self.path = path
        self.root = root
        self.swiftText = swiftText
        index = root.map { IndexedNode(key: nil, value: $0) }
    }

    private func indexedNode(at pointer: String) -> IndexedNode? {
        var node = index
        for part in pointer.split(separator: "/", omittingEmptySubsequences: false).dropFirst() {
            node = node?.child(unescapedPointerPart(part))
            if node == nil { return nil }
        }
        return node
    }

    func node(at pointer: String) -> Node? { indexedNode(at: pointer)?.value }
    /// The pointer identifies a value, but the source diagnostic belongs on its
    /// authored mapping key. For a missing field, fall back to the closest parent.
    private func keyNode(at pointer: String) -> Node? {
        guard let separator = pointer.lastIndex(of: "/") else { return root }
        if let node = indexedNode(at: pointer) { return node.key ?? node.value }
        return keyNode(at: String(pointer[..<separator]))
    }

    /// Prefer a complete target on one line, then its leading wire value, then any value.
    private func swiftDiagnosticLine(at pointer: String, in text: String) -> Int {
        func wires(_ node: Node?) -> [String] {
            if let text = node?.string { return [text] }
            return (node?.mapping ?? [:]).flatMap { pair in
                ["name", "method", "location"].contains(pair.key.string ?? "")
                    ? [] : wires(pair.value)
            }
        }
        let renamePointer = pointer.hasPrefix("/renames/")
            ? "/" + pointer.split(separator: "/").prefix(2).joined(separator: "/") : nil
        let target = node(at: renamePointer ?? pointer)
        let values = wires(target)
        func qualifiers(_ node: Node?) -> [String] {
            (node?.mapping ?? [:]).flatMap { pair -> [String] in
                if ["method", "location"].contains(pair.key.string ?? ""),
                    let value = pair.value.string
                {
                    return ["." + value]
                }
                return qualifiers(pair.value)
            }
        }
        // Query/header targets can share all quoted values; prefer their enum spelling.
        let distinctions = qualifiers(target)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        func contains(_ line: Substring, _ value: String) -> Bool {
            line.range(of: swiftLiteral(value), options: .literal) != nil
        }
        let complete = lines.indices.filter { index in
            !values.isEmpty && values.allSatisfy { contains(lines[index], $0) }
        }
        let qualified = complete.first { index in
            distinctions.allSatisfy { lines[index].range(of: $0, options: .literal) != nil }
        }
        let leading = values.first.flatMap { value in
            lines.firstIndex { contains($0, value) }
        }
        let any = lines.firstIndex { line in values.contains { contains(line, $0) } }
        return (qualified ?? complete.first ?? leading ?? any ?? 0) + 1
    }

    func diagnostic(
        _ message: String, _ pointer: String = "", _ severity: Diagnostic.Severity = .error
    ) -> Diagnostic {
        if let swiftText {
            return Diagnostic(
                path: path, line: swiftDiagnosticLine(at: pointer, in: swiftText), column: 1,
                pointer: pointer, severity: severity, message: message,
                includesPointer: pointer != "/renames" && !pointer.hasPrefix("/renames/"))
        }
        let mark = keyNode(at: pointer)?.mark ?? node(at: pointer)?.mark
        return Diagnostic(
            path: path, line: mark?.line ?? 1, column: mark?.column ?? 1, pointer: pointer,
            severity: severity, message: message)
    }
}

func yamlFailure(_ error: Error, path: String, message: String) -> Diagnostic {
    let mark: Mark?
    switch error as? YamlError {
    case .scanner(_, _, let position, _), .parser(_, _, let position, _),
        .composer(_, _, let position, _):
        mark = position
    case .duplicatedKeysInMapping(_, let context): mark = context.mark
    default: mark = nil
    }
    return Diagnostic(
        path: path, line: mark?.line ?? 1, column: mark?.column ?? 1, pointer: "",
        severity: .error, message: message)
}
#endif
