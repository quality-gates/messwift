import Foundation

public struct TypeKey: Sendable, Hashable {
    public let module: String
    public let qualifiedName: String
    public let privateFile: String?

    public init(module: String, qualifiedName: String, privateFile: String? = nil) {
        self.module = module
        self.qualifiedName = qualifiedName
        self.privateFile = privateFile
    }
}

public struct ProtocolKey: Sendable, Hashable {
    public let module: String
    public let name: String

    public init(module: String, name: String) {
        self.module = module
        self.name = name
    }
}

struct FieldFlags: OptionSet, Sendable, Hashable {
    let rawValue: UInt8

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    static let isStatic = FieldFlags(rawValue: 1 << 0)
    static let isMutable = FieldFlags(rawValue: 1 << 1)
    static let isStored = FieldFlags(rawValue: 1 << 2)
    static let isCallable = FieldFlags(rawValue: 1 << 3)
    static let hasPropertyWrapper = FieldFlags(rawValue: 1 << 4)

    static func make(
        isStatic: Bool = false,
        isMutable: Bool = false,
        isStored: Bool = false,
        isCallable: Bool = false,
        hasPropertyWrapper: Bool = false
    ) -> FieldFlags {
        var result: FieldFlags = []
        if isStatic { result.insert(.isStatic) }
        if isMutable { result.insert(.isMutable) }
        if isStored { result.insert(.isStored) }
        if isCallable { result.insert(.isCallable) }
        if hasPropertyWrapper { result.insert(.hasPropertyWrapper) }
        return result
    }
}

public struct FieldFacts: Sendable, Hashable {
    public let name: String
    public let file: String
    public let line: Int
    public let access: AccessLevel
    let flags: FieldFlags
    public let typeName: String?

    public var isStatic: Bool { flags.contains(.isStatic) }
    public var isMutable: Bool { flags.contains(.isMutable) }
    public var isStored: Bool { flags.contains(.isStored) }
    public var isCallable: Bool { flags.contains(.isCallable) }
    public var hasPropertyWrapper: Bool { flags.contains(.hasPropertyWrapper) }

    init(
        name: String,
        line: Int,
        access: AccessLevel,
        flags: FieldFlags,
        file: String = "",
        typeName: String? = nil
    ) {
        self.name = name
        self.file = file
        self.line = line
        self.access = access
        self.flags = flags
        self.typeName = typeName
    }

    public init(
        name: String,
        line: Int,
        access: AccessLevel,
        isStatic: Bool,
        isMutable: Bool,
        isStored: Bool,
        file: String = "",
        isCallable: Bool = false,
        typeName: String? = nil
    ) {
        self.init(
            name: name,
            line: line,
            access: access,
            flags: FieldFlags.make(
                isStatic: isStatic,
                isMutable: isMutable,
                isStored: isStored,
                isCallable: isCallable
            ),
            file: file,
            typeName: typeName
        )
    }
}

public struct ParameterFacts: Sendable, Hashable {
    public let name: String
    public let line: Int
    public let isWildcard: Bool
    public let isInOut: Bool
    public let typeName: String?
    public let hasDefaultValue: Bool
    public let isVariadic: Bool
    let externalLabel: String?
    let acceptsClosure: Bool

    public init(name: String, line: Int, isWildcard: Bool, isInOut: Bool) {
        self.name = name
        self.line = line
        self.isWildcard = isWildcard
        self.isInOut = isInOut
        self.typeName = nil
        self.hasDefaultValue = false
        self.isVariadic = false
        self.externalLabel = nil
        self.acceptsClosure = true
    }

    init(
        name: String,
        line: Int,
        isWildcard: Bool,
        isInOut: Bool,
        typeName: String?,
        hasDefaultValue: Bool = false,
        isVariadic: Bool = false,
        externalLabel: String? = nil,
        acceptsClosure: Bool = true
    ) {
        self.name = name
        self.line = line
        self.isWildcard = isWildcard
        self.isInOut = isInOut
        self.typeName = typeName
        self.hasDefaultValue = hasDefaultValue
        self.isVariadic = isVariadic
        self.externalLabel = externalLabel
        self.acceptsClosure = acceptsClosure
    }
}

public struct LocalBindingFacts: Sendable, Hashable {
    public let name: String
    public let line: Int
    public let isLoopVariable: Bool
    public let isRead: Bool

    public init(name: String, line: Int, isLoopVariable: Bool, isRead: Bool) {
        self.name = name
        self.line = line
        self.isLoopVariable = isLoopVariable
        self.isRead = isRead
    }
}

enum CallName: Sendable, Hashable {
    case path(String)
    case expression(ArraySlice<UInt8>, suffix: String)

