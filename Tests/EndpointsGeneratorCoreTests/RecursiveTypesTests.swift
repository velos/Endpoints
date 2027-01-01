import EndpointsGeneratorConfig
import Foundation
import Testing

@testable import EndpointsGeneratorCore

@Suite struct RecursiveTypesTests {
    @Test func cyclesGroupVerticesThatReachEachOther() {
        // 0 → 1 → 2 → 0, 3 → 3, and 4 → 0 outside any cycle.
        let edges = [[1], [2, 2], [0], [3, 4], [0]]
        #expect(Set(cycles(in: edges).map(Set.init)) == [[0, 1, 2], [3]])
        #expect(cycles(in: [[1], [2], []]).isEmpty)
        #expect(cycles(in: []).isEmpty)
        // Each group comes after the groups it points to.
        #expect(components(in: [[1], [2], [], [0]]) == [[2], [1], [0], [3]])
        // Two cycles that share a vertex are one group.
        #expect(cycles(in: [[1, 2], [0], [0]]).map(Set.init) == [[0, 1, 2]])
    }

    @Test func longCyclesDontExhaustTheStack() {
        let count = 200_000
        let edges = (0..<count).map { [($0 + 1) % count] }
        #expect(cycles(in: edges).map(\.count) == [count])
    }

    @Test func onlyStoredCyclesAreBoxed() {
        let result = MappingTests().schemas("""
            Node: {type: object, properties: {children: {type: array, items: {$ref: '#/components/schemas/Node'}}, tag: {$ref: '#/components/schemas/Tag'}}}
            Tag: {type: object, properties: {owners: {type: object, additionalProperties: {$ref: '#/components/schemas/Node'}}}}
            """)
        let swift = result.files.map { String(decoding: $0.bytes, as: UTF8.self) }.joined()
        #expect(result.diagnostics.isEmpty, "\(result.diagnostics.map(\.formatted))")
        #expect(!swift.contains("ndirect"))
    }

    /// Each level holds the one below it four times, so the sizes are 4, 16, 64, and 256.
    @Test func largeValuesAreStoredSeparately() throws {
        func properties(_ schema: String) -> String {
            "{type: object, properties: {"
                + ["a", "b", "c", "d"].map { $0 + ": " + schema }.joined(separator: ", ") + "}}"
        }
        func reference(_ name: String) -> String { "{$ref: '#/components/schemas/\(name)'}" }
        let result = MappingTests().schemas("""
            One: \(properties("{type: string}"))
            Two: \(properties(reference("One")))
            Three: \(properties(reference("Two")))
            Four: \(properties(reference("Three")))
            Five: \(properties(reference("Four")))
            Small: {oneOf: [\(reference("Two")), \(reference("One"))]}
            Large: {oneOf: [\(reference("Three")), \(reference("One"))]}
            """)
        #expect(result.diagnostics.isEmpty, "\(result.diagnostics.map(\.formatted))")
        let schemas = String(decoding: result.files[1].bytes, as: UTF8.self)
        func wrapped(_ name: String) throws -> Int {
            let start = try #require(schemas.range(of: "    struct \(name): "))
            let end = try #require(schemas[start.upperBound...].range(of: "init("))
            return schemas[start.upperBound..<end.lowerBound]
                .components(separatedBy: "@Indirect var").count - 1
        }
        // Three has exactly 64 fields. Four would have 256, and each wrapped property saves 63.
        #expect(try ["One", "Two", "Three"].map(wrapped) == [0, 0, 0])
        #expect(try wrapped("Four") == 4)
        // Four now stores four fields, so Five needs nothing.
        #expect(try wrapped("Five") == 0)
        #expect(schemas.contains("    indirect enum Large: "))
        #expect(schemas.contains("    enum Small: "))
    }

    @Test func datesAreFoundThroughCycles() {
        // Author is visited before the date in Book is known.
        let result = MappingTests().schemas("""
            Author: {type: object, properties: {book: {$ref: '#/components/schemas/Book'}}}
            Book: {type: object, properties: {author: {$ref: '#/components/schemas/Author'}, at: {type: string, format: date-time}}}
            """)
        let support = String(decoding: result.files[3].bytes, as: UTF8.self)
        #expect(result.diagnostics.isEmpty && support.contains("RFC3339"))
    }

    @Test func storageNamesAreReported() {
        let result = MappingTests().schemas(
            "Node: {type: object, properties: {next: {$ref: '#/components/schemas/Node'}, _next: {type: string}}}",
            configuration: .init(propertyNamingStrategy: .verbatim))
        #expect(
            result.diagnostics.map(\.message) == [
                "Name collision '_next' between '_next' and the storage of property 'next'; "
                    + #"use renames: [.property("_next", in: "Node"): "NewName"]"#
            ])
    }

    @Test func schemasWithoutAnObjectInBetweenAreReported() {
        let result = MappingTests().schemas(
            """
            Loop: {type: array, items: {$ref: '#/components/schemas/Loop'}}
            User: {type: object, properties: {loop: {$ref: '#/components/schemas/Loop'}}}
            """, strict: false)
        #expect(
            result.diagnostics.map(\.message) == [
                "Unsupported: schema 'Loop' refers to itself without an object in between",
                "Unsupported: schema 'User' depends on a skipped schema",
            ])
    }
}
