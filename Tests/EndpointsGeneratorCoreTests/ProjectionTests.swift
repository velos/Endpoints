import EndpointsGeneratorConfig
import Foundation
import Testing

@testable import EndpointsGeneratorCore

@Suite struct ProjectionTests {
    let spec = """
        openapi: 3.1.0
        info: {title: Client, version: '1'}
        servers: [{url: 'https://example.org'}]
        paths:
          /entries:
            post:
              operationId: create
              parameters:
                - {name: X-Proxy, in: header, schema: {type: string}}
                - {name: X-Proxy, in: query, schema: {type: string}}
              requestBody:
                required: true
                content:
                  application/json:
                    schema: {$ref: '#/components/schemas/Entry'}
              responses:
                '201': {description: Created}
                '400':
                  description: Bad request
                  content:
                    application/json:
                      schema: {allOf: [{type: object}]}
        components:
          schemas:
            Entry:
              type: object
              required: [account, value]
              properties:
                account: {type: string}
                debug: {type: string}
                value: {allOf: [{type: string}]}
            Account: {type: string}
        """
    var settings: EndpointsConfiguration {
        EndpointsConfiguration(
            excludedHeaders: ["x-proxy"],
            schemaOverrides: [
                "Account": .swiftType("App.Account"),
                .inline(.property("account", in: "Entry")): .providedExternally,
                .inline(.property("debug", in: "Entry")): .omit,
                .inline(.property("value", in: "Entry")): .swiftType("App.Value"),
                .inline(.body("create")): .swiftType("SignedEntry"),
            ],
            errorResponseType: "App.Problem", nonisolatedTypes: true)
    }

    func generate(_ config: EndpointsConfiguration) -> GenerationResult {
        Generator.generate(
            spec: Data(spec.utf8), configuration: config, stem: "Client", specPath: "Client.openapi.yaml")
    }

    @Test func overridesApplyBeforeLoweringAndKeepWireNamesScoped() {
        let result = generate(settings)
        #expect(result.diagnostics.isEmpty)
        let swift = result.files.map { String(decoding: $0.bytes, as: UTF8.self) }.joined()
        #expect(swift.contains("nonisolated struct CreateEndpoint: Endpoint"))
        #expect(swift.contains("nonisolated struct Entry: Codable"))
        #expect(swift.contains("typealias Account = App.Account"))
        #expect(swift.contains("var value: App.Value"))
        #expect(swift.contains("typealias Body = SignedEntry"))
        #expect(swift.contains("typealias ErrorResponse = App.Problem"))
        #expect(swift.contains(#".query("X-Proxy","#))
        #expect(!swift.contains("HeaderComponents"))
        #expect(!swift.contains("var account:") && !swift.contains("var debug:"))
    }

    @Test func invalidBindingsAndDriftFailGeneration() {
        for (id, override) in [
            (TypeID.component("Account"), SchemaOverride.omit),
            (.component("Account"), .swiftType("Account")),
            (.component("Missing"), .swiftType("App.Missing")),
            (.inline(.property("account", in: "Entry")), .omit),
            (.inline(.property("debug", in: "Entry")), .providedExternally),
            (.inline(.property("value", in: "Entry")), .swiftType("App.Value()")),
        ] {
            var bad = settings
            bad.schemaOverrides[id] = override
            let result = generate(bad)
            #expect(result.hasErrors && result.files.isEmpty)
        }
        var bad = settings
        bad.errorResponseType = "Invalid<T>"
        #expect(generate(bad).hasErrors)
    }

    @Test func enumChecksUseGeneratedNamesAndRespectClosedEnums() throws {
        let renamed = try generation("Composition", configuration: EndpointsConfiguration(renames: [
            .property("kind", in: "Dog"): "species",
            .type("DogKind"): "Species",
        ]))
        #expect(renamed.diagnostics.isEmpty)
        let swift = renamed.files.map { String(decoding: $0.bytes, as: UTF8.self) }.joined()
        #expect(swift.contains("Composition.Species.knownValues.contains(value.species)"))
        let closed = try generation("Composition", configuration: EndpointsConfiguration(enums: .closed))
        #expect(closed.diagnostics.isEmpty)
        #expect(!closed.files.contains { String(decoding: $0.bytes, as: UTF8.self).contains("knownValues") })
    }

    @Test func nestedTypesCanBeRenamed() throws {
        let result = try generation("Composition", configuration: EndpointsConfiguration(renames: [
            .type(.inline(.variant(index: 0, of: "Problem"))): "Detail",
        ]))
        #expect(result.diagnostics.isEmpty)
        let swift = result.files.map { String(decoding: $0.bytes, as: UTF8.self) }.joined()
        #expect(swift.contains("case option1(Composition.Problem.Detail)"))
    }
}