    var text: String {
        switch self {
        case .path(let name): return name
        case .expression(let bytes, let suffix): return String(decoding: bytes, as: UTF8.self) + suffix
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(text)
    }
}

public struct CallFact: Sendable, Hashable {
    public let name: String
    let target: CallName
    public var qualifiedName: String { target.text }
    public let line: Int
    public let isSelfCall: Bool
    public let isShadowed: Bool
    public let argumentCount: Int

    public init(name: String, qualifiedName: String, line: Int, isSelfCall: Bool) {
        self.name = name
        self.target = .path(qualifiedName)
        self.line = line
        self.isSelfCall = isSelfCall
        self.isShadowed = false
        self.argumentCount = 0
    }

    init(
        name: String,
        qualifiedName: CallName,
        line: Int,
        isSelfCall: Bool,
        isShadowed: Bool = false,
        argumentCount: Int
    ) {
        self.name = name
        self.target = qualifiedName
        self.line = line
        self.isSelfCall = isSelfCall
        self.isShadowed = isShadowed
        self.argumentCount = argumentCount
    }
}

public struct LoopCountHit: Sendable, Hashable {
    public let name: String
    public let loopKind: String
    public let line: Int

    public init(name: String, loopKind: String, line: Int) {
        self.name = name
        self.loopKind = loopKind
        self.line = line
    }
}

public struct FunctionSignatureFacts: Sendable, Hashable {
    public let access: AccessLevel
    public let isStatic: Bool
    public let isOverride: Bool
    public let hasBody: Bool
    public let returnCount: Int
    public let parameters: [ParameterFacts]

    public init(
        access: AccessLevel,
        isStatic: Bool,
        isOverride: Bool,
        hasBody: Bool,
        returnCount: Int,
        parameters: [ParameterFacts]
    ) {
        self.access = access
        self.isStatic = isStatic
        self.isOverride = isOverride
        self.hasBody = hasBody
        self.returnCount = returnCount
        self.parameters = parameters
    }
}

public struct FunctionUsageFacts: Sendable, Hashable {
    public let unreadParameters: [ParameterFacts]
    public let locals: [LocalBindingFacts]
    public let calls: [CallFact]
    public let selfFieldAccesses: Set<String>
    public let selfMethodCalls: Set<String>
    public let wrappedAccessorField: String?
    public let emptyCatchLines: [Int]
    public let loopCountHits: [LoopCountHit]
    public let memberReferences: TypeMemberReferences

    public static let empty = FunctionUsageFacts(
        unreadParameters: [],
        locals: [],
        calls: [],
        selfFieldAccesses: [],
        selfMethodCalls: [],
        wrappedAccessorField: nil,
        emptyCatchLines: [],
        loopCountHits: [],
        memberReferences: TypeMemberReferences()
    )

    public init(
        unreadParameters: [ParameterFacts] = [],
        locals: [LocalBindingFacts] = [],
        calls: [CallFact] = [],
        selfFieldAccesses: Set<String> = [],
        selfMethodCalls: Set<String> = [],
        wrappedAccessorField: String? = nil,
        emptyCatchLines: [Int] = [],
        loopCountHits: [LoopCountHit] = []
    ) {
        self.unreadParameters = unreadParameters
        self.locals = locals
        self.calls = calls
        self.selfFieldAccesses = selfFieldAccesses
        self.selfMethodCalls = selfMethodCalls
        self.wrappedAccessorField = wrappedAccessorField
        self.emptyCatchLines = emptyCatchLines
        self.loopCountHits = loopCountHits
        self.memberReferences = TypeMemberReferences()
    }

    init(
        unreadParameters: [ParameterFacts] = [],
        locals: [LocalBindingFacts] = [],
        calls: [CallFact] = [],
        selfFieldAccesses: Set<String> = [],
        selfMethodCalls: Set<String> = [],
        wrappedAccessorField: String? = nil,
        emptyCatchLines: [Int] = [],
        loopCountHits: [LoopCountHit] = [],
        memberReferences: TypeMemberReferences
    ) {
        self.unreadParameters = unreadParameters
        self.locals = locals
        self.calls = calls
        self.selfFieldAccesses = selfFieldAccesses
        self.selfMethodCalls = selfMethodCalls
        self.wrappedAccessorField = wrappedAccessorField
        self.emptyCatchLines = emptyCatchLines
        self.loopCountHits = loopCountHits
        self.memberReferences = memberReferences
    }
}

public struct FunctionFacts: Sendable, Hashable {
    public let name: String
    public let ownerType: String?
    public let ownerKey: TypeKey?
    public let kind: CallableKind
    public let span: SourceSpan
    let byteOffsetRange: Range<Int>?
    public let signature: FunctionSignatureFacts
    public let controlFlow: ControlNode
    public let usage: FunctionUsageFacts

