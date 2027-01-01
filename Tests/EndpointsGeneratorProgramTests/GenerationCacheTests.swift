#if OpenAPIGenerator
import EndpointsGeneratorCore
import Foundation
import Testing
@testable import endpoints_generate

@Suite struct GenerationCacheTests {
    private struct Workspace {
        let root: URL
        let spec: URL
        let cache: URL
        let output: URL
        var entry: URL { cache.appendingPathComponent("Pets.plist") }
        var server: URL { output.appendingPathComponent("Pets.Server.generated.swift") }

        init() throws {
            root = try programScratch()
            spec = root.appendingPathComponent("Pets.openapi.yaml")
            cache = root.appendingPathComponent("GenerationCache")
            output = root.appendingPathComponent("out")
            try simpleProgramSpec.write(to: spec)
        }

        func run(_ extra: [String] = []) throws -> (status: Int32, stderr: String) {
            let result = try ConfigProcessRunner().run(
                programCLI(), arguments: [
                    "generate", "--spec", spec.path, "--stem", "Pets", "--output-dir", output.path,
                    "--generation-cache", cache.path,
                ] + extra, directory: root.appendingPathComponent("run-" + UUID().uuidString),
                timeout: 90)
            try #require(!result.timedOut && !result.signalled)
            return (result.status, result.text(result.stderr))
        }

        func outputs() throws -> [String: Data] {
            let files = try FileManager.default.contentsOfDirectory(
                at: output, includingPropertiesForKeys: nil)
            return try Dictionary(uniqueKeysWithValues: files.map {
                ($0.lastPathComponent, try Data(contentsOf: $0))
            })
        }

        /// Marks the stored outputs, so a run that reuses the entry is told apart from one
        /// that generates.
        func markEntry() throws {
            var format = PropertyListSerialization.PropertyListFormat.binary
            var entry = try #require(
                try PropertyListSerialization.propertyList(
                    from: Data(contentsOf: self.entry), format: &format) as? [String: Any])
            let files = try #require(entry["files"] as? [[String: Any]])
            entry["files"] = try files.map { file in
                var file = file
                file["bytes"] = try #require(file["bytes"] as? Data) + GenerationCacheTests.marker
                return file
            }
            try PropertyListSerialization.data(fromPropertyList: entry, format: format, options: 0)
                .write(to: self.entry)
        }

