#if OpenAPIGenerator
import EndpointsGeneratorConfig
import OpenAPIKit

struct Located<Value> {
    let value: Value
    let pointer: String
}

/// OpenAPIKit's String-keyed subscript uses Unicode canonical equivalence.
/// Wire references must match UTF-8 bytes, and diagnostics must retain the final
/// component's source pointer rather than the location of the referring object.
struct ComponentLookup {
    let components: OpenAPI.Components
    private let index = Index()

    /// Entries by component section, then by UTF-8 name. Each section is indexed on first use.
    private final class Index {
        var sections: [String: Any] = [:]

        func value<Value>(
            named name: String, section: String,
            entries: () -> OpenAPI.ComponentDictionary<Value>
        ) -> Value? {
            let key = Array(name.utf8)
            if let known = sections[section] as? [[UInt8]: Value] { return known[key] }
            var values: [[UInt8]: Value] = [:]
            for (component, value) in entries() { values[Array(component.rawValue.utf8)] = value }
            sections[section] = values
            return values[key]
        }
    }

    init(components: OpenAPI.Components) { self.components = components }

    func resolve<Value: ComponentDictionaryLocatable>(
        _ input: Either<OpenAPI.Reference<Value>, Value>,
        at pointer: String
    ) throws -> Located<Value> {
        var current = input
        var location = pointer
        var visited: Set<[UInt8]> = []
        while case .a(let reference) = current {
            guard let name = reference.jsonReference.name,
                visited.insert(Array(name.utf8)).inserted
            else { throw NameError("Cannot resolve local component reference") }
            location = "/components/" + Value.openAPIComponentsKey + "/" + pointerPart(name)
            switch Value.openAPIComponentsKeyPath {
            case .a(let keyPath):
                guard
                    let value = index.value(
                        named: name, section: Value.openAPIComponentsKey,
                        entries: { components[keyPath: keyPath] })
                else { throw NameError("Unknown component reference '\(name)'") }
                current = .b(value)
            case .b(let keyPath):
                guard
                    let value = index.value(
                        named: name, section: Value.openAPIComponentsKey,
                        entries: { components[keyPath: keyPath] })
                else { throw NameError("Unknown component reference '\(name)'") }
                current = value
            }
        }
        guard case .b(let value) = current else {
            preconditionFailure("Reference resolution did not terminate")
        }
        return Located(value: value, pointer: location)
    }

    /// Two-member nullable unions lower to their non-null member. Larger unions
    /// already have an explicit null case and must not get a second representation.
    func needsOptionalPayload(_ schema: JSONSchema) -> Bool {
        let resolved = (try? self.schema(schema)) ?? schema
        return schema.nullable || resolved.nullable || nullableMember(resolved) != nil
    }

    func schema(named name: String) throws -> JSONSchema {
        guard
            let schema = index.value(
                named: name, section: JSONSchema.openAPIComponentsKey,
                entries: { components.schemas })
        else { throw NameError("Unknown component reference '\(name)'") }
        return schema
    }

    func schema(_ input: JSONSchema) throws -> JSONSchema {
        var current = input
        var visited: Set<[UInt8]> = []
        while case .reference(let reference, _) = current.value {
            guard let name = reference.name, visited.insert(Array(name.utf8)).inserted
            else { throw NameError("Cannot resolve recursive component reference") }
            current = try schema(named: name)
        }
        return current
    }
}

func nullableMember(_ schema: JSONSchema) -> JSONSchema? {
    switch schema.value {
    case .one(let members, _), .any(let members, _):
        guard members.count == 2 else { return nil }
        let values = members.filter {
            if case .null = $0.value { return false }
            return true
        }
        return values.count == 1 ? values[0] : nil
    default: return nil
    }
}
#endif