    public init(
        name: String,
        ownerType: String?,
        ownerKey: TypeKey?,
        kind: CallableKind,
        span: SourceSpan,
        signature: FunctionSignatureFacts,
        controlFlow: ControlNode,
        usage: FunctionUsageFacts
    ) {
        self.name = name
        self.ownerType = ownerType
        self.ownerKey = ownerKey
        self.kind = kind
        self.span = span
        self.byteOffsetRange = nil
        self.signature = signature
        self.controlFlow = controlFlow
        self.usage = usage
    }

    init(
        name: String,
        ownerType: String?,
        ownerKey: TypeKey?,
        kind: CallableKind,
        span: SourceSpan,
        signature: FunctionSignatureFacts,
        controlFlow: ControlNode,
        usage: FunctionUsageFacts,
        byteOffsetRange: Range<Int>?
    ) {
        self.name = name
        self.ownerType = ownerType
        self.ownerKey = ownerKey
        self.kind = kind
        self.span = span
        self.byteOffsetRange = byteOffsetRange
        self.signature = signature
        self.controlFlow = controlFlow
        self.usage = usage
    }
}

enum CurriedLiteralKind: Sendable, Hashable {
    case integer
    case float
    case string
    case boolean
    case nilLiteral
    case array
    case dictionary
    case nonLiteral

    private static let protocolsByKind: [CurriedLiteralKind: Set<String>] = [
        .integer: ["ExpressibleByIntegerLiteral"],
        .float: ["ExpressibleByFloatLiteral"],
        .string: [
            "ExpressibleByStringLiteral",
            "ExpressibleByStringInterpolation",
            "ExpressibleByExtendedGraphemeClusterLiteral",
            "ExpressibleByUnicodeScalarLiteral",
        ],
        .boolean: ["ExpressibleByBooleanLiteral"],
        .nilLiteral: ["ExpressibleByNilLiteral"],
        .array: ["ExpressibleByArrayLiteral"],
        .dictionary: ["ExpressibleByDictionaryLiteral"],
        .nonLiteral: [],
    ]

    func matchesConformance(in inheritedTypes: Set<String>) -> Bool {
        guard let required = Self.protocolsByKind[self], !required.isEmpty else { return false }
        return inheritedTypes.contains { inherited in
            if required.contains(inherited) {
                return true
            }
            return inherited.hasPrefix("Swift.") && required.contains(String(inherited.dropFirst(6)))
        }
    }
}

enum CallArgumentLabel: Sendable, Hashable {
    case named(String, requiresClosure: Bool = false)
    case unlabeled(requiresClosure: Bool = false)
    case trailingClosure
}

enum CallDispatchKind: Sendable, Hashable {
    case any
    case instance
    case staticOnly
}

struct CallSignature: Sendable, Hashable {
    let labels: [CallArgumentLabel]
    let dispatch: CallDispatchKind
    let exactMatch: Bool
    let singleArgTypeName: String?

    var argumentCount: Int { labels.count }

    init(
        labels: [CallArgumentLabel],
        dispatch: CallDispatchKind = .any,
        exactMatch: Bool = false,
        singleArgTypeName: String? = nil
    ) {
        self.labels = labels
        self.dispatch = dispatch
        self.exactMatch = exactMatch
        self.singleArgTypeName = singleArgTypeName
    }
}

enum TypeAliasPathResolver {
    static let functionTypeSentinel = "<function>"
    private static let resolutionSteps = 8

    struct MemberPaths {
        private var leaves: Set<String> = []
        private var components: Set<String> = []
        private(set) var removableComponents = 0
        private(set) var removableBytes = 0

        // A canonical spelling uses at most four bytes per decomposed scalar.
        static func spellingBytes(_ name: String) -> Int {
            4 * name.decomposedStringWithCanonicalMapping.unicodeScalars.count
        }

        mutating func include(_ aliases: [String: String]) {
            for key in aliases.keys {
                // Even a top-level alias can shorten an expression such as LongAlias.Item?.
                removableBytes = max(removableBytes, resolutionSteps * Self.spellingBytes(key))
                guard let dot = key.unicodeScalars.lastIndex(of: ".") else { continue }
                leaves.insert(String(key.unicodeScalars[key.unicodeScalars.index(after: dot)...]))
                // Each prefix rewrite replaces one alias key with a nonempty target.
                let parts = key.unicodeScalars.split(separator: ".", omittingEmptySubsequences: false)
                components.formUnion(parts.map(String.init))
                let dots = parts.count - 1
                removableComponents = max(removableComponents, resolutionSteps * dots)
            }
        }

        // Owner-relative lookup can start at any component of a qualified key.
        func canStartTypePath(_ name: String, owner: String) -> Bool {
            if components.contains(name) || owner == name { return true }
            guard owner.unicodeScalars.contains(".") else { return false }
            return owner.unicodeScalars.split(separator: ".").contains { String($0) == name }
        }

