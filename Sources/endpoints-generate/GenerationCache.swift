#if OpenAPIGenerator
import EndpointsGeneratorCore
import Foundation

/// The last successful generation for one stem. Xcode runs the generate step on every
/// build, so unchanged inputs must not parse the specification again.
///
/// An entry holds the exact input bytes, not a digest or modification dates, and the
/// output bytes, so a hit writes what generation would. It never holds errors.
struct GenerationCache {
    struct Inputs: Codable, Equatable {
        /// Strings are kept as UTF-8. Swift compares them by canonical equivalence, but
        /// diagnostics repeat the path's exact spelling.
        private let parts: [Data]

        /// Nil if the running generator can't be identified, which turns caching off.
        /// `program` is the key of a Swift configuration: its source, compiler and SDK.
        init?(
            executable: String, stem: String, specPath: String, spec: Data,
            configurationPath: String?, configuration: Data?, program: String?,
            parts: Int
        ) {
            // A rebuilt generator can behave differently without a new version number,
            // for example with other parser versions.
            let tool = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
            guard executable.contains("/"),
                let attributes = try? FileManager.default.attributesOfItem(atPath: tool.path),
                let size = attributes[.size] as? NSNumber,
                let modified = attributes[.modificationDate] as? Date
            else { return nil }
            let identity = [
                "generation-2", GeneratorVersion.current, tool.path, size.stringValue,
                String(modified.timeIntervalSince1970.bitPattern), stem, specPath,
                configurationPath ?? "", program ?? "", configuration == nil ? "none" : "some",
                String(parts),
            ]
            self.parts = identity.map { Data($0.utf8) } + [configuration ?? Data(), spec]
        }
    }

    private struct Entry: Codable {
        struct File: Codable {
            let name: String
            let bytes: Data
        }
        let inputs: Inputs
        let diagnostics: [String]
        let files: [File]
    }

    private let file: URL

    init(directory: URL, stem: String) {
        file = directory.appendingPathComponent(stem + ".plist")
    }

    /// A missing, damaged or outdated entry is a miss.
    func load(_ inputs: Inputs) -> (files: [GeneratedFile], diagnostics: [String])? {
        guard let data = try? Data(contentsOf: file),
            let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
            entry.inputs == inputs
        else { return nil }
        return (
            entry.files.map { GeneratedFile(name: $0.name, bytes: $0.bytes) }, entry.diagnostics
        )
    }

    /// Failing to store an entry only costs time in the next build.
    func store(_ files: [GeneratedFile], diagnostics: [String], for inputs: Inputs) {
        let entry = Entry(
            inputs: inputs, diagnostics: diagnostics,
            files: files.map { Entry.File(name: $0.name, bytes: $0.bytes) })
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(entry) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
#endif
