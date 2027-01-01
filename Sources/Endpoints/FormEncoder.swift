import Foundation

/// An encoder that transforms an `Encodable` body into `application/x-www-form-urlencoded`.
///
/// Use this encoder by overriding ``Endpoint/bodyEncoder``. The body must encode as named
/// fields, like a struct or a dictionary with `String` keys.
///
/// Fields are sent in key order, so equal bodies produce equal bytes. A form has no way to
/// write `null`, an empty array, or an empty object, so those are left out.
public struct FormEncoder: EncoderType, Sendable {

    /// How a field that holds an array or an object is written.
    public enum Style: Sendable, Hashable {
        /// Brackets address each nested value: `card[number]=4242` and `items[0][price]=p_1`.
        case deepObject

        /// The OpenAPI default. An array repeats its field, `tag=a&tag=b`, and an object
        /// is sent as JSON text.
        case form
    }

    /// The style of every field that isn't in ``styles``.
    public var style: Style

    /// Styles for individual fields of the body, by name.
    public var styles: [String: Style]

    /// Creates a form encoder.
    /// - Parameters:
    ///   - style: How to write fields that hold an array or an object.
    ///   - styles: Exceptions to `style`, by the name of a field of the body.
    public init(style: Style = .deepObject, styles: [String: Style] = [:]) {
        self.style = style
        self.styles = styles
    }

    public static var contentType: String? { "application/x-www-form-urlencoded" }

    /// Encodes `value` as form fields.
    ///
    /// A `Date` is written as an RFC 3339 date-time in UTC, and `Data` as base64.
    public func encode<T: Encodable>(_ value: T) throws -> Data {
        guard case .object(let fields)? = try FormNode(encoding: value)?.value else {
            throw EncodingError.invalidValue(
                value,
                .init(codingPath: [], debugDescription: "A form body must encode as named fields."))
        }
        var pairs: [(name: String, value: String)] = []
        for (name, node) in fields.sorted(by: { $0.key < $1.key }) {
            try node.appendPairs(named: name, style: styles[name] ?? style, to: &pairs)
        }
        let form = pairs.map { $0.name.formEscaped + "=" + $0.value.formEscaped }
        return Data(form.joined(separator: "&").utf8)
    }
}

extension String {
    /// Percent-encodes everything except RFC 3986 unreserved characters.
    var formEscaped: String {
        addingPercentEncoding(withAllowedCharacters: .formUnreserved) ?? ""
    }
}

extension CharacterSet {
    fileprivate static let formUnreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// A value captured from an `Encodable`, before it has a name in the form.
///
/// Containers are references so that nested and super encoders can fill them in later.
final class FormNode {
    enum Value {
        case null
        case string(String)
        /// A number or Boolean, which JSON text leaves unquoted.
        case literal(String)
        case array([FormNode])
        case object([String: FormNode])
    }

    var value: Value?

    init() {}

    /// Returns nil when `value` encodes nothing at all.
    convenience init?(encoding value: any Encodable) throws {
        self.init()
        try encode(value, at: [])
        if self.value == nil { return nil }
    }

    func encode(_ value: any Encodable, at codingPath: [any CodingKey]) throws {
        switch value {
        case let value as Date: self.value = .string(try Self.dateTime(value, at: codingPath))
        case let value as Data: self.value = .string(value.base64EncodedString())
        case let value as URL: self.value = .string(value.absoluteString)
        case let value as Decimal:
            guard !value.isNaN else { throw Self.nonFinite(value, at: codingPath) }
            self.value = .literal(value.description)
        default:
            try value.encode(to: FormNodeEncoder(node: self, codingPath: codingPath))
        }
    }

    func encodeNumber(
        _ value: some BinaryFloatingPoint & LosslessStringConvertible,
        at codingPath: [any CodingKey]
    ) throws {
        guard value.isFinite else { throw Self.nonFinite(value, at: codingPath) }
        let text = value.description
        self.value = .literal(text.hasSuffix(".0") ? String(text.dropLast(2)) : text)
    }

    func appendPairs(
        named name: String, style: FormEncoder.Style, to pairs: inout [(name: String, value: String)]
    ) throws {
        switch (value, style) {
        case (nil, _), (.null, _): break
        case (.string(let text), _), (.literal(let text), _): pairs.append((name, text))
        case (.array(let elements), .deepObject):
            var index = 0
            for element in elements where !element.isOmitted {
                try element.appendPairs(named: "\(name)[\(index)]", style: style, to: &pairs)
                index += 1
            }
        case (.object(let fields), .deepObject):
            for (key, field) in fields.sorted(by: { $0.key < $1.key }) {
                try field.appendPairs(named: "\(name)[\(key)]", style: style, to: &pairs)
            }
        case (.array(let elements), .form):
            for element in elements where !element.isOmitted {
                switch element.value {
                case .array, .object: pairs.append((name, try element.json()))
                default: try element.appendPairs(named: name, style: style, to: &pairs)
                }
            }
        case (.object(let fields), .form):
            if !fields.isEmpty { pairs.append((name, try json())) }
        }
    }

    /// Whether the value writes no pairs, so it shouldn't use up an array index.
    private var isOmitted: Bool {
        switch value {
        case nil, .null: return true
        case .string, .literal: return false
        case .array(let elements): return elements.allSatisfy(\.isOmitted)
        case .object(let fields): return fields.values.allSatisfy(\.isOmitted)
        }
    }