        func possibleComponents(endingIn leaf: String, owner: String) -> Int {
            // The last component must survive in the owner or end a rewritten alias key.
            guard owner.hasSuffix(".\(leaf)") || leaves.contains(leaf) else { return 0 }
            return owner.unicodeScalars.split(separator: ".").count + removableComponents
        }
    }

    private static let nonClosureBuiltinTypes: Set<String> = [
        "Int", "Int8", "Int16", "Int32", "Int64",
        "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
        "Float", "Float16", "Float32", "Float64", "Double",
        "Bool", "String", "Substring", "Character", "StaticString",
        "Void", "Never", "Array", "Dictionary", "Set",
        "Range", "ClosedRange", "Data", "URL", "Date", "UUID", "Decimal",
    ]

    private static let stdlibQualifierPrefixes: Set<String> = ["Swift", "Foundation"]

    static func isKnownBuiltinType(_ name: String) -> Bool {
        let parts = name.split(separator: ".").map(String.init)
        if parts.count == 1 {
            return nonClosureBuiltinTypes.contains(parts[0])
        }
        if parts.count == 2, stdlibQualifierPrefixes.contains(parts[0]) {
            return nonClosureBuiltinTypes.contains(parts[1])
        }
        return false
    }

    static func qualifySelfTarget(_ target: String, ownerType: String?) -> String {
        guard let ownerType, !ownerType.isEmpty else { return target }
        if target == "Self" {
            return ownerType
        }
        if target.hasPrefix("Self.") {
            return "\(ownerType).\(target.dropFirst(5))"
        }
        return target
    }

    static func resolve(
        _ typeName: String,
        ownerType: String? = nil,
        aliases: [String: String]
    ) -> String {
        guard !aliases.isEmpty else { return typeName }
        var current = typeName
        var seen: Set<String> = [current]
        for _ in 0..<resolutionSteps {
            guard let next = step(current, ownerType: ownerType, aliases: aliases),
                  seen.insert(next).inserted else {
                break
            }
            current = next
        }
        return current
    }

    static func resolvesToFunction(
        _ typeName: String,
        ownerType: String? = nil,
        aliases: [String: String]
    ) -> Bool {
        guard !aliases.isEmpty else { return false }
        let resolved = resolve(typeName, ownerType: ownerType, aliases: aliases)
        return lookup(resolved, ownerType: ownerType, aliases: aliases) == functionTypeSentinel
    }

    private static func step(
        _ typeName: String,
        ownerType: String?,
        aliases: [String: String]
    ) -> String? {
        if let direct = lookup(typeName, ownerType: ownerType, aliases: aliases),
           direct != functionTypeSentinel {
            return direct
        }
        let parts = typeName.split(separator: ".").map(String.init)
        guard parts.count > 1 else { return nil }
        for prefixLength in stride(from: parts.count - 1, through: 1, by: -1) {
            let prefix = parts[0..<prefixLength].joined(separator: ".")
            if let target = lookup(prefix, ownerType: ownerType, aliases: aliases),
               target != functionTypeSentinel {
                let tail = parts[prefixLength...].joined(separator: ".")
                return "\(target).\(tail)"
            }
        }
        return nil
    }

    private static func lookup(
        _ name: String,
        ownerType: String?,
        aliases: [String: String]
    ) -> String? {
        if let ownerType, !ownerType.isEmpty {
            var prefix = ownerType
            while !prefix.isEmpty {
                if let hit = aliases["\(prefix).\(name)"] {
                    return hit
                }
                guard let dot = prefix.lastIndex(of: ".") else { break }
                prefix = String(prefix[..<dot])
            }
        }
        return aliases[name]
    }
}

struct LiteralCurriedArity: Sendable, Hashable {
    let signature: CallSignature
    let literalKind: CurriedLiteralKind
}

struct LocalTypeScope: Sendable, Hashable {
    let declarationRange: Range<Int>
    let enclosingBlockRange: Range<Int>
    let shadowRange: Range<Int>
    let excludedSiblingRanges: [Range<Int>]

    init(
        declarationRange: Range<Int>,
        enclosingBlockRange: Range<Int>,
        shadowRange: Range<Int>? = nil,
        excludedSiblingRanges: [Range<Int>] = []
    ) {
        self.declarationRange = declarationRange
        self.enclosingBlockRange = enclosingBlockRange
        self.shadowRange = shadowRange ?? enclosingBlockRange
        self.excludedSiblingRanges = excludedSiblingRanges
    }
}

public struct TypeMemberReferences: Sendable, Hashable {
    public let readMemberNames: Set<String>
    public let calledMemberNames: Set<String>
    let calledMemberSignatures: [String: Set<CallSignature>]
    let curriedMemberSignatures: [String: Set<CallSignature>]
    let literalCurriedMemberSignatures: [String: Set<LiteralCurriedArity>]
    let curriedStaticMemberSignatures: [String: Set<CallSignature>]
    let partialInstanceMethodNames: Set<String>

