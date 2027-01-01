import EndpointsGeneratorCore
import Foundation

func fail(_ message: String, path: String = "endpoints-generate") -> Never {
    FileHandle.standardError.write(Data("\(path):1:1: error: \(message) [#]\n".utf8))
    exit(1)
}

#if OpenAPIGenerator
func report(_ diagnostics: [String]) {
    for diagnostic in diagnostics {
        FileHandle.standardError.write(Data(
            (diagnostic + (diagnostic.hasSuffix("\n") ? "" : "\n")).utf8))
    }
}

struct Option {
    let flag: String
    let value: String
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.first == "generate" else {
    fail(
        "Usage: endpoints-generate generate --spec <path> --stem <Stem> --output-dir <dir> "
            + "[--config-swift <path>] [--swiftc <path>] [--config-cache <dir>] "
            + "[--generation-cache <dir>] [--check]"
    )
}
var options: [Option] = []
var checkOnly = false
var index = 1
while index < arguments.count {
    let flag = arguments[index]
    if flag == "--check" {
        guard !checkOnly else { fail("Duplicate option '--check'") }
        checkOnly = true
        index += 1
        continue
    }
    guard [
        "--spec", "--stem", "--output-dir", "--configuration-json", "--config-swift",
        "--swiftc", "--config-cache", "--generation-cache", "--parts",
    ].contains(flag),
        index + 1 < arguments.count,
        !arguments[index + 1].hasPrefix("--"), !options.contains(where: { $0.flag == flag })
    else {
        fail("Unknown, duplicate, or incomplete option '\(flag)'")
    }
    options.append(Option(flag: flag, value: arguments[index + 1]))
    index += 2
}
@MainActor func option(_ name: String) -> String? { options.first { $0.flag == name }?.value }
guard let specPath = option("--spec"), let stem = option("--stem"),
    let outputDirectory = option("--output-dir")
else {
    fail("--spec, --stem, and --output-dir are required")
}
let parts = option("--parts").map { Int($0) ?? 0 } ?? 1
guard (1...99).contains(parts) else { fail("--parts requires a number from 1 through 99") }
let spec: Data
let config: Data?
do { spec = try Data(contentsOf: URL(fileURLWithPath: specPath)) } catch {
    fail("Cannot read specification", path: specPath)
}
if let path = option("--configuration-json") {
    do { config = try Data(contentsOf: URL(fileURLWithPath: path)) } catch {
        fail("Cannot read configuration", path: path)
    }
} else {
    config = nil
}
let outputURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
// `--check` always generates, so it can't confirm outputs against an earlier run.
let generationCache = checkOnly
    ? nil
    : option("--generation-cache").map {
        GenerationCache(directory: URL(fileURLWithPath: $0, isDirectory: true), stem: stem)
    }
func write(_ files: [GeneratedFile]) {
    do { try Generator.write(files, to: outputURL) }
    catch { fail("Cannot write generated files", path: outputDirectory) }
}
@MainActor func cacheInputs(
    configurationPath: String?, configuration: Data?, program: String? = nil
) -> GenerationCache.Inputs? {
    GenerationCache.Inputs(
        executable: CommandLine.arguments[0], stem: stem, specPath: specPath, spec: spec,
        configurationPath: configurationPath, configuration: configuration, program: program,
        parts: parts)
}
/// Finishes the command if an earlier run had the same inputs.
@MainActor func reuse(_ inputs: GenerationCache.Inputs?) {
    guard let inputs, let cached = generationCache?.load(inputs) else { return }
    report(cached.diagnostics)
    write(cached.files)
    exit(0)
}
let inputs: GenerationCache.Inputs?
var diagnostics: [String] = []
let result: GenerationResult
if let path = option("--config-swift") {
    if config != nil { fail("Choose --config-swift or the internal JSON transport, not both") }
    do {
        let file = URL(fileURLWithPath: path)
        let cache = option("--config-cache").map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: outputDirectory).deletingLastPathComponent()
                .appendingPathComponent("ConfigProgram")
        let program = try ConfigProgram(
            path: file, stem: stem,
            swiftc: option("--swiftc").map { URL(fileURLWithPath: $0) }, cache: cache,
            diagnosticPath: path)
        inputs = cacheInputs(
            configurationPath: path, configuration: program.source, program: program.key)
        reuse(inputs)
        result = try Generator.generate(
            spec: spec, swiftConfiguration: program.source, stem: stem,
            specPath: specPath, configurationPath: path, parts: parts, evaluate: program.evaluate)
        diagnostics = program.compilerDiagnostics
    } catch let failure as ConfigProgramFailure {
        report(failure.diagnostics)
        exit(1)
    } catch { fail("Cannot evaluate Swift configuration: \(error)", path: path) }
} else {
    inputs = cacheInputs(
        configurationPath: option("--configuration-json"), configuration: config)
    reuse(inputs)
    result = Generator.generate(
        spec: spec, config: config, stem: stem, specPath: specPath,
        configPath: option("--configuration-json"), parts: parts)
}
diagnostics += result.diagnostics.map(\.formatted)
report(diagnostics)
if result.hasErrors { exit(1) }
if checkOnly {
    let changed = result.files.filter {
        (try? Data(contentsOf: outputURL.appendingPathComponent($0.name))) != $0.bytes
    }
    if !changed.isEmpty {
        fail("Generated files differ: " + changed.map(\.name).joined(separator: ", "),
            path: outputDirectory)
    }
    let obsolete = Generator.obsoleteOutputs(result.files, in: outputURL)
    if !obsolete.isEmpty {
        fail("Obsolete generated files: " + obsolete.map(\.lastPathComponent).joined(separator: ", "),
            path: outputDirectory)
    }
} else {
    write(result.files)
    if let inputs {
        generationCache?.store(result.files, diagnostics: diagnostics, for: inputs)
    }
}
#else
fail(
    "To generate endpoints, enable the OpenAPIGenerator trait on the Endpoints package dependency"
)
#endif
