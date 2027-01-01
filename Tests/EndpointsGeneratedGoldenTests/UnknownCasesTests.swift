import Endpoints
import Foundation
import Testing

/// `enums: .unknownCase`
@Suite struct UnknownCasesTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T, _ json: String) throws {
        #expect(try decode([T].self, "[\(json)]") == [value])
        #expect(String(decoding: try JSONEncoder().encode([value]), as: UTF8.self) == "[\(json)]")
    }

    @Test func declaredAndUndeclaredValuesRoundTrip() throws {
        try roundTrip(UnknownCases.Status.onHold, #""on-hold""#)
        try roundTrip(UnknownCases.Status.class, #""class""#)
        try roundTrip(UnknownCases.Status.sayHi, #""say \"hi\"""#)
        try roundTrip(UnknownCases.Status.unknown(raw: "sold"), #""sold""#)
        try roundTrip(UnknownCases.Priority.valueMinus1, "-1")
        try roundTrip(UnknownCases.Priority.unknown(raw: 7), "7")
        try roundTrip(UnknownCases.Level.unknown(raw: Int32.max), "2147483647")
        #expect(throws: DecodingError.self) { try decode([UnknownCases.Status].self, "[1]") }
    }

    @Test func switchesAreExhaustive() {
        func describe(_ health: UnknownCases.Health) -> String {
            switch health {
            case .good: return "good"
            case .unknown(let raw): return "? " + raw
            }
        }
        #expect(describe(.init(rawValue: "good")) == "good")
        #expect(describe(.init(rawValue: "bad")) == "? bad")
    }

    @Test func aDeclaredUnknownValueSharesTheCase() throws {
        try roundTrip(UnknownCases.Health.unknown(raw: "unknown"), #""unknown""#)
        #expect(UnknownCases.Health.knownValues == [.good, .unknown(raw: "unknown")])
        #expect(UnknownCases.OnlyUnknown.knownValues.map(\.rawValue) == ["UNKNOWN"])
    }

    @Test func equalityAndHashingFollowTheRawValue() {
        let spelled = UnknownCases.Status.unknown(raw: "available")
        #expect(spelled == .available)
        #expect(Set([spelled, .available]).count == 1)
        #expect(UnknownCases.Status.unknown(raw: "a") != .unknown(raw: "b"))
    }

    @Test func objectsUnionsAndParameters() throws {
        let pet = try decode(
            UnknownCases.Pet.self, #"{"status":"new","previous":null,"type":"bird"}"#)
        #expect(
            pet == .init(status: .unknown(raw: "new"), previous: nil, type: .unknown(raw: "bird")))
        #expect(
            try decode(UnknownCases.Owner.self, #"{"kind":"team"}"#)
                == .option2(.init(kind: .team)))
        // An unknown tag still matches no alternative.
        #expect(throws: DecodingError.self) {
            try decode(UnknownCases.Owner.self, #"{"kind":"robot"}"#)
        }
        let request = try UnknownCases.ListPetsEndpoint(
            parameterComponents: .init(
                status: .unknown(raw: "new"), priority: [.value1, .unknown(raw: 9)])
        ).urlRequest()
        #expect(
            request.url?.absoluteString
                == "https://example.com/pets?status=new&priority=1&priority=9")
    }
}