    public init(
        readMemberNames: Set<String> = [],
        calledMemberNames: Set<String> = []
    ) {
        self.readMemberNames = readMemberNames
        self.calledMemberNames = calledMemberNames
        self.calledMemberSignatures = [:]
        self.curriedMemberSignatures = [:]
        self.literalCurriedMemberSignatures = [:]
        self.curriedStaticMemberSignatures = [:]
        self.partialInstanceMethodNames = []
    }

    init(
        readMemberNames: Set<String> = [],
        calledMemberNames: Set<String> = [],
        calledMemberSignatures: [String: Set<CallSignature>] = [:],
        curriedMemberSignatures: [String: Set<CallSignature>] = [:],
        literalCurriedMemberSignatures: [String: Set<LiteralCurriedArity>] = [:],
        curriedStaticMemberSignatures: [String: Set<CallSignature>] = [:],
        partialInstanceMethodNames: Set<String> = []
    ) {
        self.readMemberNames = readMemberNames
        self.calledMemberNames = calledMemberNames
        self.calledMemberSignatures = calledMemberSignatures
        self.curriedMemberSignatures = curriedMemberSignatures
        self.literalCurriedMemberSignatures = literalCurriedMemberSignatures
        self.curriedStaticMemberSignatures = curriedStaticMemberSignatures
        self.partialInstanceMethodNames = partialInstanceMethodNames
    }

    func merging(_ other: TypeMemberReferences) -> TypeMemberReferences {
        TypeMemberReferences(
            readMemberNames: readMemberNames.union(other.readMemberNames),
            calledMemberNames: calledMemberNames.union(other.calledMemberNames),
            calledMemberSignatures: Self.mergeSets(calledMemberSignatures, other.calledMemberSignatures),
            curriedMemberSignatures: Self.mergeSets(curriedMemberSignatures, other.curriedMemberSignatures),
            literalCurriedMemberSignatures: Self.mergeSets(
                literalCurriedMemberSignatures,
                other.literalCurriedMemberSignatures
            ),
            curriedStaticMemberSignatures: Self.mergeSets(
                curriedStaticMemberSignatures,
                other.curriedStaticMemberSignatures
            ),
            partialInstanceMethodNames: partialInstanceMethodNames.union(other.partialInstanceMethodNames)
        )
    }

    func hasAnyRecordedSignatures(for name: String) -> Bool {
        !(calledMemberSignatures[name]?.isEmpty ?? true)
            || !(curriedMemberSignatures[name]?.isEmpty ?? true)
            || !(literalCurriedMemberSignatures[name]?.isEmpty ?? true)
            || !(curriedStaticMemberSignatures[name]?.isEmpty ?? true)
    }

    private static func mergeSets<T: Hashable>(
        _ lhs: [String: Set<T>],
        _ rhs: [String: Set<T>]
    ) -> [String: Set<T>] {
        var merged = lhs
        for (name, values) in rhs {
            merged[name, default: []].formUnion(values)
        }
        return merged
    }
}

struct TypeReferenceSummary: Sendable, Hashable {
    let readMemberNames: Set<String>
    let calledMemberNames: Set<String>
    let initializerReferences: TypeMemberReferences
    let localTypeScope: LocalTypeScope?
    let isDeclaredInScan: Bool
    let declarationRangesByFile: [String: [Range<Int>]]

    init(
        readMemberNames: Set<String> = [],
        calledMemberNames: Set<String> = [],
        initializerReferences: TypeMemberReferences = TypeMemberReferences(),
        localTypeScope: LocalTypeScope? = nil,
        isDeclaredInScan: Bool = true,
        declarationRangesByFile: [String: [Range<Int>]] = [:]
    ) {
        self.isDeclaredInScan = isDeclaredInScan
        self.declarationRangesByFile = declarationRangesByFile
        self.readMemberNames = readMemberNames
        self.calledMemberNames = calledMemberNames
        self.initializerReferences = initializerReferences
        self.localTypeScope = localTypeScope
    }
}

public struct TypeMembers: Sendable, Hashable {
    public let fields: [FieldFacts]
    public let methods: [FunctionFacts]
    public let propertyAccessors: [FunctionFacts]
    public let subscriptAccessLevels: [AccessLevel]
    public let coupledTypes: Set<String>
    public let inheritedTypes: Set<String>
    public let genericParameterNames: Set<String>
    public let conformsToSynthesizedProtocol: Bool
    public let readMemberNames: Set<String>
    public let calledMemberNames: Set<String>
    let initializerReferences: TypeMemberReferences
    let localTypeScope: LocalTypeScope?
    let isDeclaredInScan: Bool
    let declarationRangesByFile: [String: [Range<Int>]]

