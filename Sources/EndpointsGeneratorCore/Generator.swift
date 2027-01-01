#if OpenAPIGenerator
import EndpointsGeneratorConfig
import Foundation

public struct GeneratedFile {
    public let name: String
    public let bytes: Data
    package init(name: String, bytes: Data) {
        self.name = name
        self.bytes = bytes
    }
}
public struct GenerationResult {
    public let files: [GeneratedFile]
    public let diagnostics: [Diagnostic]
    public var hasErrors: Bool { diagnostics.contains { $0.severity == .error } }
}
package struct EvaluatedSwiftConfiguration: Sendable {
    package let declarativeJSON: Data
    package let names: [String?]
    package init(declarativeJSON: Data, names: [String?]) {
        self.declarativeJSON = declarativeJSON
        self.names = names
    }
}
public enum Generator {
    // `parts` is the number of files for the schemas, and for the endpoints. The compiler
    // works on files in parallel, and its cost rises faster than a file's size.
    /// Internal CLI/fixture transport. Its JSON vocabulary is not public API.
    public static func generate(
        spec: Data, config: Data? = nil, stem: String, specPath: String,
        configPath: String? = nil, parts: Int = 1
    ) -> GenerationResult {
        let (configuration, configDiagnostics) = Configuration.load(
            config, path: configPath ?? stem + ".configuration.json")
        let configSource =
            configuration.transportSource
            ?? Source(path: configPath ?? stem + ".configuration.json", root: nil)
        return generate(
            spec: spec, configuration: configuration, configDiagnostics: configDiagnostics,
            configSource: configSource, configBytes: config, stem: stem, specPath: specPath,
            parts: parts)
    }

    /// In-process configuration. Source bytes, when supplied, fingerprint the authored config;
    /// a missing fingerprint is rendered as `none`, just as for a call without config bytes.
    public static func generate(
        spec: Data, configuration: EndpointsConfiguration, stem: String, specPath: String,
        configurationSource: Data? = nil, parts: Int = 1
    ) -> GenerationResult {
        let config = Configuration(configuration)
        let path = stem + ".endpoints.swift"
        return generate(
            spec: spec, configuration: config, configDiagnostics: config.diagnostics(path: path),
            configSource: Source(path: path, root: nil), configBytes: configurationSource,
            stem: stem, specPath: specPath, parts: parts)
    }

    /// Evaluate the Swift configuration once against the full set of wire identities.
    package static func generate(
        spec: Data, swiftConfiguration: Data, stem: String, specPath: String,
        configurationPath: String, parts: Int = 1,
        evaluate: ([NameRequest]) throws -> EvaluatedSwiftConfiguration
    ) throws -> GenerationResult {
        let (input, loaderDiagnostics) = Loader.load(spec, path: specPath)
        guard let input else { return GenerationResult(files: [], diagnostics: loaderDiagnostics) }
        var inventory = NameInventory(
            document: input.document, source: input.source, config: Configuration())
        inventory.collect()
        let evaluated = try evaluate(inventory.requests)
        guard evaluated.names.count == inventory.requests.count else {
            throw NameError("Configuration response count mismatch")
        }
        let (loadedConfig, errors) = Configuration.load(
            evaluated.declarativeJSON, path: configurationPath, allowCustom: true)
        var config = loadedConfig
        let candidates = Dictionary(
            uniqueKeysWithValues: zip(inventory.requests, evaluated.names).map {
                ($0.0.target, $0.1)
            })
        let strategy = NamingStrategy.custom { context in candidates[context.target] ?? nil }
        config.settings.typeNamingStrategy = strategy
        config.settings.propertyNamingStrategy = strategy
        config.settings.parameterNamingStrategy = strategy
        config.settings.enumCaseNamingStrategy = strategy
        config.settings.operationNamingStrategy = strategy
        config.settings.environmentNamingStrategy = strategy
        let source = Source(
            path: configurationPath, root: config.transportSource?.root,
            swiftText: String(decoding: swiftConfiguration, as: UTF8.self))
        let diagnostics = errors.map { source.diagnostic($0.message, $0.pointer, $0.severity) }
        return generate(
            spec: spec, configuration: config, configDiagnostics: diagnostics,
            configSource: source, configBytes: swiftConfiguration, stem: stem, specPath: specPath,
            parts: parts,
            prepared: PreparedGeneration(
                document: input, diagnostics: loaderDiagnostics,
                inventory: inventory.filtered(using: config)))
    }

    private struct PreparedGeneration {
        let document: LoadedDocument
        let diagnostics: [Diagnostic]
        let inventory: NameInventory
    }

