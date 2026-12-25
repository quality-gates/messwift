public enum CohesionMetrics {
    public static func lcom4(of type: TypeFacts) -> Int {
        guard type.kind != .protocolDecl else { return 1 }

        let storedFields = Set(
            type.fields
                .filter { $0.isStored && !$0.isStatic }
                .map(\.name)
        )
        let candidates = type.methods.filter {
            $0.kind == .method && !$0.signature.isStatic && $0.signature.hasBody
        }
        guard !candidates.isEmpty else { return 1 }

        let index = buildMethodIndex(candidates: candidates, storedFields: storedFields, fields: type.fields)
        var graph = CohesionGraph(count: candidates.count)

        for (methodIndex, method) in candidates.enumerated() {
            if isTrivialAccessor(method, storedFields: storedFields) {
                continue
            }
            recordUsage(
                of: method,
                at: methodIndex,
                storedFields: storedFields,
                index: index,
                into: &graph
            )
        }
        return graph.componentCount()
    }

    private struct MethodIndex {
        let fieldNames: Set<String>
        let accessorFieldByName: [String: String]
        let nonAccessorIndicesByName: [String: [Int]]
    }

    private static func buildMethodIndex(
        candidates: [FunctionFacts],
        storedFields: Set<String>,
        fields: [FieldFacts]
    ) -> MethodIndex {
        var accessorFieldByName: [String: String] = [:]
        var nonAccessorIndicesByName: [String: [Int]] = [:]

        for (idx, method) in candidates.enumerated() {
            if let field = method.usage.wrappedAccessorField, storedFields.contains(field) {
                accessorFieldByName[method.name] = field
            } else {
                nonAccessorIndicesByName[method.name, default: []].append(idx)
            }
        }
        return MethodIndex(
            fieldNames: Set(fields.filter { !$0.isStatic }.map(\.name)),
            accessorFieldByName: accessorFieldByName,
            nonAccessorIndicesByName: nonAccessorIndicesByName
        )
    }

    private static func isTrivialAccessor(
        _ method: FunctionFacts,
        storedFields: Set<String>
    ) -> Bool {
        guard let field = method.usage.wrappedAccessorField else { return false }
        return storedFields.contains(field)
    }

    private static func recordUsage(
        of method: FunctionFacts,
        at methodIndex: Int,
        storedFields: Set<String>,
        index: MethodIndex,
        into graph: inout CohesionGraph
    ) {
        for field in method.usage.selfFieldAccesses where storedFields.contains(field) {
            graph.addFieldUse(method: methodIndex, field: field)
        }
        // Unlabeled method references have the same syntax as field reads.
        let references = method.usage.selfFieldAccesses.subtracting(index.fieldNames)
        for callee in method.usage.selfMethodCalls.union(references) {
            if let wrappedField = index.accessorFieldByName[callee] {
                graph.addFieldUse(method: methodIndex, field: wrappedField)
            } else if let targets = index.nonAccessorIndicesByName[callee] {
                for target in targets where target != methodIndex {
                    graph.addCall(caller: methodIndex, callee: target)
                }
            }
        }
    }
}

private struct CohesionGraph {
    private var parent: [Int]
    private var active: [Bool]
    private var fieldOwner: [String: Int]

    init(count: Int) {
        self.parent = Array(0..<count)
        self.active = Array(repeating: false, count: count)
        self.fieldOwner = [:]
    }

    mutating func addFieldUse(method: Int, field: String) {
        active[method] = true
        if let owner = fieldOwner[field] {
            union(method, owner)
        } else {
            fieldOwner[field] = method
        }
    }

    mutating func addCall(caller: Int, callee: Int) {
        guard caller != callee else { return }
        active[caller] = true
        active[callee] = true
        union(caller, callee)
    }

    mutating func componentCount() -> Int {
        var roots: Set<Int> = []
        for index in active.indices where active[index] {
            roots.insert(find(index))
        }
        return roots.isEmpty ? 1 : roots.count
    }

    private mutating func union(_ first: Int, _ second: Int) {
        let rootA = find(first)
        let rootB = find(second)
        if rootA != rootB {
            parent[rootA] = rootB
        }
    }

    private mutating func find(_ node: Int) -> Int {
        var current = node
        while parent[current] != current {
            parent[current] = parent[parent[current]]
            current = parent[current]
        }
        return current
    }
}
