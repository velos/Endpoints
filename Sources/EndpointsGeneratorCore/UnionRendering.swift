#if OpenAPIGenerator
extension Rendering {
    /// Untagged payloads use the original wire value, not Swift's enum representation.
    func union(
        _ declaration: TypeDecl, exclusive: Bool, variants: [TypeRef?], _ writer: inout CodeWriter
    ) {
        let indirect = declaration.isIndirect ? "indirect " : ""
        writer.line(
            "\(typeAccess)\(indirect)enum \(declaration.name): \(declaration.conformances) {")
        writer.indent()
        for (index, variant) in variants.enumerated() {
            let payload = variant.map { "(" + $0.swift + ")" } ?? ""
            writer.line("case option\(index + 1)\(payload)")
        }
        // Only decoding can match more than one alternative.
        let hasMultiple = !exclusive && !declaration.isEncodeOnly
        if hasMultiple {
            writer.line("/// More than one schema matched. Keep the entire original JSON value.")
            writer.line("case multiple(JSONValue)")
        }
        for child in declaration.nested {
            writer.line()
            render(child, &writer)
        }
        writer.line()
        if !declaration.isEncodeOnly {
            unionDecoding(exclusive: exclusive, variants: variants, &writer)
            writer.line()
        }
        writer.line("\(access)func encode(to encoder: any Encoder) throws {")
        writer.indent()
        writer.line("var container = encoder.singleValueContainer()")
        writer.line("switch self {")
        for (index, variant) in variants.enumerated() {
            let name = "option\(index + 1)"
            if variant != nil {
                writer.line("case .\(name)(let value): try container.encode(value)")
            } else {
                writer.line("case .\(name): try container.encodeNil()")
            }
        }
        if hasMultiple { writer.line("case .multiple(let value): try container.encode(value)") }
        writer.line("}")
        writer.outdent()
        writer.line("}")
        writer.outdent()
        writer.line("}")
    }

    private func unionDecoding(
        exclusive: Bool, variants: [TypeRef?], _ writer: inout CodeWriter
    ) {
        writer.line("\(access)init(from decoder: any Decoder) throws {")
        writer.indent()
        writer.line("let container = try decoder.singleValueContainer()")
        writer.line("var matches: [Self] = []")
        let checks = enumChecks(for: variants)
        for (index, variant) in variants.enumerated() {
            let name = "option\(index + 1)"
            if let variant {
                writer.line("if let value = try? container.decode(\(variant.swift).self)\(checks[index]) {")
                writer.indent()
                writer.line("matches.append(.\(name)(value))")
                writer.outdent()
                writer.line("}")
            } else {
                writer.line("if container.decodeNil() { matches.append(.\(name)) }")
            }
        }
        if !exclusive {
            writer.line("if matches.count > 1 {")
            writer.indent()
            writer.line("self = .multiple(try container.decode(JSONValue.self))")
            writer.line("return")
            writer.outdent()
            writer.line("}")
        }
        let expected = exclusive ? "exactly one oneOf variant" : "at least one anyOf variant"
        writer.line("guard matches.count == 1, let match = matches.first else {")
        writer.indent()
        writer.line("throw DecodingError.dataCorruptedError(")
        writer.indent()
        writer.line("in: container, debugDescription: \"Expected \(expected), matched \\(matches.count).\")")
        writer.outdent()
        writer.outdent()
        writer.line("}")
        writer.line("self = match")
        writer.outdent()
        writer.line("}")
    }

    /// An extensible enum accepts any raw value. Only constrain it when matching
    /// a union alternative, leaving unrelated fields and standalone models open.
    private func enumChecks(for variants: [TypeRef?]) -> [String] {
        func resolve(_ type: TypeRef) -> TypeDecl? {
            guard case .named(let name) = type.unwrapped, let declaration = declarations[name]
            else { return nil }
            if case .alias(let target) = declaration.kind { return resolve(target) }
            return declaration
        }

        let alternatives = variants.map { $0.flatMap(resolve) }
        var domains: [[UInt8]: Set<Set<String>>] = [:]
        for alternative in alternatives {
            for field in alternative?.properties ?? [] where !field.deprecated {
                guard let tag = resolve(field.type), tag.kind.acceptsUnknownValues else { continue }
                domains[Array(field.wire.utf8), default: []].insert(Set(tag.values.map(\.raw)))
            }
        }
        return zip(variants, alternatives).map { type, alternative in
            guard let type, let alternative else { return "" }
            if alternative.kind.acceptsUnknownValues {
                return ", \(type.swift).knownValues.contains(value)"
            }
            var checks = ""
            for field in alternative.properties where !field.deprecated {
                guard let sets = domains[Array(field.wire.utf8)], sets.count > 1,
                    resolve(field.type)?.kind.acceptsUnknownValues == true
                else { continue }
                let contains = "\(field.type.unwrapped.swift).knownValues.contains"
                if case .optional = field.type {
                    checks += ", value.\(field.name).map(\(contains)) ?? true"
                } else {
                    checks += ", \(contains)(value.\(field.name))"
                }
            }
            return checks
        }
    }

    func booleanLiteral(_ name: String, value: Bool, _ writer: inout CodeWriter) {
        writer.line("""
            \(typeAccess)struct \(name): Codable, Hashable, Sendable {
                \(access)let rawValue = \(value)

                \(access)init() {}

                \(access)init(from decoder: any Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    guard try container.decode(Bool.self) == \(value) else {
                        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected \(value)")
                    }
                }

                \(access)func encode(to encoder: any Encoder) throws {
                    var container = encoder.singleValueContainer()
                    try container.encode(rawValue)
                }
            }
            """)
    }

    func jsonValue(_ writer: inout CodeWriter) {
        writer.line("""
            \(typeAccess)enum JSONValue: Codable, Hashable, Sendable {
                case null
                case bool(Bool)
                case number(Foundation.Decimal)
                case string(String)
                case array([JSONValue])
                case object([String: JSONValue])

                \(access)init(from decoder: any Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if container.decodeNil() { self = .null }
                    else if let value = try? container.decode(Bool.self) { self = .bool(value) }
                    else if let value = try? container.decode(Foundation.Decimal.self) { self = .number(value) }
                    else if let value = try? container.decode(String.self) { self = .string(value) }
                    else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
                    else { self = .object(try container.decode([String: JSONValue].self)) }
                }

                \(access)func encode(to encoder: any Encoder) throws {
                    var container = encoder.singleValueContainer()
                    switch self {
                    case .null: try container.encodeNil()
                    case .bool(let value): try container.encode(value)
                    case .number(let value): try container.encode(value)
                    case .string(let value): try container.encode(value)
                    case .array(let value): try container.encode(value)
                    case .object(let value): try container.encode(value)
                    }
                }
            }
            """)
    }
}
#endif
