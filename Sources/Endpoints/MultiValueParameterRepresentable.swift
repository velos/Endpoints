/// A query or form parameter that sends repeated keys in value order.
///
/// Arrays drop nil elements; an empty array of values is omitted. If a type also conforms to
/// ``ParameterRepresentable``, its single-value representation takes precedence.
public protocol MultiValueParameterRepresentable {
    /// The values to send under repeated keys, in order. An empty array omits the parameter.
    var parameterValues: [String] { get }
}

extension Array: MultiValueParameterRepresentable where Element: ParameterRepresentable {
    /// Returns each element's parameter value in array order, dropping nil values.
    ///
    /// An empty result omits the parameter. A ``ParameterRepresentable`` conformance
    /// on the array takes precedence over this repeated-key representation.
    public var parameterValues: [String] { compactMap(\.parameterValue) }
}

extension Optional: MultiValueParameterRepresentable
where Wrapped: MultiValueParameterRepresentable {
    /// Returns the wrapped parameter values in order, or an empty array for `nil`.
    ///
    /// An empty result omits the parameter. A ``ParameterRepresentable`` conformance
    /// takes precedence over this repeated-key representation.
    public var parameterValues: [String] { self?.parameterValues ?? [] }
}

extension MultiValueParameterRepresentable {
    /// Sends a single query item with comma-separated elements (OpenAPI form, explode false).
    /// Use a key path such as `\.tags.commaSeparatedQuery`. Empty lists omit the item.
    public var commaSeparatedQuery: CommaSeparatedQuery {
        CommaSeparatedQuery(values: parameterValues)
    }
}

/// A form-style array query item. Obtain it from a multi-value parameter's
/// `commaSeparatedQuery` property to preserve element boundaries during encoding.
public struct CommaSeparatedQuery: ParameterRepresentable, Sendable {
    let values: [String]
    /// The unescaped value passed to a custom query encoder.
    public var parameterValue: String? { values.isEmpty ? nil : values.joined(separator: ",") }
}