    public init(
        fields: [FieldFacts] = [],
        methods: [FunctionFacts] = [],
        propertyAccessors: [FunctionFacts] = [],
        subscriptAccessLevels: [AccessLevel] = [],
        coupledTypes: Set<String> = [],
        inheritedTypes: Set<String> = [],
        genericParameterNames: Set<String> = [],
        conformsToSynthesizedProtocol: Bool = false,
        references: TypeMemberReferences = TypeMemberReferences()
    ) {
        self.init(
            fields: fields,
            methods: methods,
            propertyAccessors: propertyAccessors,
            subscriptAccessLevels: subscriptAccessLevels,
            coupledTypes: coupledTypes,
            inheritedTypes: inheritedTypes,
            genericParameterNames: genericParameterNames,
            conformsToSynthesizedProtocol: conformsToSynthesizedProtocol,
            references: TypeReferenceSummary(
                readMemberNames: references.readMemberNames,
                calledMemberNames: references.calledMemberNames,
                initializerReferences: references
            )
        )
    }

    init(
        fields: [FieldFacts] = [],
        methods: [FunctionFacts] = [],
        propertyAccessors: [FunctionFacts] = [],
        subscriptAccessLevels: [AccessLevel] = [],
        coupledTypes: Set<String> = [],
        inheritedTypes: Set<String> = [],
        genericParameterNames: Set<String> = [],
        conformsToSynthesizedProtocol: Bool = false,
        references: TypeReferenceSummary
    ) {
        self.fields = fields
        self.methods = methods
        self.propertyAccessors = propertyAccessors
        self.subscriptAccessLevels = subscriptAccessLevels
        self.coupledTypes = coupledTypes
        self.inheritedTypes = inheritedTypes
        self.genericParameterNames = genericParameterNames
        self.conformsToSynthesizedProtocol = conformsToSynthesizedProtocol
        self.readMemberNames = references.readMemberNames
        self.calledMemberNames = references.calledMemberNames
        self.initializerReferences = references.initializerReferences
        self.localTypeScope = references.localTypeScope
        self.isDeclaredInScan = references.isDeclaredInScan
        self.declarationRangesByFile = references.declarationRangesByFile
    }
}

public struct TypeFragment: Sendable, Hashable {
    public let key: TypeKey
    public let name: String
    public let kind: TypeKind
    public let isExtension: Bool
    public let access: AccessLevel
    public let span: SourceSpan
    private let members: TypeMembers

    public var fields: [FieldFacts] { members.fields }
    public var methods: [FunctionFacts] { members.methods }
    public var propertyAccessors: [FunctionFacts] { members.propertyAccessors }
    public var subscriptAccessLevels: [AccessLevel] { members.subscriptAccessLevels }
    public var coupledTypes: Set<String> { members.coupledTypes }
    public var inheritedTypes: Set<String> { members.inheritedTypes }
    public var genericParameterNames: Set<String> { members.genericParameterNames }
    public var conformsToSynthesizedProtocol: Bool { members.conformsToSynthesizedProtocol }
    public var readMemberNames: Set<String> { members.readMemberNames }
    public var calledMemberNames: Set<String> { members.calledMemberNames }
    var initializerReferences: TypeMemberReferences { members.initializerReferences }
    var localTypeScope: LocalTypeScope? { members.localTypeScope }
    var declarationRangesByFile: [String: [Range<Int>]] { members.declarationRangesByFile }

    public init(
        key: TypeKey,
        name: String,
        kind: TypeKind,
        isExtension: Bool,
        access: AccessLevel,
        span: SourceSpan,
        members: TypeMembers = TypeMembers()
    ) {
        self.key = key
        self.name = name
        self.kind = kind
        self.isExtension = isExtension
        self.access = access
        self.span = span
        self.members = members
    }
}

public struct TypeFacts: Sendable, Hashable {
    public let key: TypeKey
    public let name: String
    public let kind: TypeKind
    public let access: AccessLevel
    public let primarySpan: SourceSpan
    public let allSpans: [SourceSpan]
    private let members: TypeMembers

