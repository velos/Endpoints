#if OpenAPIGenerator
import Foundation
import EndpointsGeneratorConfig

// The lowering/rendering boundary contains arrays and values only. No hash collection
// can silently acquire observable order when a renderer is extended.
extension HTTPMethod {
    var isSupported: Bool {
        switch self {
        case .get, .post, .put, .patch, .delete, .head: return true
        default: return false
        }
    }

    var uppercase: String { Naming.asciiUpper(rawValue) }
}

indirect enum TypeRef: Equatable {
    case string, int, int32, int64, double, bool, date, data, uuid, url, void
    case json
    case dictionary(TypeRef)
    case array(TypeRef)
    case optional(TypeRef)
    case named(String)

    var swift: String {
        switch self {
        case .string: return "String"
        case .int: return "Int"
        case .int32: return "Int32"
        case .int64: return "Int64"
        case .double: return "Double"
        case .bool: return "Bool"
        case .date: return "Date"
        case .data: return "Data"
        case .uuid: return "UUID"
        case .url: return "URL"
        case .void: return "Void"
        case .json: return "JSONValue"
        case .dictionary(let value): return "[String: \(value.swift)]"
        case .array(let item): return "[\(item.swift)]"
        case .optional(let item): return item.swift + "?"
        case .named(let path): return path
        }
    }

    /// The type inside any arrays, dictionaries, and optionals.
    var element: TypeRef {
        switch self {
        case .array(let item), .optional(let item), .dictionary(let item): return item.element
        default: return self
        }
    }

    var unwrapped: TypeRef {
        if case .optional(let item) = self { return item }
        return self
    }
}

enum Presence { case optional, requiredNullable, required }

struct Property {
    var name: String
    var wire: String
    var type: TypeRef
    var presence: Presence
    var docs: [String] = []
    var deprecated = false
    var queryStyle = QueryStyle.form
    /// Whether the value is stored separately. See `Module.chooseIndirectStorage(limit:)`.
    var isIndirect = false

    var storageName: String {
        deprecated ? "_" + name.replacingOccurrences(of: "`", with: "") : name
    }
}

enum QueryStyle {
    /// A scalar, or an array that repeats its key.
    case form
    case commaSeparated
    case deepObject
}

struct EnumValue {
    var name: String
    var raw: String
}

enum StatusMatch: Equatable {
    case code(Int)
    case range(Int)
    case fallback

    var pattern: String {
        switch self {
        case .code(let status): return String(status)
        case .range(let hundreds): return "\(hundreds * 100)..<\((hundreds + 1) * 100)"
        case .fallback: return "default"
        }
    }
}

struct StatusOutcome {
    var name: String
    var match: StatusMatch
    var payload: TypeRef?
    var docs: [String] = []
    var rawBody = false
}

struct ParameterConformance {
    var typeName: String
    var deprecated = false
}

struct TypeDecl {
    enum Kind {
        case structure, openEnum, closedEnum, unknownCaseEnum, statusUnion
        case alias(TypeRef)
        case union(exclusive: Bool, variants: [TypeRef?])
        case booleanLiteral(Bool)

        /// Whether decoding accepts undeclared values, so only `knownValues` tells them apart.
        var acceptsUnknownValues: Bool {
            switch self {
            case .openEnum, .unknownCaseEnum: return true
            default: return false
            }
        }
    }
    var name: String
    var kind: Kind
    var pointer = ""
    var namingTarget: NameTarget? = nil
    var properties: [Property] = []
    var additionalProperties: TypeRef?
    /// Whether a union stores its payload separately. See `Module.chooseIndirectStorage(limit:)`.
    var isIndirect = false
    /// Whether the type is only ever sent, in a form or a query. Without decoding, a large
    /// API's request types compile much faster.
    var isEncodeOnly = false

    var dependencies: [TypeRef] {
        var types = properties.map(\.type) + outcomes.compactMap(\.payload)
        if let additionalProperties { types.append(additionalProperties) }
        switch kind {
        case .alias(let type): types.append(type)
        case .union(_, let variants): types += variants.compactMap { $0 }
        default: break
        }
        return types
    }
    var enumRawType: TypeRef = .string
    var values: [EnumValue] = []
    var outcomes: [StatusOutcome] = []
    var nested: [TypeDecl] = []
    var docs: [String] = []
    var deprecated = false

    var conformances: String { (isEncodeOnly ? "Encodable" : "Codable") + ", Hashable, Sendable" }

    func encodeOnly() -> TypeDecl {
        var result = self
        result.isEncodeOnly = true
        result.nested = nested.map { $0.encodeOnly() }
        return result
    }
}

struct EnvironmentDecl {
    var name: String
    var url: String
    var docs: [String]
}

struct ServerDecl {
    var customType: String?
    var typical = false
    var environments: [EnvironmentDecl] = []
    var defaultEnvironment = ""
    var securityDocs: [String] = []
}

enum PathSegment {
    case literal(String)
    case parameter(String)
}

/// Computed paths encode each parameter through PathRepresentable while keeping
/// literal template separators. Lowering chooses the strategy; rendering spells it.
enum EndpointPath {
    case template([PathSegment])
    case computed([PathSegment])
}

struct FixedHeader {
    var name: String
    var value: String
}

