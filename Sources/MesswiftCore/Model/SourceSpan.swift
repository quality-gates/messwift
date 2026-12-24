public struct SourceSpan: Sendable, Hashable {
    public let file: String
    public let beginLine: Int
    public let endLine: Int
    public let effectiveLines: Int

    public var physicalLines: Int {
        max(1, endLine - beginLine + 1)
    }

    public init(file: String, beginLine: Int, endLine: Int, effectiveLines: Int) {
        self.file = file
        self.beginLine = beginLine
        self.endLine = endLine
        self.effectiveLines = effectiveLines
    }
}

public enum AccessLevel: String, Sendable, Hashable {
    case open
    case `public`
    case package
    case `internal`
    case `fileprivate`
    case `private`

    public var isPublicSurface: Bool {
        self == .open || self == .public
    }

    public var isPrivateSurface: Bool {
        self == .private || self == .fileprivate
    }
}

public enum TypeKind: String, Sendable, Hashable {
    case classDecl = "class"
    case structDecl = "struct"
    case enumDecl = "enum"
    case actorDecl = "actor"
    case protocolDecl = "protocol"
}

public enum CallableKind: String, Sendable, Hashable {
    case function
    case method
    case initializer
    case deinitializer
    case subscriptDecl
    case accessor
}

public struct ProcessingError: Error, Sendable, Hashable {
    public let file: String
    public let message: String

    public init(file: String, message: String) {
        self.file = file
        self.message = message
    }
}