    public var fields: [FieldFacts] { members.fields }
    public var methods: [FunctionFacts] { members.methods }
    public var propertyAccessors: [FunctionFacts] { members.propertyAccessors }
    public var subscriptAccessLevels: [AccessLevel] { members.subscriptAccessLevels }
    public var coupledTypes: Set<String> { members.coupledTypes }
    public var inheritedTypes: Set<String> { members.inheritedTypes }
    public var genericParameterNames: Set<String> { members.genericParameterNames }
    public var conformsToSynthesizedProtocol: Bool { members.conformsToSynthesizedProtocol }
    public var readMemberNames: Set<String> { members.readMemberNames }
    public var calledMemberNames: Set<String> { members.calledMemberNames }
    var initializerReferences: TypeMemberReferences { members.initializerReferences }
    var localTypeScope: LocalTypeScope? { members.localTypeScope }
    var isDeclaredInScan: Bool { members.isDeclaredInScan }
    var declarationRangesByFile: [String: [Range<Int>]] { members.declarationRangesByFile }

    public init(
        key: TypeKey,
        name: String,
        kind: TypeKind,
        access: AccessLevel,
        primarySpan: SourceSpan,
        allSpans: [SourceSpan],
        members: TypeMembers = TypeMembers()
    ) {
        self.key = key
        self.name = name
        self.kind = kind
        self.access = access
        self.primarySpan = primarySpan
        self.allSpans = allSpans
        self.members = members
    }
}

public struct GlobalVarFacts: Sendable, Hashable {
    public let name: String
    public let ownerType: String?
    public let line: Int
    public let isStatic: Bool
    let ownerKey: TypeKey?
    let localScope: LocalTypeScope?

    public init(name: String, ownerType: String?, line: Int, isStatic: Bool) {
        self.name = name
        self.ownerType = ownerType
        self.line = line
        self.isStatic = isStatic
        self.ownerKey = nil
        self.localScope = nil
    }

    init(
        name: String,
        ownerType: String?,
        line: Int,
        isStatic: Bool,
        ownerKey: TypeKey? = nil,
        localScope: LocalTypeScope?
    ) {
        self.name = name
        self.ownerType = ownerType
        self.line = line
        self.isStatic = isStatic
        self.ownerKey = ownerKey
        self.localScope = localScope
    }
}

enum ReceiverHint: Sendable, Hashable {
    case implicitMember
    case field(owner: String, name: String)
}

enum TypeQualification: Sendable, Equatable {
    case root(String)
    indirect case member(TypeQualification, String)

    var text: String {
        if case let .root(name) = self { return name }
        var parts: [String] = []
        var current = self
        while case let .member(parent, name) = current {
            parts.append(name)
            current = parent
        }
        if case let .root(root) = current { parts.append(root) }
        return parts.reversed().joined(separator: ".")
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text
    }
}

struct CallSiteFact: Sendable, Hashable {
    let offset: Int
    let callSignature: CallSignature?
    let curriedSignature: CallSignature?
    let literalCurriedKind: CurriedLiteralKind?
    private let qualification: TypeQualification?
    let receiverTypeName: String?
    let receiverOriginOffset: Int?
    let receiverHint: ReceiverHint?
    let isPartialInstanceApp: Bool

    var typeQualification: String? { qualification?.text }

    // Sites are grouped by file and name. Hash the position, not every enclosing path.
    func hash(into hasher: inout Hasher) {
        hasher.combine(offset)
    }

    init(
        offset: Int,
        callSignature: CallSignature?,
        curriedSignature: CallSignature? = nil,
        literalCurriedKind: CurriedLiteralKind? = nil,
        typeQualification: TypeQualification? = nil,
        receiverTypeName: String? = nil,
        receiverOriginOffset: Int? = nil,
        receiverHint: ReceiverHint? = nil,
        isPartialInstanceApp: Bool = false
    ) {
        self.offset = offset
        self.callSignature = callSignature
        self.curriedSignature = curriedSignature
        self.literalCurriedKind = literalCurriedKind
        self.qualification = typeQualification
        self.receiverTypeName = receiverTypeName
        self.receiverOriginOffset = receiverOriginOffset
        self.receiverHint = receiverHint
        self.isPartialInstanceApp = isPartialInstanceApp
    }
}

struct StaticMutationSite: Sendable, Hashable {
    let offset: Int
    let typePrefix: String?
    let memberName: String
    let enclosingType: String?
    let enclosingDeclOffset: Int?
    let isInsideLocalType: Bool
}

public struct FileReferenceFacts: Sendable, Hashable {
    public let mutatedIdentifiers: Set<String>
    public let mutatedQualifiedMembers: Set<String>
    public let referencedMemberNames: Set<String>
    public let referencedPropertyNames: Set<String>
    public let typeQualifiedCalls: Set<String>
    let referencedMemberSites: [String: Set<CallSiteFact>]
    let typeQualifiedCallSites: [String: Set<CallSiteFact>]
    let staticMutationSites: [StaticMutationSite]?

