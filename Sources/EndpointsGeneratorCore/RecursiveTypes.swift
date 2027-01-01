#if OpenAPIGenerator
/// Groups vertices that reach each other, and returns only the groups with a cycle, including
/// a vertex that points to itself.
func cycles(in edges: [[Int]]) -> [[Int]] {
    components(in: edges).filter { $0.count > 1 || edges[$0[0]].contains($0[0]) }
}

/// Groups vertices that reach each other. `edges[i]` lists the vertices that `i` points to.
/// Each group comes after the groups it points to.
func components(in edges: [[Int]]) -> [[Int]] {
    // Tarjan's algorithm, with an explicit stack because a large API's graph is deep.
    var nextIndex = 0
    var discovery = [Int?](repeating: nil, count: edges.count)
    var lowLink = [Int](repeating: 0, count: edges.count)
    var onStack = [Bool](repeating: false, count: edges.count)
    var stack: [Int] = []
    var result: [[Int]] = []
    for root in edges.indices where discovery[root] == nil {
        var visits: [(vertex: Int, nextEdge: Int)] = [(root, 0)]
        while let (vertex, nextEdge) = visits.last {
            if nextEdge == 0 {
                discovery[vertex] = nextIndex
                lowLink[vertex] = nextIndex
                nextIndex += 1
                stack.append(vertex)
                onStack[vertex] = true
            }
            if nextEdge < edges[vertex].count {
                visits[visits.count - 1].nextEdge += 1
                let target = edges[vertex][nextEdge]
                if discovery[target] == nil {
                    visits.append((target, 0))
                } else if onStack[target] {
                    lowLink[vertex] = min(lowLink[vertex], discovery[target]!)
                }
                continue
            }
            visits.removeLast()
            if let parent = visits.last?.vertex {
                lowLink[parent] = min(lowLink[parent], lowLink[vertex])
            }
            guard lowLink[vertex] == discovery[vertex] else { continue }
            var group: [Int] = []
            while let member = stack.popLast() {
                onStack[member] = false
                group.append(member)
                if member == vertex { break }
            }
            result.append(group)
        }
    }
    return result
}

extension Module {
    /// The named declarations with edges chosen by `targets`, as `cycles(in:)` takes them.
    private func graph(
        _ targets: (TypeDecl) -> [TypeRef]
    ) -> (names: [String], edges: [[Int]]) {
        let declarations = declarationsByName.sorted { utf8Less($0.key, $1.key) }
        let indices = Dictionary(
            uniqueKeysWithValues: declarations.enumerated().map { ($0.element.key, $0.offset) })
        let edges = declarations.map { declaration in
            targets(declaration.value).compactMap { type -> Int? in
                guard case .named(let name) = type else { return nil }
                return indices[name]
            }
        }
        return (declarations.map(\.key), edges)
    }

    /// Schemas that refer to themselves without an object or a union's payload in between.
    /// Swift has no type alias that contains itself, and a union that is its own alternative
    /// would decode forever.
    func endlessSchemas() -> Set<String> {
        let aliases = graph {
            if case .alias(let type) = $0.kind { return [type.element] }
            return []
        }
        let alternatives = graph {
            switch $0.kind {
            case .alias(let type): return [type.unwrapped]
            case .union(_, let variants): return variants.compactMap { $0?.unwrapped }
            default: return []
            }
        }
        var result: Set<String> = []
        for graph in [aliases, alternatives] {
            for index in cycles(in: graph.edges).joined() { result.insert(graph.names[index]) }
        }
        return result
    }

    /// Chooses the unions and properties that keep their values elsewhere, for two reasons:
    ///
    /// - A type that stores itself has no fixed size.
    /// - A struct stores nested structs inline, so without a limit one Stripe value takes
    ///   hundreds of kilobytes. Passing it around can overflow a thread's stack, and the
    ///   compiler spends minutes on code that copies each field.
    ///
    /// Arrays and dictionaries already keep their elements elsewhere, so only properties and
    /// payloads count. A union becomes an indirect enum, which doesn't show at the call site.
    /// Properties are wrapped only where that isn't enough.
    mutating func chooseIndirectStorage(limit: Int = 64) {
        var indirectUnions: Set<String> = []
        var indirectProperties: [String: Set<Int>] = [:]
        func stored(_ declaration: TypeDecl) -> [TypeRef] {
            switch declaration.kind {
            case .alias(let type): return [type.unwrapped]
            case .union(_, let variants): return variants.compactMap { $0?.unwrapped }
            case .statusUnion: return declaration.outcomes.compactMap { $0.payload?.unwrapped }
            default: return declaration.properties.map(\.type.unwrapped)
            }
        }
        let declarations = declarationsByName
        var graph = graph(stored)
        for index in cycles(in: graph.edges).joined() {
            guard case .union? = declarations[graph.names[index]]?.kind else { continue }
            indirectUnions.insert(graph.names[index])
            graph.edges[index] = []
        }
        for members in cycles(in: graph.edges) {
            let group = Set(members)
            let names = Set(members.map { graph.names[$0] })
            for index in members {
                let name = graph.names[index]
                for (property, type) in (declarations[name]?.properties ?? []).enumerated() {
                    guard case .named(let target) = type.type.unwrapped, names.contains(target)
                    else { continue }
                    indirectProperties[name, default: []].insert(property)
                }
                graph.edges[index].removeAll(where: group.contains)
            }
        }

        // The number of fields that each type stores, including those of nested types. Without
        // cycles, each type comes after the types it stores.
        var sizes: [String: Int] = [:]
        func size(_ type: TypeRef) -> Int {
            if case .named(let name) = type.unwrapped { return sizes[name] ?? 1 }
            return 1
        }
        for index in components(in: graph.edges).joined() {
            let name = graph.names[index]
            guard let declaration = declarations[name] else { continue }
            guard case .structure = declaration.kind else {
                let total = stored(declaration).map(size).reduce(0, +)
                if case .union = declaration.kind, total > limit { indirectUnions.insert(name) }
                sizes[name] = indirectUnions.contains(name) ? 1 : max(1, total)
                continue
            }
            var fields = declaration.properties.map { size($0.type) }
            for property in indirectProperties[name] ?? [] { fields[property] = 1 }
            var total = fields.reduce(0, +)
            let largestFirst = fields.indices.sorted { (fields[$0], $1) > (fields[$1], $0) }
            for property in largestFirst where total > limit && fields[property] > 1 {
                indirectProperties[name, default: []].insert(property)
                total -= fields[property] - 1
            }
            sizes[name] = max(1, total)
        }
        guard !indirectUnions.isEmpty || !indirectProperties.isEmpty else { return }

        func update(_ declaration: inout TypeDecl, parent: String) {
            let path = parent + "." + declaration.name
            declaration.isIndirect = indirectUnions.contains(path)
            for index in indirectProperties[path] ?? [] {
                declaration.properties[index].isIndirect = true
            }
            for index in declaration.nested.indices {
                update(&declaration.nested[index], parent: path)
            }
        }
        for index in schemas.indices { update(&schemas[index], parent: namespace) }
        for endpoint in endpoints.indices {
            for index in endpoints[endpoint].nested.indices {
                update(
                    &endpoints[endpoint].nested[index],
                    parent: namespace + "." + endpoints[endpoint].name)
            }
        }
        usesIndirect = !indirectProperties.isEmpty
    }
}
#endif