struct EndpointDecl {
    var name: String
    var method: HTTPMethod
    var path: EndpointPath = .template([])
    var pointer = ""
    var pathParams: [Property] = []
    var queryParams: [Property] = []
    var headerParams: [Property] = []
    var body: TypeRef?
    /// How to write a form body, or nil for JSON.
    var bodyForm: FormStyles?
    var bodyIsOptional = false
    var response: TypeRef = .void
    var errorResponse: TypeRef?
    var responseOutcomes: [StatusOutcome] = []
    var errorOutcomes: [StatusOutcome] = []
    var bodyUsesDate = false
    var responseUsesDate = false
    var errorUsesDate = false
    var noAuth = false
    var fixedHeaders: [FixedHeader] = []
    var nested: [TypeDecl] = []
    var docs: [String] = []
    var deprecated = false
}

struct Module {
    var namespace: String
    var access: AccessLevel
    var title: String
    var server: ServerDecl
    var nonisolatedTypes = false
    var schemas: [TypeDecl] = []
    var endpoints: [EndpointDecl] = []
    var usesDate = false
    var usesJSONValue = false
    var usesOpenRecords = false
    var usesIndirect = false
    var parameterConformances: [ParameterConformance] = []

    var declarationsByName: [String: TypeDecl] {
        var declarations: [String: TypeDecl] = [:]
        func collect(_ declaration: TypeDecl, parent: String) {
            let path = parent + "." + declaration.name
            declarations[path] = declaration
            for child in declaration.nested { collect(child, parent: path) }
        }
        for schema in schemas { collect(schema, parent: namespace) }
        for endpoint in endpoints {
            for declaration in endpoint.nested {
                collect(declaration, parent: namespace + "." + endpoint.name)
            }
        }
        return declarations
    }

    /// The declarations that hold a Date, directly or through another declaration.
    private func declarationsInvolvingDate(_ declarations: [String: TypeDecl]) -> Set<String> {
        var dependents: [String: [String]] = [:]
        var pending: [String] = []
        var result: Set<String> = []
        for (name, declaration) in declarations {
            for type in declaration.dependencies {
                switch type.element {
                case .date: if result.insert(name).inserted { pending.append(name) }
                case .named(let dependency): dependents[dependency, default: []].append(name)
                default: break
                }
            }
        }
        while let name = pending.popLast() {
            for dependent in dependents[name] ?? [] where result.insert(dependent).inserted {
                pending.append(dependent)
            }
        }
        return result
    }

    mutating func resolveDateUsage() {
        let declarations = declarationsByName
        func containsJSON(_ type: TypeRef) -> Bool {
            switch type {
            case .json: return true
            case .array(let element), .optional(let element), .dictionary(let element):
                return containsJSON(element)
            default: return false
            }
        }
        usesOpenRecords = declarations.values.contains { $0.additionalProperties != nil }
        usesJSONValue = declarations.values.contains {
            if case .union(false, _) = $0.kind, !$0.isEncodeOnly { return true }
            return $0.dependencies.contains(where: containsJSON)
        } || endpoints.contains {
            ([$0.body, $0.response, $0.errorResponse].compactMap { $0 } + $0.queryParams.map(\.type))
                .contains(where: containsJSON)
        }
        let dated = declarationsInvolvingDate(declarations)
        func involvesDate(_ type: TypeRef) -> Bool {
            switch type {
            case .date: return true
            case .array(let element), .optional(let element), .dictionary(let element):
                return involvesDate(element)
            case .named(let name): return dated.contains(name)
            default: return false
            }
        }
        func enumDeclaration(_ type: TypeRef) -> String? {
            switch type {
            case .array(let element), .optional(let element): return enumDeclaration(element)
            case .named(let name):
                guard let declaration = declarations[name] else { return nil }
                switch declaration.kind {
                case .openEnum, .closedEnum, .unknownCaseEnum: return name
                case .alias(let target): return enumDeclaration(target)
                default: return nil
                }
            default: return nil
            }
        }
        var conforming: Set<String> = []
        for endpoint in endpoints {
            for property in endpoint.pathParams + endpoint.queryParams
            where property.queryStyle != .deepObject {
                if let name = enumDeclaration(property.type),
                    conforming.insert(name).inserted
                {
                    let nestedInEndpoint = name.hasPrefix(namespace + "." + endpoint.name + ".")
                    parameterConformances.append(
                        ParameterConformance(
                            typeName: name, deprecated: endpoint.deprecated && nestedInEndpoint))
                }
            }
        }
        parameterConformances.sort { utf8Less($0.typeName, $1.typeName) }
        // JSONCoding remains available for the four-file output contract. Emit the
        // RFC 3339 helper only if a retained schema or endpoint actually uses Date.
        usesDate = schemas.contains { involvesDate(.named(namespace + "." + $0.name)) }
        for index in endpoints.indices {
            // The form encoder writes dates itself.
            endpoints[index].bodyUsesDate =
                endpoints[index].bodyForm == nil
                && endpoints[index].body.map(involvesDate) ?? false
            endpoints[index].responseUsesDate = involvesDate(endpoints[index].response)
            endpoints[index].errorUsesDate =
                endpoints[index].errorResponse.map(involvesDate) ?? false
            usesDate =
                usesDate || endpoints[index].bodyUsesDate
                || endpoints[index].responseUsesDate || endpoints[index].errorUsesDate
        }
    }
}
#endif
