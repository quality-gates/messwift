public enum TypeMerger {
    public static func merge(files: [FileFacts]) -> ProjectFacts {
        let allFragments = files.flatMap(\.typeFragments)
        let resolvedKeys = resolveKeys(for: allFragments)
        let types = buildMergedTypes(fragments: allFragments, resolvedKeys: resolvedKeys)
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
        resolvedKeys: [TypeKey]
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
                inheritedGenerics: enclosingGenericParams(for: key, fragments: group, in: grouped)
            )
        }
    }

    private static func enclosingGenericParams(
        for key: TypeKey,
        fragments: [TypeFragment],
        in grouped: [TypeKey: [TypeFragment]]
    ) -> Set<String> {
        var candidateFiles = Set(fragments.map(\.span.file))
        if let privateFile = key.privateFile {
            candidateFiles.insert(privateFile)
        }
        var result: Set<String> = []
        var prefix = enclosingPrefix(of: key.qualifiedName)
        while !prefix.isEmpty {
            let publicKey = TypeKey(module: key.module, qualifiedName: prefix, privateFile: nil)
            appendGenerics(from: grouped[publicKey], into: &result)
            for file in candidateFiles {
                let privateKey = TypeKey(module: key.module, qualifiedName: prefix, privateFile: file)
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
        inheritedGenerics: Set<String>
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
                fields: fields,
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
