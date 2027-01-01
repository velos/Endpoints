import Foundation
import Testing

@testable import Endpoints

@Suite
struct FormEncoderTests {
    private struct Price: Encodable, Sendable {
        var amount: Double?
        var currency: String
    }
    private struct Order: Encodable, Sendable {
        var name: String?
        var items: [Price]?
        var tags: [String?]?
        var metadata: [String: String]?
        var paid: Bool?
        var due: Date?
        var limit: Decimal?
        var link: URL?
        var file: Data?
    }

    private func form<T: Encodable>(_ value: T, _ encoder: FormEncoder = FormEncoder()) throws -> String {
        let text = String(decoding: try encoder.encode(value), as: UTF8.self)
        return text.replacingOccurrences(of: "%5B", with: "[").replacingOccurrences(of: "%5D", with: "]")
    }

    @Test func bracketsAddressNestedValues() throws {
        let order = Order(
            name: "A&B=C+D é", items: [Price(amount: 10, currency: "usd"), Price(amount: 1.5, currency: "eur")],
            tags: ["x", nil, "y"], metadata: ["b": "2", "a[0]": "1"])
        #expect(
            try form(order)
                == "items[0][amount]=10&items[0][currency]=usd&items[1][amount]=1.5&items[1][currency]=eur"
                + "&metadata[a[0]]=1&metadata[b]=2&name=A%26B%3DC%2BD%20%C3%A9&tags[0]=x&tags[1]=y")
    }

    @Test func formStyleRepeatsArraysAndSendsObjectsAsJSON() throws {
        let order = Order(
            items: [Price(amount: 10, currency: "u/\"s")], tags: ["x", nil, "y"],
            metadata: ["b": "2", "a": "1"])
        let encoded = try form(order, FormEncoder(style: .form))
        #expect(
            encoded.removingPercentEncoding
                == #"items={"amount":10,"currency":"u/\"s"}&metadata={"a":"1","b":"2"}&tags=x&tags=y"#)
        #expect(
            try form(order, FormEncoder(style: .form, styles: ["items": .deepObject, "metadata": .deepObject]))
                == "items[0][amount]=10&items[0][currency]=u%2F%22s&metadata[a]=1&metadata[b]=2&tags=x&tags=y")
    }

    @Test func scalarsHaveOneSpelling() throws {
        let order = Order(
            paid: true, due: Date(timeIntervalSince1970: 1_700_000_000.123), limit: Decimal(string: "0.10"),
            link: URL(string: "https://example.com/a?b=c"), file: Data([0xFB, 0xFF]))
        #expect(
            try form(order)
                == "due=2023-11-14T22%3A13%3A20.123Z&file=%2B%2F8%3D&limit=0.1"
                + "&link=https%3A%2F%2Fexample.com%2Fa%3Fb%3Dc&paid=true")
        #expect(try form(["due": Date(timeIntervalSince1970: -0.5)]) == "due=1969-12-31T23%3A59%3A59.500Z")
        #expect(try form(["n": Int64.min]) == "n=-9223372036854775808")
    }

    @Test func emptyAndMissingValuesAreLeftOut() throws {
        #expect(try form(Order()) == "")
        #expect(try form(Order(items: [], tags: [nil], metadata: [:])) == "")
        #expect(try form(Order(items: [], metadata: [:]), FormEncoder(style: .form)) == "")
        // An empty element doesn't leave a gap in the indices.
        #expect(try form(["a": [[:], ["b": "1"]]]) == "a[0][b]=1")
        #expect(try form(["a": ""]) == "a=")
    }

    @Test func rejectsWhatAFormCannotHold() {
        #expect(throws: EncodingError.self) { try form(["a"]) }
        #expect(throws: EncodingError.self) { try form("a") }
        #expect(throws: EncodingError.self) { try form(["a": Double.nan]) }
        #expect(throws: EncodingError.self) { try form(["a": Date(timeIntervalSince1970: .infinity)]) }
    }

    private struct Search: Endpoint {
        typealias Server = TestServer
        typealias Response = Void
        typealias Body = [String: [String: Int]]
        struct ParameterComponents: Sendable {
            var limit: Int?
            var created: [String: Int]?
            var expand: [String]?
        }
        static let definition: Definition<Search> = Definition(
            method: .post, path: "search",
            parameters: [
                .query("limit", path: \.limit), .deepObject("created", path: \.created),
                .deepObject("expand", path: \.expand),
            ])
        static var bodyEncoder: FormEncoder { FormEncoder() }
        let parameterComponents: ParameterComponents
        let body: Body
    }

    @Test func endpointsSendFormsAndNestedQueryParameters() throws {
        let request = try Search(
            parameterComponents: .init(limit: 3, created: ["lt": 9, "gte": 1], expand: ["data.a+b", "c&d"]),
            body: ["card": ["number": 42]]
        ).urlRequest()
        #expect(
            request.url?.query
                == "limit=3&created%5Bgte%5D=1&created%5Blt%5D=9&expand%5B0%5D=data.a%2Bb&expand%5B1%5D=c%26d")
        #expect(request.httpBody == Data("card%5Bnumber%5D=42".utf8))
        #expect(
            request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let empty = try Search(parameterComponents: .init(), body: [:]).urlRequest()
        #expect(empty.url?.query == nil)
    }
}