        func reusedEntry() throws -> Bool {
            try Data(contentsOf: server).suffix(GenerationCacheTests.marker.count) == GenerationCacheTests.marker
        }
    }
    fileprivate static let marker = Data("// reused\n".utf8)

    @Test func unchangedInputsReuseTheEntryAndReplayWarnings() throws {
        let work = try Workspace()
        defer { try? FileManager.default.removeItem(at: work.root) }
        // An unsupported operation is a warning with `strict: false`.
        let spec = simpleProgramSpec + Data("\n    trace: {responses: {'204': {description: No}}}".utf8)
        try spec.write(to: work.spec)
        let config = work.root.appendingPathComponent("lenient.json")
        try Data(#"{"version":1,"strict":false}"#.utf8).write(to: config)
        let arguments = ["--configuration-json", config.path]

        let first = try work.run(arguments)
        try #require(first.status == 0 && first.stderr.contains("warning:"), "\(first.stderr)")
        let generated = try work.outputs()
        try #require(generated.count == 4)
        let modified = { try FileManager.default.attributesOfItem(atPath: work.server.path)[
            .modificationDate] as? Date }
        let date = try modified()

        let second = try work.run(arguments)
        #expect(second.status == 0 && second.stderr == first.stderr)
        #expect(try work.outputs() == generated && modified() == date)

        // A deleted output is restored.
        try FileManager.default.removeItem(at: work.server)
        #expect(try work.run(arguments).status == 0)
        #expect(try work.outputs() == generated)

        try work.markEntry()
        #expect(try work.run(arguments).stderr == first.stderr)
        #expect(try work.reusedEntry())

        // Each input regenerates on its own, even at the same length and date.
        try Data(#"{"version":1, "strict":false}"#.utf8).write(to: config)
        #expect(try work.run(arguments).status == 0)
        #expect(try !work.reusedEntry())
        try work.markEntry()
        let specDate = try #require(try FileManager.default.attributesOfItem(
            atPath: work.spec.path)[.modificationDate] as? Date)
        try Data(String(decoding: spec, as: UTF8.self)
            .replacingOccurrences(of: "get_pets", with: "all_pets").utf8).write(to: work.spec)
        try FileManager.default.setAttributes(
            [.modificationDate: specDate], ofItemAtPath: work.spec.path)
        #expect(try work.run(arguments).status == 0)
        #expect(try !work.reusedEntry())
        let endpoints = work.output.appendingPathComponent("Pets.Endpoints.generated.swift")
        #expect(try String(contentsOf: endpoints, encoding: .utf8).contains("LegacyAllPets"))
    }

    @Test func checksErrorsAndDamagedEntriesNeverReuse() throws {
        let work = try Workspace()
        defer { try? FileManager.default.removeItem(at: work.root) }
        #expect(try work.run().status == 0)
        let generated = try work.outputs()
        let entry = try Data(contentsOf: work.entry)

        // `--check` compares with generated bytes, not with the entry.
        try work.markEntry()
        #expect(try work.run(["--check"]).status == 0)
        #expect(try work.run().status == 0)
        #expect(try work.reusedEntry())
        #expect(try work.run(["--check"]).status == 1)

        try entry.prefix(entry.count / 2).write(to: work.entry)
        #expect(try work.run().status == 0)
        #expect(try work.outputs() == generated)
        #expect(try Data(contentsOf: work.entry) == entry)

        // An error is reported on every run and leaves the last good entry in place.
        try Data("openapi: 3.1.0\ninfo: [\n".utf8).write(to: work.spec)
        for _ in 0..<2 {
            let failure = try work.run()
            #expect(failure.status == 1 && failure.stderr.contains("error:"))
        }
        #expect(try Data(contentsOf: work.entry) == entry)

        // An entry that can't be stored doesn't fail the build.
        try simpleProgramSpec.write(to: work.spec)
        try FileManager.default.removeItem(at: work.cache)
        try Data().write(to: work.cache)
        #expect(try work.run() == (0, ""))
        #expect(try work.outputs() == generated)
    }

    @Test func swiftConfigurationsAreReusedUntilTheyChange() throws {
        let work = try Workspace()
        defer { try? FileManager.default.removeItem(at: work.root) }
        let config = try configFile(work.root)
        let source = try String(contentsOf: config, encoding: .utf8)
        let warning = source + """
            @available(*, deprecated, message: "configuration warning probe")
            func previous() -> Int { 1 }
            func current() -> Int { previous() }

            """
        try Data(warning.utf8).write(to: config)
        let arguments = [
            "--config-swift", config.path,
            "--config-cache", work.root.appendingPathComponent("ConfigProgram").path,
        ]
        let first = try work.run(arguments)
        try #require(first.status == 0, "\(first.stderr)")
        #expect(first.stderr.contains("configuration warning probe"))
        try work.markEntry()
        let second = try work.run(arguments)
        #expect(second.status == 0 && second.stderr == first.stderr)
        #expect(try work.reusedEntry())

        try Data(source.replacingOccurrences(of: ".public", with: ".internal").utf8)
            .write(to: config)
        #expect(try work.run(arguments) == (0, ""))
        #expect(try !work.reusedEntry())
        // Removing the configuration is a change too.
        try work.markEntry()
        #expect(try work.run() == (0, ""))
        #expect(try !work.reusedEntry())
    }

    @Test func everyInputIsPartOfTheKey() throws {
        let root = try programScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = root.appendingPathComponent("tool")
        try Data("tool".utf8).write(to: tool)
        func inputs(
            executable: String? = nil, stem: String = "Pets", specPath: String = "/caf\u{e9}",
            spec: String = "spec", configurationPath: String? = nil, configuration: String? = nil,
            program: String? = nil, parts: Int = 1
        ) -> GenerationCache.Inputs? {
            .init(
                executable: executable ?? tool.path, stem: stem, specPath: specPath,
                spec: Data(spec.utf8), configurationPath: configurationPath,
                configuration: configuration.map { Data($0.utf8) }, program: program, parts: parts)
        }
        let base = try #require(inputs())
        #expect(inputs() == base)
        #expect(inputs(stem: "Pet") != base)
        #expect(inputs(specPath: "/cafe\u{301}") != base)
        #expect(inputs(spec: "Spec") != base)
        #expect(inputs(configurationPath: "/config") != base)
        #expect(inputs(configuration: "") != base)
        #expect(inputs(program: "key") != base)
        #expect(inputs(parts: 2) != base)

        // A rebuilt generator is a different generator. An unknown one can't be cached.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: tool.path)
        #expect(inputs() != nil && inputs() != base)
        #expect(inputs(executable: "tool") == nil)
        #expect(inputs(executable: root.appendingPathComponent("missing").path) == nil)
    }
}
#endif
