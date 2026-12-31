//
//  Endpoint+URLRequest.swift
//  Endpoints
//
//  Created by Zac White on 1/26/19.
//  Copyright © 2019 Velos Mobile LLC. All rights reserved.
//

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private protocol OptionalHeader {
    var unwrappedHeader: Any? { get }
}

extension Optional: OptionalHeader {
    fileprivate var unwrappedHeader: Any? { self.map { $0 as Any } }
}

extension Endpoint {

    /// Generates a `URLRequest` given the associated request value.
    /// - Parameter environment: The environment whose base URL the request is built against.
    ///   Defaults to the server's ``ServerDefinition/defaultEnvironment``.
    /// - Throws: An ``EndpointError`` which describes the error filling in data to the associated ``Definition``.
    /// - Returns: A `URLRequest` ready for requesting with all values from `self` filled in according to the associated ``Endpoint``.
    public func urlRequest(
        in environment: Server.Environments = Server.defaultEnvironment
    ) throws(EndpointError) -> URLRequest {

        var components = URLComponents()
        components.percentEncodedPath = Self.definition.path.path(with: pathComponents)

        var urlQueryItems: [URLQueryItem] = []
        var bodyFormItems: [URLQueryItem] = []
        var commaSeparated: [(index: Int, values: [String])] = []

        for item in Self.definition.parameters {

            let value: Any
            let name: String
            let isQuery: Bool
            switch item {
            case .query(let queryName, let valuePath):
                value = parameterComponents[keyPath: valuePath]
                name = queryName
                isQuery = true
            case .queryValue(let queryName, let queryValue):
                value = queryValue
                name = queryName
                isQuery = true
            case .form(let formName, let valuePath):
                value = parameterComponents[keyPath: valuePath]
                name = formName
                isQuery = false
            case .formValue(let formName, let formValue):
                value = formValue
                name = formName
                isQuery = false
            }

            let encodedValues: [String]
            if let parameter = value as? ParameterRepresentable {
                encodedValues = parameter.parameterValue.map { [$0] } ?? []
            } else if let parameter = value as? MultiValueParameterRepresentable {
                encodedValues = parameter.parameterValues
            } else {
                throw isQuery
                    ? EndpointError.invalidQuery(named: name, type: type(of: value))
                    : EndpointError.invalidForm(named: name, type: type(of: value))
            }

            if isQuery, let list = value as? CommaSeparatedQuery, !list.values.isEmpty {
                commaSeparated.append((urlQueryItems.count, list.values))
            }
            for encodedValue in encodedValues {
                let item = URLQueryItem(name: name, value: encodedValue)
                if isQuery {
                    urlQueryItems.append(item)
                } else {
                    bodyFormItems.append(item)
                }
            }
        }

        if !urlQueryItems.isEmpty {
            components.queryItems = urlQueryItems
        }

        switch Self.queryEncodingStrategy {
        case .default:
            // Escape data commas separately from the literal delimiters. A custom
            // encoder instead receives the joined value and owns its escaping.
            if !commaSeparated.isEmpty, var items = components.percentEncodedQueryItems {
                let unreserved = CharacterSet(charactersIn:
                    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
                for (index, values) in commaSeparated {
                    items[index].value = values.map {
                        $0.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
                    }.joined(separator: ",")
                }
                components.percentEncodedQueryItems = items
            }
        case .custom(let encode):
            components.percentEncodedQuery = urlQueryItems
                .compactMap(encode)
                .compactMap { (name, value) in
                    guard let value else { return nil }
                    return name + "=" + value
                }
                .joined(separator: "&")
        }

        let server = Self.definition.server
        let baseUrl = server.baseUrls[environment]

        guard let baseUrl else {
            throw EndpointError.misconfiguredServer(server: Self.definition.server)
        }

        guard let url = components.url(relativeTo: baseUrl) else {
            throw EndpointError.invalid(components: components, relativeTo: baseUrl)
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = Self.definition.method.methodString

        var headerItems: [String: String] = [:]
        for field in Self.definition.headers {
            let value: Any
            let name = field.key.name

            switch field.value {
            case .field(let valuePath):
                let component = headerComponents[keyPath: valuePath]
                if let optional = component as? OptionalHeader {
                    guard let unwrapped = optional.unwrappedHeader else { continue }
                    value = unwrapped
                } else {
                    value = component
                }
            case .fieldValue(let fieldValue):
                value = fieldValue
            }

            guard let headerValue = value as? CustomStringConvertible else {
                throw EndpointError.invalidHeader(named: name, type: type(of: value))
            }

            headerItems[name] = headerValue.description
        }

        for (name, value) in headerItems {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        urlRequest.url = url

        if !(body is EmptyCodable) {
            let encoder = Self.bodyEncoder
            do {
                urlRequest.httpBody = try encoder.encode(body)
            } catch {
                throw EndpointError.invalidBody(error)
            }

            if headerItems[Header.contentType.name] == nil {
                let encoderType = type(of: encoder)
                if let contentType = encoderType.contentType {
                    if contentType.lowercased().hasPrefix("multipart/form-data"),
                       let multipartEncoder = encoder as? MultipartFormEncoder {
                        urlRequest.addValue(multipartEncoder.contentType, forHTTPHeaderField: Header.contentType.name)
                    } else {
                        urlRequest.addValue(contentType, forHTTPHeaderField: Header.contentType.name)
                    }
                }
            }
        } else if !bodyFormItems.isEmpty {
            urlRequest.httpBody = bodyFormItems.formString.data(using: .utf8)
            urlRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: Header.contentType.name)
        }

        urlRequest = Self.definition.server.requestProcessor(urlRequest)

        return urlRequest
    }
}
