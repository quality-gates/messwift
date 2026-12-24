public enum BranchKind: Sendable, Hashable {
    case ifBranch
    case elseIfBranch
    case guardBranch
    case ternary
}

public enum LoopKind: Sendable, Hashable {
    case forIn
    case whileLoop
    case repeatWhile
}

public enum LogicalOp: Sendable, Hashable {
    case and
    case or
}

public struct ConditionFacts: Sendable, Hashable {
    public let logicalOps: [LogicalOp]
    public let nestedClosures: [ControlNode]

    public static let empty = ConditionFacts(logicalOps: [], nestedClosures: [])

    public init(logicalOps: [LogicalOp] = [], nestedClosures: [ControlNode] = []) {
        self.logicalOps = logicalOps
        self.nestedClosures = nestedClosures
    }
}

public struct CatchFacts: Sendable, Hashable {
    public let line: Int
    public let isEmpty: Bool
    public let body: ControlNode

    public init(line: Int, isEmpty: Bool, body: ControlNode) {
        self.line = line
        self.isEmpty = isEmpty
        self.body = body
    }
}

public struct SwitchCaseFacts: Sendable, Hashable {
    public let isDefault: Bool
    public let itemCount: Int
    public let condition: ConditionFacts
    public let body: ControlNode

    public init(isDefault: Bool, itemCount: Int, condition: ConditionFacts, body: ControlNode) {
        self.isDefault = isDefault
        self.itemCount = itemCount
        self.condition = condition
        self.body = body
    }
}

public indirect enum ControlNode: Sendable, Hashable {
    case sequence([ControlNode])
    case branch(kind: BranchKind, condition: ConditionFacts, thenBody: ControlNode, elseBody: ControlNode?)
    case loop(kind: LoopKind, condition: ConditionFacts, body: ControlNode)
    case switchChoice(subject: ConditionFacts, cases: [SwitchCaseFacts])
    case doCatch(body: ControlNode, catches: [CatchFacts])
    case closure(ControlNode)
    case expression(ConditionFacts)
    case labeledJump
    case directRecursion
    case empty
}
