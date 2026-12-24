public enum TypeMerger {
    public static func merge(files: [FileFacts]) -> ProjectFacts {
        let allFragments = files.flatMap(\.typeFragments)
        let resolvedKeys = resolveKeys(for: allFragments)
        let aliasTables = CallableAliasResolver.buildTablesByModule(files: files)
        let types = buildMergedTypes(
            fragments: allFragments,
            resolvedKeys: resolvedKeys,
            aliasTables: aliasTables
        )
        let allFunctions = collectAllFunctions(files: files, types: types)
        let aggregates = buildAggregates(files: files, types: types)

        return ProjectFacts(
            files: files,
            types: types,
            allFunctions: allFunctions,
            mutatedGlobalsByModule: aggregates.mutatedGlobalsByModule,
            mutatedStaticMembersByModule: aggregates.mutatedStaticMembersByModule,
            protocolMethodsByProtocol: aggregates.protocolMethodsByProtocol,
            referencedMembersByFile: aggregates.referencedMembersByFile,
            referencedPropertiesByFile: aggregates.referencedPropertiesByFile
        )
    }

    private struct NameLookupKey: Hashable {
        let module: String
        let qualifiedName: String
    }

    private struct FileNameLookupKey: Hashable {
        let file: String
        let module: String
        let qualifiedName: String
    }

    private struct ProjectAggregates {
        var mutatedGlobalsByModule: [String: Set<String>] = [:]
        var mutatedStaticMembersByModule: [String: Set<String>] = [:]
        var protocolMethodsByProtocol: [ProtocolKey: Set<String>] = [:]
        var referencedMembersByFile: [String: Set<String>] = [:]
        var referencedPropertiesByFile: [String: Set<String>] = [:]
    }

    private static func resolveKeys(for fragments: [TypeFragment]) -> [TypeKey] {
        var publicPrimaries: Set<NameLookupKey> = []
        var privatePrimaries: Set<FileNameLookupKey> = []

        for fragment in fragments where !fragment.isExtension {
            if let privateFile = fragment.key.privateFile {
                privatePrimaries.insert(
                    FileNameLookupKey(
                        file: privateFile,
                        module: fragment.key.module,
                        qualifiedName: fragment.key.qualifiedName
                    )
                )
            } else {
                publicPrimaries.insert(
                    NameLookupKey(module: fragment.key.module, qualifiedName: fragment.key.qualifiedName)
                )
            }
        }

        return fragments.map { fragment in
            guard fragment.isExtension, fragment.key.privateFile == nil else {
                return fragment.key
            }
            let nameKey = NameLookupKey(
                module: fragment.key.module,
                qualifiedName: fragment.key.qualifiedName
            )
            let fileKey = FileNameLookupKey(
                file: fragment.span.file,
                module: fragment.key.module,
                qualifiedName: fragment.key.qualifiedName
            )
            if !publicPrimaries.contains(nameKey), privatePrimaries.contains(fileKey) {
                return TypeKey(
                    module: fragment.key.module,
                    qualifiedName: fragment.key.qualifiedName,
                    privateFile: fragment.span.file
                )
            }
            return fragment.key
        }
    }

    private static func buildMergedTypes(
        fragments: [TypeFragment],
        resolvedKeys: [TypeKey],
        aliasTables: [String: ModuleAliasTable]
    ) -> [TypeFacts] {
        var order: [TypeKey] = []
        var grouped: [TypeKey: [TypeFragment]] = [:]

        for (fragment, key) in zip(fragments, resolvedKeys) {
            if grouped[key] == nil {
                order.append(key)
            }
            grouped[key, default: []].append(fragment)
        }

        return order.compactMap { key in
            guard let group = grouped[key], !group.isEmpty else { return nil }
            return mergeGroup(
                key: key,
                fragments: group,
                inheritedGenerics: enclosingGenericParams(for: key, fragments: group, in: grouped),
                aliasTable: aliasTables[key.module] ?? .empty
            )
        }
    }

    private static func enclosingGenericParams(
        for key: TypeKey,
        fragments: [TypeFragment],
        in grouped: [TypeKey: [TypeFragment]]
    ) -> Set<String> {
        let ownerFile = key.privateFile ?? fragments.first(where: { !$0.isExtension })?.span.file
        var result: Set<String> = []
        var prefix = enclosingPrefix(of: key.qualifiedName)
        while !prefix.isEmpty {
            let publicKey = TypeKey(module: key.module, qualifiedName: prefix, privateFile: nil)
            if let publicFragments = grouped[publicKey] {
                appendGenerics(from: publicFragments, into: &result)
            } else if let ownerFile {
                let privateKey = TypeKey(module: key.module, qualifiedName: prefix, privateFile: ownerFile)
                appendGenerics(from: grouped[privateKey], into: &result)
            }
            prefix = enclosingPrefix(of: prefix)
        }
        return result
    }

    private static func appendGenerics(
        from fragments: [TypeFragment]?,
        into result: inout Set<String>
    ) {
        guard let fragments else { return }
        for fragment in fragments {
            result.formUnion(fragment.genericParameterNames)
        }
    }

    private static func mergeGroup(
        key: TypeKey,
        fragments: [TypeFragment],
        inheritedGenerics: Set<String>,
        aliasTable: ModuleAliasTable
    ) -> TypeFacts {
        let primary = fragments.first(where: { !$0.isExtension }) ?? fragments[0]
        let shortName = key.qualifiedName.split(separator: ".").last.map(String.init) ?? key.qualifiedName

        var fields: [FieldFacts] = []
        var methods: [FunctionFacts] = []
        var propertyAccessors: [FunctionFacts] = []
        var subscriptAccessLevels: [AccessLevel] = []
        var coupledTypes: Set<String> = []
        var inheritedTypes: Set<String> = []
        var genericParameterNames = inheritedGenerics
        var readMemberNames: Set<String> = []
        var calledMemberNames: Set<String> = []
        var synthesized = false

        for fragment in fragments {
            fields.append(contentsOf: fragment.fields)
            methods.append(contentsOf: rekeyMethods(fragment.methods, to: key))
            propertyAccessors.append(contentsOf: rekeyMethods(fragment.propertyAccessors, to: key))
            subscriptAccessLevels.append(contentsOf: fragment.subscriptAccessLevels)
            coupledTypes.formUnion(fragment.coupledTypes)
            inheritedTypes.formUnion(fragment.inheritedTypes)
            genericParameterNames.formUnion(fragment.genericParameterNames)
            readMemberNames.formUnion(fragment.readMemberNames)
            calledMemberNames.formUnion(fragment.calledMemberNames)
            synthesized = synthesized || fragment.conformsToSynthesizedProtocol
        }

        let resolvedFields = CallableAliasResolver.upgradeCallableFields(
            fields,
            ownerKey: key,
            primaryFile: primary.span.file,
            table: aliasTable
        )

        coupledTypes.remove(key.qualifiedName)
        coupledTypes.remove(shortName)
        if !genericParameterNames.isEmpty {
            coupledTypes = coupledTypes.filter { name in
                let root = name.split(separator: ".").first.map(String.init) ?? name
                return !genericParameterNames.contains(root)
            }
        }

        return TypeFacts(
            key: key,
            name: primary.name,
            kind: primary.kind,
            access: primary.access,
            primarySpan: primary.span,
            allSpans: fragments.map(\.span),
            members: TypeMembers(
                fields: resolvedFields,
                methods: methods,
                propertyAccessors: propertyAccessors,
                subscriptAccessLevels: subscriptAccessLevels,
                coupledTypes: coupledTypes,
                inheritedTypes: inheritedTypes,
                genericParameterNames: genericParameterNames,
                conformsToSynthesizedProtocol: synthesized,
                references: TypeMemberReferences(
                    readMemberNames: readMemberNames,
                    calledMemberNames: calledMemberNames
                )
            )
        )
    }

    private static func rekeyMethods(_ methods: [FunctionFacts], to key: TypeKey) -> [FunctionFacts] {
        methods.map { method in
            guard method.ownerKey != key else { return method }
            return FunctionFacts(
                name: method.name,
                ownerType: method.ownerType,
                ownerKey: key,
                kind: method.kind,
                span: method.span,
                signature: method.signature,
                controlFlow: method.controlFlow,
                usage: method.usage
            )
        }
    }

    private static func collectAllFunctions(
        files: [FileFacts],
        types: [TypeFacts]
    ) -> [FunctionFacts] {
        var result: [FunctionFacts] = []
        for file in files {
            result.append(contentsOf: file.freeFunctions)
        }
        for type in types {
            result.append(contentsOf: type.methods)
            result.append(contentsOf: type.propertyAccessors)
        }
        return result
    }

    private static func buildAggregates(
        files: [FileFacts],
        types: [TypeFacts]
    ) -> ProjectAggregates {
        var aggregates = ProjectAggregates()
        for file in files {
            aggregates.mutatedGlobalsByModule[file.module, default: []].formUnion(file.mutatedIdentifiers)
            aggregates.mutatedStaticMembersByModule[file.module, default: []].formUnion(file.mutatedQualifiedMembers)
            var fileRefs = file.referencedMemberNames
            var filePropRefs = file.referencedPropertyNames
            for fragment in file.typeFragments {
                fileRefs.formUnion(fragment.readMemberNames)
                fileRefs.formUnion(fragment.calledMemberNames)
                filePropRefs.formUnion(fragment.readMemberNames)
            }
            aggregates.referencedMembersByFile[file.path, default: []].formUnion(fileRefs)
            aggregates.referencedPropertiesByFile[file.path, default: []].formUnion(filePropRefs)
        }
        aggregates.protocolMethodsByProtocol = buildProtocolMethods(from: types)
        return aggregates
    }

    private static func buildProtocolMethods(from types: [TypeFacts]) -> [ProtocolKey: Set<String>] {
        var directMethods: [ProtocolKey: Set<String>] = [:]
        var inherits: [ProtocolKey: Set<String>] = [:]
        for type in types where type.kind == .protocolDecl {
            let key = ProtocolKey(module: type.key.module, name: type.key.qualifiedName)
            directMethods[key, default: []].formUnion(type.methods.map(\.name))
            inherits[key, default: []].formUnion(type.inheritedTypes)
        }
        var resolved: [ProtocolKey: Set<String>] = [:]
        for key in directMethods.keys {
            resolved[key] = collectInheritedProtocolMethods(
                startingAt: key,
                directMethods: directMethods,
                inherits: inherits
            )
        }
        return resolved
    }

    private static func collectInheritedProtocolMethods(
        startingAt root: ProtocolKey,
        directMethods: [ProtocolKey: Set<String>],
        inherits: [ProtocolKey: Set<String>]
    ) -> Set<String> {
        var methods: Set<String> = []
        var visited: Set<ProtocolKey> = []
        var queue: [ProtocolKey] = [root]
        while let current = queue.popLast() {
            guard visited.insert(current).inserted else { continue }
            if let names = directMethods[current] {
                methods.formUnion(names)
            }
            for parent in inherits[current] ?? [] {
                if let resolvedParent = resolveProtocolKey(
                    parent,
                    fromScope: current.name,
                    module: current.module,
                    in: directMethods
                ) {
                    queue.append(resolvedParent)
                }
            }
        }
        return methods
    }

    private static func resolveProtocolKey(
        _ name: String,
        fromScope scopeName: String,
        module: String,
        in directMethods: [ProtocolKey: Set<String>]
    ) -> ProtocolKey? {
        var prefix = enclosingPrefix(of: scopeName)
        while !prefix.isEmpty {
            let candidate = ProtocolKey(module: module, name: "\(prefix).\(name)")
            if directMethods[candidate] != nil {
                return candidate
            }
            prefix = enclosingPrefix(of: prefix)
        }
        let topLevel = ProtocolKey(module: module, name: name)
        if directMethods[topLevel] != nil {
            return topLevel
        }
        let modulePrefix = "\(module)."
        if name.hasPrefix(modulePrefix) {
            let stripped = ProtocolKey(module: module, name: String(name.dropFirst(modulePrefix.count)))
            if directMethods[stripped] != nil {
                return stripped
            }
        }
        return nil
    }

    private static func enclosingPrefix(of qualifiedName: String) -> String {
        guard let dot = qualifiedName.lastIndex(of: ".") else {
            return ""
        }
        return String(qualifiedName[..<dot])
    }
}