    private func json() throws -> String {
        switch value {
        case nil, .null: return "null"
        case .literal(let text): return text
        case .string(let text):
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            // Encoding an array keeps this working before top-level strings were allowed.
            let array = String(decoding: try encoder.encode([text]), as: UTF8.self)
            return String(array.dropFirst().dropLast())
        case .array(let elements):
            return "[" + (try elements.map { try $0.json() }).joined(separator: ",") + "]"
        case .object(let fields):
            let members = try fields.sorted(by: { $0.key < $1.key }).map { key, field in
                let name = FormNode()
                name.value = .string(key)
                return try name.json() + ":" + field.json()
            }
            return "{" + members.joined(separator: ",") + "}"
        }
    }

    private static func nonFinite(_ value: Any, at codingPath: [any CodingKey]) -> EncodingError {
        .invalidValue(
            value, .init(codingPath: codingPath, debugDescription: "A form can't hold a non-finite number."))
    }

    private static func dateTime(_ date: Date, at codingPath: [any CodingKey]) throws -> String {
        let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
        // Years 0000 through 9999, which is what RFC 3339 can write.
        guard milliseconds.isFinite, milliseconds >= -62_167_219_200_000,
            milliseconds < 253_402_300_800_000
        else {
            // Use seconds: describing a non-finite Date traps on Linux.
            throw EncodingError.invalidValue(
                date.timeIntervalSince1970,
                .init(
                    codingPath: codingPath,
                    debugDescription: "Expected a finite date-time in years 0000 through 9999."))
        }
        // The formatter truncates fractions that binary seconds can't hold exactly, so it
        // only writes the whole seconds.
        let seconds = (milliseconds / 1000).rounded(.down)
        let fraction = String(Int(milliseconds - seconds * 1000))
        let whole = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
        return whole.dropLast() + "." + String(repeating: "0", count: 3 - fraction.count) + fraction + "Z"
    }
}

private struct FormNodeEncoder: Encoder {
    let node: FormNode
    let codingPath: [any CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        if case .object = node.value {} else { node.value = .object([:]) }
        return KeyedEncodingContainer(KeyedContainer(node: node, codingPath: codingPath))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        if case .array = node.value {} else { node.value = .array([]) }
        return UnkeyedContainer(node: node, codingPath: codingPath)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        SingleValueContainer(node: node, codingPath: codingPath)
    }
}

private struct KeyedContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let node: FormNode
    let codingPath: [any CodingKey]

    private func child(_ key: any CodingKey) -> FormNodeEncoder {
        let child = FormNode()
        if case .object(var fields) = node.value {
            node.value = nil  // Leaves `fields` uniquely referenced, so adding a key doesn't copy.
            fields[key.stringValue] = child
            node.value = .object(fields)
        }
        return FormNodeEncoder(node: child, codingPath: codingPath + [key])
    }

    mutating func encodeNil(forKey key: Key) throws { child(key).node.value = .null }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        let child = child(key)
        try child.node.encode(value, at: child.codingPath)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type, forKey key: Key
    ) -> KeyedEncodingContainer<NestedKey> {
        child(key).container(keyedBy: keyType)
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        child(key).unkeyedContainer()
    }

    mutating func superEncoder() -> any Encoder { child(SuperKey()) }
    mutating func superEncoder(forKey key: Key) -> any Encoder { child(key) }
}

private struct SuperKey: CodingKey {
    var stringValue: String { "super" }
    var intValue: Int? { nil }
    init() {}
    init?(stringValue: String) { nil }
    init?(intValue: Int) { nil }
}

private struct IndexKey: CodingKey {
    let index: Int
    var stringValue: String { "Index \(index)" }
    var intValue: Int? { index }
    init(_ index: Int) { self.index = index }
    init?(stringValue: String) { nil }
    init?(intValue: Int) { self.init(intValue) }
}

private struct UnkeyedContainer: UnkeyedEncodingContainer {
    let node: FormNode
    let codingPath: [any CodingKey]
    var count: Int {
        guard case .array(let elements) = node.value else { return 0 }
        return elements.count
    }

    private func child() -> FormNodeEncoder {
        let child = FormNode()
        let key = IndexKey(count)
        if case .array(var elements) = node.value {
            node.value = nil  // Leaves `elements` uniquely referenced, so appending doesn't copy.
            elements.append(child)
            node.value = .array(elements)
        }
        return FormNodeEncoder(node: child, codingPath: codingPath + [key])
    }

    mutating func encodeNil() throws { child().node.value = .null }

    mutating func encode<T: Encodable>(_ value: T) throws {
        let child = child()
        try child.node.encode(value, at: child.codingPath)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy keyType: NestedKey.Type
    ) -> KeyedEncodingContainer<NestedKey> {
        child().container(keyedBy: keyType)
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        child().unkeyedContainer()
    }

    mutating func superEncoder() -> any Encoder { child() }
}

private struct SingleValueContainer: SingleValueEncodingContainer {
    let node: FormNode
    let codingPath: [any CodingKey]

    mutating func encodeNil() throws { node.value = .null }
    mutating func encode(_ value: Bool) throws { node.value = .literal(value ? "true" : "false") }
    mutating func encode(_ value: String) throws { node.value = .string(value) }
    mutating func encode(_ value: Double) throws { try node.encodeNumber(value, at: codingPath) }
    mutating func encode(_ value: Float) throws { try node.encodeNumber(value, at: codingPath) }
    mutating func encode(_ value: Int) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: Int8) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: Int16) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: Int32) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: Int64) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: UInt) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: UInt8) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: UInt16) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: UInt32) throws { node.value = .literal(String(value)) }
    mutating func encode(_ value: UInt64) throws { node.value = .literal(String(value)) }
    mutating func encode<T: Encodable>(_ value: T) throws { try node.encode(value, at: codingPath) }
}