    private static func generate(
        spec: Data, configuration: Configuration, configDiagnostics: [Diagnostic],
        configSource: Source, configBytes: Data?, stem: String, specPath: String, parts: Int,
        prepared: PreparedGeneration? = nil
    ) -> GenerationResult {
        var diagnostics = configDiagnostics
        let emptySource = Source(path: specPath, root: nil)
        if !Naming.isIdentifier(stem) || Naming.keywords.contains(stem) {
            diagnostics.append(
                emptySource.diagnostic(
                    "Stem must be a non-keyword ASCII Swift identifier; "
                        + "rename the specification file"
                ))
        }
        let namespace = configuration.namespace ?? stem
        if Naming.namespaceReserved.contains(namespace) {
            diagnostics.append(
                emptySource.diagnostic(
                    "Reserved namespace '\(namespace)'; choose another with namespace: \"…\""))
        }
        if configuration.serverType?.split(separator: ".").first.map(String.init) == namespace {
            diagnostics.append(
                emptySource.diagnostic(
                    "Namespace '\(namespace)' collides with the configured server type; "
                        + "choose another namespace: or module-qualify server: "
                        + ".type(\"Module.\(namespace)\")"
                ))
        }
        if !diagnostics.isEmpty {
            return GenerationResult(
                files: [], diagnostics: diagnostics.sorted(by: Diagnostic.less))
        }
        let loaded: LoadedDocument
        var inventory: NameInventory
        if let prepared {
            loaded = prepared.document
            inventory = prepared.inventory
            diagnostics += prepared.diagnostics
        } else {
            let (document, loaderDiagnostics) = Loader.load(spec, path: specPath)
            diagnostics += loaderDiagnostics
            guard let document else {
                return GenerationResult(
                    files: [], diagnostics: diagnostics.sorted(by: Diagnostic.less))
            }
            loaded = document
            inventory = NameInventory(
                document: loaded.document, source: loaded.source, config: configuration)
            inventory.collect()
        }
        diagnostics += inventory.diagnostics
        let resolutions = DeclarativeNameResolver().resolve(
            inventory.requests, config: configuration, source: configSource)
        diagnostics += resolutions.diagnostics
        var lowering = Lowering(
            document: loaded.document, source: loaded.source,
            configSource: configSource, config: configuration, namespace: namespace,
            resolutions: resolutions, serverLists: inventory.serverLists)
        let module = lowering.lower()
        diagnostics += lowering.diagnostics
        diagnostics.sort(by: Diagnostic.less)
        if diagnostics.contains(where: { $0.severity == .error }) {
            return GenerationResult(files: [], diagnostics: diagnostics)
        }
        // The canonical source label is part of the determinism contract.
        let sourceLabel = stem + ".openapi"
        let specHash = String(SHA256.hex(Array(spec)).prefix(16))
        let configHash = configBytes.map { String(SHA256.hex(Array($0)).prefix(16)) } ?? "none"
        let header = [
            "// Generated by EndpointsGenerator \(GeneratorVersion.current) "
                + "for \(stem) (\(sourceLabel)). Do not edit.",
            "// Inputs: spec sha256 \(specHash), config sha256 \(configHash)",
        ].joined(separator: "\n")
        let rendering = Rendering(module: module, header: header)
        let files = [
            GeneratedFile(name: stem + ".Server.generated.swift", bytes: rendering.server()),
        ]
            + partFiles(stem + ".Schemas", rendering.schemas(parts: parts))
            + partFiles(stem + ".Endpoints", rendering.endpoints(parts: parts))
            + [GeneratedFile(name: stem + ".Support.generated.swift", bytes: rendering.support())]
        return GenerationResult(files: files, diagnostics: diagnostics)
    }

    /// The first part keeps the name it has without parts. The plugin derives the same names.
    private static func partFiles(_ name: String, _ parts: [Data]) -> [GeneratedFile] {
        parts.enumerated().map { index, bytes in
            GeneratedFile(
                name: name + (index == 0 ? "" : String(index + 1)) + ".generated.swift",
                bytes: bytes)
        }
    }

    /// Legacy generated outputs only; a case-insensitive match may be a user config.
    package static func obsoleteOutputs(_ files: [GeneratedFile], in directory: URL) -> [URL] {
        files.compactMap { file in
            guard file.name.hasSuffix(".generated.swift") else { return nil }
            let legacy = directory.appendingPathComponent(
                String(file.name.dropLast(".generated.swift".count)) + ".swift")
            guard let data = try? Data(contentsOf: legacy),
                data.starts(with: "// Generated by EndpointsGenerator ".utf8)
            else { return nil }
            return legacy
        }
    }

    /// Returns filenames whose bytes changed. Unchanged outputs retain their mtime.
    /// Removes legacy generated outputs after publishing the current files.
    @discardableResult
    public static func write(_ files: [GeneratedFile], to directory: URL) throws -> [String] {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        var changed: [String] = []
        for file in files {
            let url = directory.appendingPathComponent(file.name)
            if (try? Data(contentsOf: url)) != file.bytes {
                try file.bytes.write(to: url, options: .atomic)
                changed.append(file.name)
            }
        }
        for legacy in obsoleteOutputs(files, in: directory) {
            try FileManager.default.removeItem(at: legacy)
        }
        return changed
    }
}
#endif