    public init(
        mutatedIdentifiers: Set<String> = [],
        mutatedQualifiedMembers: Set<String> = [],
        referencedMemberNames: Set<String> = [],
        referencedPropertyNames: Set<String> = [],
        typeQualifiedCalls: Set<String> = []
    ) {
        self.mutatedIdentifiers = mutatedIdentifiers
        self.mutatedQualifiedMembers = mutatedQualifiedMembers
        self.referencedMemberNames = referencedMemberNames
        self.referencedPropertyNames = referencedPropertyNames
        self.typeQualifiedCalls = typeQualifiedCalls
        self.referencedMemberSites = [:]
        self.typeQualifiedCallSites = [:]
        self.staticMutationSites = nil
    }

    init(
        mutatedIdentifiers: Set<String> = [],
        mutatedQualifiedMembers: Set<String> = [],
        referencedMemberNames: Set<String> = [],
        referencedPropertyNames: Set<String> = [],
        typeQualifiedCalls: Set<String> = [],
        referencedMemberSites: [String: Set<CallSiteFact>],
        typeQualifiedCallSites: [String: Set<CallSiteFact>],
        staticMutationSites: [StaticMutationSite]? = []
    ) {
        self.mutatedIdentifiers = mutatedIdentifiers
        self.mutatedQualifiedMembers = mutatedQualifiedMembers
        self.referencedMemberNames = referencedMemberNames
        self.referencedPropertyNames = referencedPropertyNames
        self.typeQualifiedCalls = typeQualifiedCalls
        self.referencedMemberSites = referencedMemberSites
        self.typeQualifiedCallSites = typeQualifiedCallSites
        self.staticMutationSites = staticMutationSites
    }
}

public struct FileFacts: Sendable, Hashable {
    public let path: String
    public let module: String
    public let typeFragments: [TypeFragment]
    public let freeFunctions: [FunctionFacts]
    public let globals: [GlobalVarFacts]
    public let mutatedIdentifiers: Set<String>
    public let mutatedQualifiedMembers: Set<String>
    public let referencedMemberNames: Set<String>
    public let referencedPropertyNames: Set<String>
    public let typeQualifiedCalls: Set<String>
    let referencedMemberSites: [String: Set<CallSiteFact>]
    let typeQualifiedCallSites: [String: Set<CallSiteFact>]
    let staticMutationSites: [StaticMutationSite]?
    public let typeAliasTargets: [String: String]
    public let privateTypeAliasTargets: [String: String]

    public init(
        path: String,
        module: String,
        typeFragments: [TypeFragment] = [],
        freeFunctions: [FunctionFacts] = [],
        globals: [GlobalVarFacts] = [],
        references: FileReferenceFacts = FileReferenceFacts(),
        typeAliasTargets: [String: String] = [:],
        privateTypeAliasTargets: [String: String] = [:]
    ) {
        self.path = path
        self.module = module
        self.typeFragments = typeFragments
        self.freeFunctions = freeFunctions
        self.globals = globals
        self.mutatedIdentifiers = references.mutatedIdentifiers
        self.mutatedQualifiedMembers = references.mutatedQualifiedMembers
        self.referencedMemberNames = references.referencedMemberNames
        self.referencedPropertyNames = references.referencedPropertyNames
        self.typeQualifiedCalls = references.typeQualifiedCalls
        self.referencedMemberSites = references.referencedMemberSites
        self.typeQualifiedCallSites = references.typeQualifiedCallSites
        self.staticMutationSites = references.staticMutationSites
        self.typeAliasTargets = typeAliasTargets
        self.privateTypeAliasTargets = privateTypeAliasTargets
    }
}

public struct ProjectFacts: Sendable {
    public let files: [FileFacts]
    public let types: [TypeFacts]
    public let allFunctions: [FunctionFacts]
    public let mutatedGlobalsByModule: [String: Set<String>]
    public let mutatedStaticMembersByModule: [String: Set<String>]
    public let protocolMethodsByProtocol: [ProtocolKey: Set<String>]
    public let referencedMembersByFile: [String: Set<String>]
    public let referencedPropertiesByFile: [String: Set<String>]

    public init(
        files: [FileFacts],
        types: [TypeFacts],
        allFunctions: [FunctionFacts],
        mutatedGlobalsByModule: [String: Set<String>],
        mutatedStaticMembersByModule: [String: Set<String>],
        protocolMethodsByProtocol: [ProtocolKey: Set<String>],
        referencedMembersByFile: [String: Set<String>],
        referencedPropertiesByFile: [String: Set<String>] = [:]
    ) {
        self.files = files
        self.types = types
        self.allFunctions = allFunctions
        self.mutatedGlobalsByModule = mutatedGlobalsByModule
        self.mutatedStaticMembersByModule = mutatedStaticMembersByModule
        self.protocolMethodsByProtocol = protocolMethodsByProtocol
        self.referencedMembersByFile = referencedMembersByFile
        self.referencedPropertiesByFile = referencedPropertiesByFile
    }
}
