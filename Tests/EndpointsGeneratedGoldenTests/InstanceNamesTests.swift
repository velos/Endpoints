import Endpoints
import Foundation
import Testing

/// Wire names that match identifiers used inside generated bodies.
@Suite struct InstanceNamesTests {
    private func roundTrip<T: Codable & Equatable>(_ value: T, _ json: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(value), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(T.self, from: Data(json.utf8)) == value)
    }

    @Test func propertiesKeepTheirOwnValues() throws {
        try roundTrip(
            InstanceNames.Links(self: "/items/1", selfValue: "raw"),
            #"{"self":"\/items\/1","selfValue":"raw"}"#)
        try roundTrip(
            InstanceNames.Item(
                self: "s", container: "c", encoder: nil, decoder: "d", links: .init(self: "l")),
            #"{"_links":{"self":"l"},"container":"c","decoder":"d","encoder":null,"self":"s"}"#)
        try roundTrip(
            InstanceNames.Labels(
                self: "s", container: "c", encoder: "e", extras: "x", key: "k", value: "v",
                additionalProperties: ["other": "o"]),
            #"{"container":"c","encoder":"e","extras":"x","key":"k","other":"o","self":"s","value":"v"}"#)
        try roundTrip(
            InstanceNames.Legacy(self: "s", container: "c"), #"{"container":"c","self":"s"}"#)
    }

    @Test func unionsAndEnumsReadTheProperty() throws {
        let team = try JSONDecoder().decode(
            InstanceNames.Target.self, from: Data(#"{"self":"team"}"#.utf8))
        #expect(team == .option2(.init(self: .team)))
        #expect(InstanceNames.Relation.knownValues.map(\.rawValue) == ["self", "next"])
        #expect(InstanceNames.Server.defaultEnvironment.rawValue == "self")
    }

    @Test func parametersKeepTheirOwnValues() throws {
        let item = try InstanceNames.GetItemEndpoint(
            pathComponents: .init(self: "p"),
            parameterComponents: .init(self: "q", container: ["a", "b"]),
            headerComponents: .init(self: "h")
        ).urlRequest()
        #expect(
            item.url?.absoluteString
                == "https://example.com/items/p?self=q&container=a&container=b")
        #expect(item.value(forHTTPHeaderField: "self") == "h")
        let file = try InstanceNames.GetFileEndpoint(
            pathComponents: .init(self: "a/b", encoder: "txt")
        ).urlRequest()
        #expect(file.url?.absoluteString == "https://example.com/files/a%2Fb.txt")
    }
}

@Suite struct LenientTests {
    @Test func skippedPropertiesStayInAnUntypedOpenRecord() throws {
        let json = Data(#"{"merged":{"id":"1"},"other":2}"#.utf8)
        let record = try JSONDecoder().decode(Lenient.OpenRecord.self, from: json)
        #expect(
            record.additionalProperties
                == ["merged": .object(["id": .string("1")]), "other": .number(2)])
        #expect(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? NSDictionary
                == JSONSerialization.jsonObject(with: json) as? NSDictionary)
    }

    @Test func skippedOptionalParametersLeaveTheOperation() throws {
        let request = try Lenient.ListRatesEndpoint(parameterComponents: .init(page: 2)).urlRequest()
        #expect(request.url?.absoluteString == "https://example.com/rates?page=2")
    }
}
