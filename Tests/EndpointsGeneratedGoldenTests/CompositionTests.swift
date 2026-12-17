import Foundation
import Testing

@Suite struct CompositionTests {
    @Test func unionsPreserveWireValuesAndCheckMatches() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let values: [Composition.Choice] = [.option1("text"), .option3([1, 2]), .option4]
        for value in values {
            let encoded = try encoder.encode(value)
            #expect(try decoder.decode(Composition.Choice.self, from: encoded) == value)
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(Composition.Exclusive.self, from: Data("1".utf8))
        }
        #expect(try decoder.decode(Composition.Exclusive.self, from: Data("1.5".utf8)) == .option2(1.5))
        #expect(throws: DecodingError.self) {
            try decoder.decode(Composition.Problem.self, from: Data("{}".utf8))
        }
        let data = Data(#"{"detail":"a","message":"b","extra":null}"#.utf8)
        let problem = try decoder.decode(Composition.Problem.self, from: data)
        let raw = try decoder.decode(Composition.JSONValue.self, from: data)
        #expect(problem == .multiple(raw))
        #expect(try decoder.decode(Composition.JSONValue.self, from: encoder.encode(problem)) == raw)
    }

    @Test func typedAndOpenRecordsRoundTrip() throws {
        let decoder = JSONDecoder()
        let data = Data(#"{"ok":true,"counts":{"a":2},"payload":null,"unknown":[true,1.25,{"key":null}]}"#.utf8)
        let record = try decoder.decode(Composition.Record.self, from: data)
        #expect(record.ok.rawValue && record.counts == ["a": 2] && record.payload == .null)
        #expect(record.additionalProperties == [
            "unknown": .array([.bool(true), .number(1.25), .object(["key": .null])])
        ])
        let encoded = try JSONEncoder().encode(Composition.Choice.option2(record))
        #expect(try decoder.decode(Composition.Choice.self, from: encoded) == .option2(record))
        #expect(throws: DecodingError.self) {
            try decoder.decode(Composition.Record.Ok.self, from: Data("false".utf8))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(Composition.Labels.self, from: Data(#"{"bad":1}"#.utf8))
        }
        let labels = Composition.Labels(id: 3, additionalProperties: ["id": "ignored", "key": "value"])
        let decoded = try decoder.decode(Composition.Labels.self, from: JSONEncoder().encode(labels))
        #expect(decoded.id == 3 && decoded.additionalProperties == ["key": "value"])
    }

    @Test func optionalParametersDefaultToAbsent() {
        let empty = Composition.RecordsEndpoint()
        #expect(empty.headerComponents.ifNoneMatch == nil && empty.parameterComponents.offset == nil)
        let request = Composition.RecordsEndpoint(
            parameterComponents: .init(offset: 3), headerComponents: .init(ifNoneMatch: "etag"))
        #expect(request.headerComponents.ifNoneMatch == "etag" && request.parameterComponents.offset == 3)
    }
}
