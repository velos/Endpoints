import Endpoints
import Foundation
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite struct CompositionTests {
    @Test func enumTagsDisambiguateWithoutClosingOtherFields() throws {
        let decoder = JSONDecoder()
        let cat = Data(#"{"kind":"cat","name":"Maple","color":"ginger"}"#.utf8)
        let dog = Data(#"{"kind":"dog","name":"Yuki"}"#.utf8)
        let other = Data(#"{"kind":"wolf","name":"Storm"}"#.utf8)
        #expect(try decoder.decode(Composition.Pet.self, from: cat)
            == .option1(.init(kind: .cat, name: "Maple", color: .init(rawValue: "ginger"))))
        #expect(try decoder.decode(Composition.Pet.self, from: dog)
            == .option2(.init(kind: .dog, name: "Yuki")))
        #expect(throws: DecodingError.self) { try decoder.decode(Composition.Pet.self, from: other) }
        #expect(try decoder.decode(Composition.Dog.self, from: other).kind.rawValue == "wolf")

        #expect(try decoder.decode(Composition.Code.self, from: Data("1".utf8)) == .option1(.value1))
        for invalid in ["2", "4"] {  // Overlapping and unknown values, respectively.
            #expect(throws: DecodingError.self) {
                try decoder.decode(Composition.Code.self, from: Data(invalid.utf8))
            }
        }
    }

    @Test func nullableResponsesPreserveNullAndStatusIdentity() throws {
        typealias Nickname = Composition.NicknameEndpoint
        let null = Data("null".utf8)
        #expect(try Nickname.responseDecoder.decode(Nickname.Response.self, from: null) == nil)
        #expect(try Nickname.responseDecoder.decode(Nickname.Response.self, from: Data(#""Maple""#.utf8)) == "Maple")
        #expect(try Nickname.errorDecoder.decode(Nickname.ErrorResponse.self, from: null) == nil)
        let error = Data(#"{"detail":"missing"}"#.utf8)
        #expect(try Nickname.errorDecoder.decode(Nickname.ErrorResponse.self, from: error)?.detail == "missing")

        typealias Pets = Composition.PetsEndpoint
        func decode(_ status: Int, _ body: Data) throws -> Pets.Response {
            let response = HTTPURLResponse(
                url: URL(string: "https://example.org/pets")!, statusCode: status,
                httpVersion: nil, headerFields: nil)!
            return try Pets.responseDecoder.decode(Pets.Response.self, from: body, response: response)
        }
        #expect(try decode(200, null) == .ok(nil))
        #expect(try decode(204, Data()) == .noContent)
        #expect(try decode(200, Data(#"{"kind":"dog","name":"Yuki"}"#.utf8))
            == .ok(.option2(.init(kind: .dog, name: "Yuki"))))
    }

    @Test func formArraysUseTheirOwnSerializationOnTheInheritedServer() throws {
        let request = try Composition.PetsEndpoint(parameterComponents: .init(
            kinds: [.cat, .dog], names: ["a,b", "c +&%", "雪"], ids: [2, 1])).urlRequest()
        #expect(request.url?.absoluteString
            == "https://example.org/pets?kinds=cat,dog&names=a%2Cb,c%20%2B%26%25,%E9%9B%AA&ids=2&ids=1")
        let empty = try Composition.PetsEndpoint(parameterComponents: .init(names: [])).urlRequest()
        #expect(empty.url?.absoluteString == "https://example.org/pets")
        #expect(try Composition.NicknameEndpoint().urlRequest().url?.host == "example.org")
    }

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
