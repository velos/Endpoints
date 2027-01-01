import Endpoints
import Foundation
import Testing

/// Schemas that contain themselves.
@Suite struct RecursionTests {
    private func roundTrip<T: Codable & Hashable>(_ value: T, _ json: String) throws {
        let encoder = Recursion.JSONCoding.makeEncoder()
        #expect(String(decoding: try encoder.encode(value), as: UTF8.self) == json)
        let decoder = Recursion.JSONCoding.makeDecoder()
        #expect(try decoder.decode(T.self, from: Data(json.utf8)) == value)
    }

    @Test func structsContainThemselves() throws {
        let root = Recursion.Category(name: "root", root: nil)
        var child = Recursion.Category(
            name: "child", parent: root, root: root, children: [root], related: ["a": root])
        let rootJSON = #"{"name":"root","root":null}"#
        try roundTrip(
            child,
            #"{"children":[\#(rootJSON)],"name":"child","parent":\#(rootJSON),"related":{"a":\#(rootJSON)},"root":\#(rootJSON)}"#)
        // Copies stay independent, although the value is stored separately.
        let copy = child
        child.parent?.name = "changed"
        #expect(copy.parent?.name == "root" && child.parent?.name == "changed" && copy != child)
        #expect(Set([copy, child]).count == 2)
    }

    @Test func cyclesPassThroughOtherTypes() throws {
        try roundTrip(
            Recursion.Author(
                latest: .init(
                    published: Date(timeIntervalSince1970: 0), credits: .init(lead: .init(latest: .init())))),
            #"{"latest":{"credits":{"lead":{"latest":{}}},"published":"1970-01-01T00:00:00.000Z"}}"#)
    }

    @Test func unionsContainThemselves() throws {
        try roundTrip(
            Recursion.Customer(id: "c", subscription: .option2(.init(customer: .option1("c")))),
            #"{"id":"c","subscription":{"customer":"c"}}"#)
        try roundTrip(
            Recursion.Expression.option2([.option1(1), .option3(.init(not: .option2([.option1(2)])))]),
            #"[1,{"not":[2]}]"#)
    }

    @Test func deepValuesRoundTrip() throws {
        var chain = Recursion.Category(name: "0", root: nil)
        for depth in 1...100 { chain = .init(name: String(depth), parent: chain, root: nil) }
        let data = try Recursion.JSONCoding.makeEncoder().encode(chain)
        #expect(try Recursion.JSONCoding.makeDecoder().decode(Recursion.Category.self, from: data) == chain)
    }
}
