import Foundation
import PackagePlugin

@main
struct EndpointsGeneratorPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        guard let target = target as? SourceModuleTarget else { return [] }
        return try makeCommands(
            files: target.sourceFiles.map(\.url),
            toolURL: context.tool(named: "endpoints-generate").url,
            workDirectory: context.pluginWorkDirectoryURL,
            swiftc: { try context.tool(named: "swiftc").url },
            hasConfigDependency: target.recursiveTargetDependencies.contains {
                $0.name == "EndpointsGeneratorConfig"
            },
            targetName: target.name,
            sourceMembershipHint: "remove it from exclude and add it to the target's sources"
        )
    }
}

private struct Specification {
    let url: URL
    let stem: String
    let configuration: URL?
    let parts: Int
}

private let asciiCaseOffset = UInt8(ascii: "a") - UInt8(ascii: "A")

private func asciiLower(_ value: String) -> String {
    let bytes = value.utf8.map { byte in
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + asciiCaseOffset : byte
    }
    return String(decoding: bytes, as: UTF8.self)
}

private func validIdentifier(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    func startsIdentifier(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || byte == UInt8(ascii: "_")
    }
    return !bytes.isEmpty && value != "_" && startsIdentifier(bytes[0])
        && bytes.allSatisfy { byte in
            startsIdentifier(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        }
}

/// The number of files to divide the schemas into, and the endpoints. Most documents need
/// one. A build command declares its outputs before it runs, so the count comes from the
/// document's size. The generator writes exactly this many, even if the document has changed.
private func partCount(_ url: URL) -> Int {
    let path = url.resolvingSymlinksInPath().path
    let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber
    return min(16, 1 + (size?.intValue ?? 0) / 500_000)
}

private func generatedNames(stem: String, parts: Int) -> [String] {
    let numbers = [""] + (1..<parts).map { String($0 + 1) }
    let names = ["Server", "Support"] + numbers.flatMap { ["Schemas" + $0, "Endpoints" + $0] }
    return names.map { stem + "." + $0 + ".generated.swift" }
}

private func makeCommands(
    files: [URL], toolURL: URL, workDirectory: URL, swiftc: () throws -> URL,
    hasConfigDependency: Bool?, targetName: String, sourceMembershipHint: String
) throws -> [Command] {
    var specifications: [Specification] = []
    var invalid = false
    for url in files.sorted(by: { lhs, rhs in
        lhs.path.utf8.lexicographicallyPrecedes(rhs.path.utf8)
    }) {
        let name = url.lastPathComponent
        let components = name.components(separatedBy: ".")
        let bare = components.count == 2 && components[0] == "openapi"
        let named = components.count >= 3 && components[components.count - 2] == "openapi"
        guard bare || named || name.contains(".openapi.") else { continue }
        guard ["json", "yaml", "yml"].contains(components.last ?? ""), bare || components.count == 3 else {
            Diagnostics.error(
                "Invalid OpenAPI filename '\(name)'; rename the file to "
                    + "<Stem>.openapi.yaml, .yml, or .json; the stem becomes the Swift namespace"
            )
            invalid = true
            continue
        }
        let stem = bare ? "API" : components[0]
        guard validIdentifier(stem) else {
            Diagnostics.error(
                "Invalid OpenAPI stem '\(stem)' (the stem becomes the Swift namespace); "
                    + "rename the file"
            )
            invalid = true
            continue
        }
        let parts = partCount(url)
        for output in generatedNames(stem: stem, parts: parts) {
            for file in files where file != url
                && asciiLower(file.lastPathComponent) == asciiLower(output)
            {
                Diagnostics.error(
                    "Target file '\(file.path)' conflicts with generated output '\(output)' "
                        + "for '\(url.lastPathComponent)' (ASCII case insensitive); rename the target file")
                invalid = true
            }
        }
        if let previous = specifications.first(where: { asciiLower($0.stem) == asciiLower(stem) }) {
            Diagnostics.error(
                "Duplicate OpenAPI stems '\(previous.stem)' and '\(stem)' "
                    + "(ASCII case insensitive); rename one specification"
            )
            invalid = true
        }
        let configurationURL = url.deletingLastPathComponent()
            .appendingPathComponent(stem + ".endpoints.swift")
        let configuration = FileManager.default.fileExists(atPath: configurationURL.path)
            ? configurationURL : nil
        if let configuration, !files.contains(where: {
            $0.standardizedFileURL == configuration.standardizedFileURL
        }) {
            Diagnostics.error(
                "\(configuration.lastPathComponent) must remain a regular Swift source "
                    + "of target '\(targetName)'; " + sourceMembershipHint)
            invalid = true
        }
        if let configuration, hasConfigDependency == false {
            Diagnostics.error(
                "\(configuration.lastPathComponent) requires the EndpointsGeneratorConfig "
                    + "product as a dependency of target '\(targetName)'")
            invalid = true
        }
        specifications.append(
            Specification(url: url, stem: stem, configuration: configuration, parts: parts))
    }
    guard !invalid else { return [] }
    let generatedRoot = workDirectory.appendingPathComponent("GeneratedSources")
    if let previous = try? FileManager.default.contentsOfDirectory(
        at: generatedRoot, includingPropertiesForKeys: nil
    ) {
        for directory in previous.sorted(by: { lhs, rhs in
            lhs.lastPathComponent.utf8.lexicographicallyPrecedes(rhs.lastPathComponent.utf8)
        }) where !specifications.contains(where: { $0.stem == directory.lastPathComponent }) {
            try FileManager.default.removeItem(at: directory)
        }
    }
    let generationCache = workDirectory.appendingPathComponent("GenerationCache")
    if let previous = try? FileManager.default.contentsOfDirectory(
        at: generationCache, includingPropertiesForKeys: nil
    ) {
        for entry in previous where !specifications.contains(where: {
            $0.stem == entry.deletingPathExtension().lastPathComponent
        }) {
            // Only disk space is at stake, and a concurrent write may move a temporary file.
            try? FileManager.default.removeItem(at: entry)
        }
    }
    if specifications.isEmpty {
        Diagnostics.warning(
            "EndpointsGeneratorPlugin found no <Stem>.openapi.yaml, .yml, or .json "
                + "specifications in this target"
        )
    }
    return try specifications.map { specification in
        let directory = generatedRoot.appendingPathComponent(specification.stem)
        // The plugin owns this directory. Remove outputs from the old naming convention, or
        // from a larger document, while planning, before a build system can discover them.
        let names = generatedNames(stem: specification.stem, parts: specification.parts)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasSuffix(".swift") && !names.contains(name) {
            try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        var arguments = [
            "generate", "--spec", specification.url.path,
            "--stem", specification.stem, "--output-dir", directory.path,
            "--generation-cache", generationCache.path,
        ]
        if specification.parts > 1 { arguments += ["--parts", String(specification.parts)] }
        var inputs = [specification.url]
        if let configuration = specification.configuration {
            let swiftcURL = try swiftc()
            arguments += [
                "--config-swift", configuration.path, "--swiftc", swiftcURL.path,
                "--config-cache", workDirectory.appendingPathComponent("ConfigProgram").path,
            ]
            inputs.append(configuration)
        }
        let outputs = names.map { name in
            directory.appendingPathComponent(name)
        }
        return .buildCommand(
            displayName: "Generate Endpoints for \(specification.stem)", executable: toolURL,
            arguments: arguments, inputFiles: inputs, outputFiles: outputs
        )
    }
}

#if canImport(XcodeProjectPlugin)
import XcodeProjectPlugin

extension EndpointsGeneratorPlugin: XcodeBuildToolPlugin {
    func createBuildCommands(context: XcodePluginContext, target: XcodeTarget) throws -> [Command] {
        try makeCommands(
            files: target.inputFiles.map(\.url),
            toolURL: context.tool(named: "endpoints-generate").url,
            workDirectory: context.pluginWorkDirectoryURL,
            swiftc: { try context.tool(named: "swiftc").url },
            // XcodeTarget.dependencies omits package products. The target compiler
            // diagnoses a missing EndpointsGeneratorConfig import instead.
            hasConfigDependency: nil,
            targetName: target.displayName,
            sourceMembershipHint: "add it to the target's Compile Sources"
        )
    }
}
#endif
