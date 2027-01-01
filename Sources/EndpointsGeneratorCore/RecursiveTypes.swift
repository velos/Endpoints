#if OpenAPIGenerator
/// Groups vertices that reach each other. `edges[i]` lists the vertices that `i` points to.
/// Returns only the groups with a cycle, including a vertex that points to itself.
func cycles(in edges: [[Int]]) -> [[Int]] {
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
            if group.count > 1 || edges[vertex].contains(vertex) { result.append(group) }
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

    /// Gives every type that stores itself a fixed size. Arrays and dictionaries already
    /// keep their elements elsewhere, so only properties and payloads count. A union in a
    /// cycle becomes an indirect enum, which doesn't show at the call site. Properties are
    /// wrapped only for the cycles that remain.
    mutating func breakStorageCycles() {
        var indirectUnions: Set<String> = []
        func stored(_ declaration: TypeDecl) -> [TypeRef] {
            switch declaration.kind {
            case .alias(let type): return [type.unwrapped]
            case .union(_, let variants): return variants.compactMap { $0?.unwrapped }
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
        var groups: [String: Int] = [:]
        for (group, members) in cycles(in: graph.edges).enumerated() {
            for index in members { groups[graph.names[index]] = group }
        }
        guard !indirectUnions.isEmpty || !groups.isEmpty else { return }

        var usesIndirect = false
        func update(_ declaration: inout TypeDecl, parent: String) {
            let path = parent + "." + declaration.name
            declaration.isIndirect = indirectUnions.contains(path)
            if let group = groups[path] {
                for index in declaration.properties.indices {
                    guard case .named(let target) = declaration.properties[index].type.unwrapped,
                        groups[target] == group
                    else { continue }
                    declaration.properties[index].isIndirect = true
                    usesIndirect = true
                }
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
        self.usesIndirect = usesIndirect
    }
}
#endif
