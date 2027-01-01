#if OpenAPIGenerator
import EndpointsGeneratorConfig
import OpenAPIKit

/// Shared by inventory and lowering so unsupported locations never acquire another role.
func supportedParameterLocation(_ location: OpenAPI.Parameter.Context.Location)
    -> ParameterLocation?
{
    switch location {
    case .path: return .path
    case .query: return .query
    case .header: return .header
    case .cookie, .querystring: return nil
    }
}

struct SelectedMedia {
    let name: String
    let value: OpenAPI.Content
    let pointer: String
}

func selectedMedia(
    _ content: OpenAPI.Content.Map, pointer: String, lookup: ComponentLookup,
    prefersForms: Bool = false
) throws -> SelectedMedia? {
    let items = Array(content)
    guard
        let selected = items.first(where: { $0.key.rawValue == "application/json" })
            ?? items.first(where: { $0.key.rawValue.hasSuffix("+json") })
            ?? items.first(where: { prefersForms && isForm($0.key.rawValue) }) ?? items.first
    else { return nil }
    let located = try lookup.resolve(
        selected.value, at: pointer + "/" + pointerPart(selected.key.rawValue))
    return SelectedMedia(
        name: selected.key.rawValue, value: located.value, pointer: located.pointer)
}

func isJSON(_ media: String) -> Bool { media == "application/json" || media.hasSuffix("+json") }

func isForm(_ media: String) -> Bool { media == "application/x-www-form-urlencoded" }

struct RequestBody {
    let media: SelectedMedia
    let schema: JSONSchema
    /// How to write the body's fields, or nil for JSON.
    let form: FormStyles?
    /// Whether the operation can be called without a body.
    let isOptional: Bool
}

/// How each field of a form that holds an array or an object is written.
struct FormStyles: Equatable {
    var usesDeepObject: Bool
    /// The `deepObject` fields of a form that otherwise uses the default style.
    var deepObjectFields: [String] = []
}

/// Only bodies that lowering can use contribute inline types to the inventory.
/// Returns nil for a form without fields, which has nothing to send.
func requestBody(_ body: Located<OpenAPI.Request>, lookup: ComponentLookup) throws -> RequestBody? {
    let pointer = body.pointer + "/content"
    guard
        let media = try selectedMedia(
            body.value.content, pointer: pointer, lookup: lookup, prefersForms: true),
        isJSON(media.name) || isForm(media.name), let schema = media.value.schema
    else {
        throw Unsupported(
            message: "only JSON and form-urlencoded request bodies are supported", pointer: pointer)
    }
    guard isForm(media.name) else {
        guard body.value.required else {
            throw Unsupported(message: "optional JSON request body", pointer: body.pointer)
        }
        return RequestBody(media: media, schema: schema, form: nil, isOptional: false)
    }
    guard case .object(_, let object) = try lookup.schema(schema).value else {
        throw Unsupported(
            message: "form bodies require an object schema", pointer: media.pointer + "/schema")
    }
    if object.properties.isEmpty, object.additionalProperties == .a(false) { return nil }
    if !body.value.required, object.properties.values.contains(where: \.required) {
        throw Unsupported(
            message: "optional form body with required fields", pointer: body.pointer)
    }
    return RequestBody(
        media: media, schema: schema,
        form: try formStyles(object, media: media, lookup: lookup),
        isOptional: !body.value.required)
}

private func formStyles(
    _ object: JSONSchema.ObjectContext, media: SelectedMedia, lookup: ComponentLookup
) throws -> FormStyles {
    var deep: [String] = []
    var other = object.additionalProperties != .a(false) && object.additionalProperties != nil
    for (name, property) in object.properties {
        let schema = try lookup.schema(nullableMember(try lookup.schema(property)) ?? property)
        switch schema.value {
        case .string, .integer, .number, .boolean: continue
        default: break
        }
        guard let encoding = media.value.encodingMap?[name] else {
            other = true
            continue
        }
        func unsupported(_ message: String) -> Unsupported {
            Unsupported(message: message, pointer: media.pointer + "/encoding/" + pointerPart(name))
        }
        guard !encoding.allowReserved else { throw unsupported("form field with allowReserved") }
        switch encoding.style {
        case .deepObject: deep.append(name)
        case .form:
            // A content type takes the place of a style, and JSON is what the encoder writes.
            let isJSONText = !encoding.contentTypes.isEmpty
                && encoding.contentTypes.allSatisfy { isJSON($0.rawValue) }
            if case .array = schema.value {
                guard encoding.explode else { throw unsupported("form field with explode: false") }
            } else if !isJSONText {
                throw unsupported("object form fields require the deepObject style or JSON")
            }
            other = true
        default: throw unsupported("form field with style '\(encoding.style.rawValue)'")
        }
    }
    return other
        ? FormStyles(usesDeepObject: false, deepObjectFields: deep)
        : FormStyles(usesDeepObject: !deep.isEmpty)
}

struct ResponseInput {
    let status: String
    let response: Either<OpenAPI.Reference<OpenAPI.Response>, OpenAPI.Response>
    let typeID: TypeID
    let suggestedName: String

    func hasBody(method: HTTPMethod) -> Bool { status != "204" && method != .head }
}

struct ResponseGroups {
    let successes: [ResponseInput]
    let errors: [ResponseInput]
    let ignored: [String]
}

/// Keeps partitioning, status identity and inline Option numbering identical in both walks.
func groupedResponses(_ operation: OpenAPI.Operation, id: OperationID) -> ResponseGroups {
    let all = Array(operation.responses)
    let successes = all.filter { $0.key.isSuccess }
    let hasSuccess = !successes.isEmpty
    let selected = hasSuccess ? successes : all.filter { $0.key.rawValue == "default" }
    let errors = all.filter {
        $0.key.rawValue.hasPrefix("4") || $0.key.rawValue.hasPrefix("5")
            || (hasSuccess && $0.key.rawValue == "default")
    }
    func inputs(
        _ items: [(
            key: OpenAPI.Response.StatusCode,
            value: Either<OpenAPI.Reference<OpenAPI.Response>, OpenAPI.Response>
        )], isError: Bool
    ) -> [ResponseInput] {
        items.enumerated().map { index, item in
            ResponseInput(
                status: item.key.rawValue, response: item.value,
                typeID: .inline(
                    isError
                        ? .errorResponse(id, status: item.key.rawValue)
                        : .response(id, status: item.key.rawValue)),
                suggestedName: items.count == 1
                    ? (isError ? "ErrorResponse" : "Response") : "Option\(index + 1)")
        }
    }
    return ResponseGroups(
        successes: inputs(selected, isError: false), errors: inputs(errors, isError: true),
        ignored: all.filter { $0.key.rawValue.hasPrefix("3") || $0.key.rawValue == "1XX" }.map {
            $0.key.rawValue
        })
}
#endif
