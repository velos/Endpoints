import Endpoints
import Foundation
import Testing

/// Inline types on properties and parameters whose names Swift can't use for a type.
@Suite struct KeywordTypesTests {
    @Test func propertiesKeepTheirWireNames() throws {
        let json = #"{"any":{"type":"nested"},"protocol":2,"self":"me","type":"push"}"#
        let event = KeywordTypes.Event(
            type: .push, self: .me, protocol: .value2, any: .init(type: .nested))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(event), as: UTF8.self) == json)
        #expect(
            try JSONDecoder().decode(KeywordTypes.Event.self, from: Data(json.utf8)) == event)
        let kind: KeywordTypes.Event.TypeValue = event.type
        #expect(kind.rawValue == "push")
    }

    @Test func unionsMatchTheirVariantsByType() throws {
        let owner = try JSONDecoder().decode(
            KeywordTypes.Owner.self, from: Data(#"{"type":"team"}"#.utf8))
        #expect(owner == .option2(.init(type: .team)))
    }

    @Test func parametersSendTheirWireNames() throws {
        let request = try KeywordTypes.ListEventsEndpoint(
            parameterComponents: .init(type: .fork, self: [.me])
        ).urlRequest()
        #expect(request.url?.absoluteString == "https://example.com/events?type=fork&self=me")
    }
}