private struct ModuleAliasTable {
    let moduleTargets: [String: String]
    let privateTargetsByFile: [String: [String: String]]

    static let empty = ModuleAliasTable(moduleTargets: [:], privateTargetsByFile: [:])

    var isEmpty: Bool {
        moduleTargets.isEmpty && privateTargetsByFile.isEmpty
    }
}

private enum CallableAliasResolver {
    static func buildTablesByModule(files: [FileFacts]) -> [String: ModuleAliasTable] {
        var moduleTargets: [String: [String: String]] = [:]
        var privateTargets: [String: [String: [String: String]]] = [:]
        var modules: Set<String> = []

        for file in files {
            modules.insert(file.module)
            for (alias, target) in file.typeAliasTargets {
                moduleTargets[file.module, default: [:]][alias] = target
            }
            if !file.privateTypeAliasTargets.isEmpty {
                privateTargets[file.module, default: [:]][file.path] = file.privateTypeAliasTargets
            }
        }
        var tables: [String: ModuleAliasTable] = [:]
        for module in modules {
            tables[module] = ModuleAliasTable(
                moduleTargets: moduleTargets[module] ?? [:],
                privateTargetsByFile: privateTargets[module] ?? [:]
            )
        }
        return tables
    }

    static func upgradeCallableFields(
        _ fields: [FieldFacts],
        ownerKey: TypeKey,
        primaryFile: String,
        table: ModuleAliasTable
    ) -> [FieldFacts] {
        guard !table.isEmpty else { return fields }
        var effectiveByFile: [String: [String: String]] = [:]
        return fields.map { field in
            guard !field.isCallable, let typeName = field.typeName else {
                return field
            }
            let file = field.file.isEmpty ? primaryFile : field.file
            let aliases = effectiveAliases(for: file, table: table, cache: &effectiveByFile)
            guard isCallableType(
                typeName,
                inOwner: ownerKey.qualifiedName,
                module: ownerKey.module,
                aliases: aliases
            ) else {
                return field
            }
            return FieldFacts(
                name: field.name,
                line: field.line,
                access: field.access,
                isStatic: field.isStatic,
                isMutable: field.isMutable,
                isStored: field.isStored,
                file: field.file,
                isCallable: true,
                typeName: field.typeName
            )
        }
    }

