import EndpointsGeneratorConfig
import Foundation
import Testing

@testable import EndpointsGeneratorCore

/// Large documents divide their schemas and endpoints into several files.
@Suite struct PartsTests {
    private func files(parts: Int) throws -> [(name: String, text: String)] {
        let url = try #require(
            Bundle.module.url(
                forResource: "Petstore.openapi", withExtension: "yaml", subdirectory: "Fixtures/Petstore"))
        let result = Generator.generate(
            spec: try Data(contentsOf: url), stem: "Petstore", specPath: "Petstore.openapi.yaml",
            parts: parts)
        #expect(!result.hasErrors)
        return result.files.map { ($0.name, String(decoding: $0.bytes, as: UTF8.self)) }
    }

    private func declarations(_ files: [(name: String, text: String)], _ kind: String) -> [String] {
        files.filter { $0.name.hasPrefix("Petstore." + kind) }.flatMap {
            $0.text.split(separator: "\n").map(String.init).filter {
                $0.hasPrefix("    ") || $0.hasPrefix("extension Petstore.")
            }
        }
    }

    @Test(arguments: [2, 3, 20]) func partsHoldTheSameDeclarationsInOrder(parts: Int) throws {
        let whole = try files(parts: 1)
        let divided = try files(parts: parts)
        #expect(whole.count == 4 && divided.count == 2 + 2 * parts)
        #expect(Set(divided.map(\.name)).isSuperset(of: whole.map(\.name)))
        #expect(divided.contains { $0.name == "Petstore.Schemas\(parts).generated.swift" })
        for kind in ["Server", "Support"] {
            #expect(declarations(whole, kind) == declarations(divided, kind))
        }
        #expect(declarations(whole, "Schemas") == declarations(divided, "Schemas"))
        #expect(
            declarations(whole, "Endpoints").filter { $0.hasPrefix("    ") }
                == declarations(divided, "Endpoints").filter { $0.hasPrefix("    ") })
        #expect(
            declarations(whole, "Endpoints").sorted() == declarations(divided, "Endpoints").sorted())
    }
}
