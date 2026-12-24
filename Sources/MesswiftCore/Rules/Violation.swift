public struct ViolationLocation: Sendable, Hashable {
    public let file: String
    public let beginLine: Int
    public let endLine: Int
    public let packageName: String

    public init(file: String, beginLine: Int, endLine: Int, packageName: String) {
        self.file = file
        self.beginLine = beginLine
        self.endLine = endLine
        self.packageName = packageName
    }
}

public struct ViolationSymbol: Sendable, Hashable {
    public let typeName: String
    public let methodName: String
    public let functionName: String

    public static let empty = ViolationSymbol(typeName: "", methodName: "", functionName: "")

    public init(typeName: String = "", methodName: String = "", functionName: String = "") {
        self.typeName = typeName
        self.methodName = methodName
        self.functionName = functionName
    }
}

public struct Violation: Sendable, Hashable {
    public let rule: String
    public let ruleSet: String
    public let priority: Int
    public let file: String
    public let beginLine: Int
    public let endLine: Int
    public let description: String
    public let externalInfoURL: String
    public let packageName: String
    public let typeName: String
    public let methodName: String
    public let functionName: String

    public init(
        rule: String,
        ruleSet: String,
        priority: Int,
        description: String,
        externalInfoURL: String,
        location: ViolationLocation,
        symbol: ViolationSymbol = .empty
    ) {
        self.rule = rule
        self.ruleSet = ruleSet
        self.priority = priority
        self.file = location.file
        self.beginLine = location.beginLine
        self.endLine = location.endLine
        self.description = description
        self.externalInfoURL = externalInfoURL
        self.packageName = location.packageName
        self.typeName = symbol.typeName
        self.methodName = symbol.methodName
        self.functionName = symbol.functionName
    }
}