    private static func effectiveAliases(
        for file: String,
        table: ModuleAliasTable,
        cache: inout [String: [String: String]]
    ) -> [String: String] {
        if let cached = cache[file] {
            return cached
        }
        let merged = table.moduleTargets.merging(
            table.privateTargetsByFile[file] ?? [:],
            uniquingKeysWith: { _, local in local }
        )
        cache[file] = merged
        return merged
    }

    private static func isCallableType(
        _ typeName: String,
        inOwner ownerQualifiedName: String,
        module: String,
        aliases: [String: String]
    ) -> Bool {
        guard let resolved = resolveScopedName(
            typeName,
            fromScope: ownerQualifiedName,
            module: module,
            contains: { aliases[$0] != nil }
        ) else {
            return false
        }
        return resolvesToFunction(resolved, in: aliases, module: module)
    }

    private static func resolvesToFunction(
        _ start: String,
        in aliases: [String: String],
        module: String
    ) -> Bool {
        var visited: Set<String> = []
        var current = start
        while visited.insert(current).inserted {
            guard let target = aliases[current] else { return false }
            if target == DeclarationExtractor.functionTypeSentinel {
                return true
            }
            let scope = enclosingPrefix(of: current)
            guard let next = resolveScopedName(
                target,
                fromScope: scope,
                module: module,
                contains: { aliases[$0] != nil }
            ) else {
                return false
            }
            current = next
        }
        return false
    }

    private static func resolveScopedName(
        _ name: String,
        fromScope scope: String,
        module: String,
        contains: (String) -> Bool
    ) -> String? {
        var prefix = scope
        while !prefix.isEmpty {
            let candidate = "\(prefix).\(name)"
            if contains(candidate) {
                return candidate
            }
            prefix = enclosingPrefix(of: prefix)
        }
        if contains(name) {
            return name
        }
        let modulePrefix = "\(module)."
        if name.hasPrefix(modulePrefix) {
            let stripped = String(name.dropFirst(modulePrefix.count))
            if contains(stripped) {
                return stripped
            }
        }
        return nil
    }

    private static func enclosingPrefix(of qualifiedName: String) -> String {
        guard let dot = qualifiedName.lastIndex(of: ".") else {
            return ""
        }
        return String(qualifiedName[..<dot])
    }
}
