import EndpointsGeneratorConfig
import Foundation
import Testing

@testable import EndpointsGeneratorCore

@Suite struct OperationCoverageTests {
    @Test func countOnlySelectedOperationsAfterPruning() {
        let spec = """
            openapi: 3.1.0
            info: {title: Coverage, version: '1'}
            servers: [{url: 'https://example.org'}]
            paths:
              /valid:
                get:
                  operationId: valid
                  responses: {'204': {description: Empty}}
              /invalid:
                get:
                  operationId: invalid
                  responses:
                    '200':
                      description: OK
                      content: {application/json: {schema: {$ref: '#/components/schemas/Map'}}}
            components:
              schemas:
                Map: {type: object, additionalProperties: {allOf: [{type: string}]}}
            """
        func summaries(_ pattern: String) -> [String] {
            let result = Generator.generate(
                spec: Data(spec.utf8),
                configuration: EndpointsConfiguration(
                    operations: .init(include: [pattern]), strict: false),
                stem: "Coverage", specPath: "Coverage.openapi.yaml")
            #expect(!result.hasErrors)
            return result.diagnostics.filter { $0.pointer == "/paths" && $0.severity == .warning }
                .map(\.message)
        }
        #expect(summaries("*").first?.hasPrefix("Generated 1 of 2 selected operations") == true)
        #expect(summaries("invalid").first?.hasPrefix("Generated 0 of 1 selected operations") == true)
        #expect(summaries("valid").isEmpty)
        #expect(summaries("absent").isEmpty)
    }
}
