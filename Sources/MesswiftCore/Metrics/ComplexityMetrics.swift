public enum CyclomaticMetrics {
    public static func complexity(of node: ControlNode) -> Int {
        1 + decisionPoints(in: node)
    }

    private static func decisionPoints(in node: ControlNode) -> Int {
        switch node {
        case .sequence(let nodes):
            return nodes.reduce(0) { $0 + decisionPoints(in: $1) }
        case .branch(_, let condition, let thenBody, let elseBody):
            return 1
                + conditionPoints(condition)
                + decisionPoints(in: thenBody)
                + (elseBody.map(decisionPoints(in:)) ?? 0)
        case .loop(_, let condition, let body):
            return 1 + conditionPoints(condition) + decisionPoints(in: body)
        case .switchChoice(let subject, let cases):
            return switchPoints(subject: subject, cases: cases)
        case .doCatch(let body, let catches):
            return decisionPoints(in: body) + catches.reduce(0) { $0 + 1 + decisionPoints(in: $1.body) }
        case .closure(let body):
            return decisionPoints(in: body)
        case .expression(let condition):
            return conditionPoints(condition)
        default:
            return 0
        }
    }

    private static func switchPoints(subject: ConditionFacts, cases: [SwitchCaseFacts]) -> Int {
        let caseTotal = cases.reduce(0) { total, choice in
            let labelWeight = choice.isDefault ? 0 : 1
            return total + labelWeight + conditionPoints(choice.condition) + decisionPoints(in: choice.body)
        }
        return conditionPoints(subject) + caseTotal
    }

    private static func conditionPoints(_ condition: ConditionFacts) -> Int {
        condition.logicalOps.count + condition.nestedClosures.reduce(0) { $0 + decisionPoints(in: $1) }
    }
}

public enum NPathMetrics {
    public static func complexity(of node: ControlNode) -> Int {
        switch node {
        case .sequence(let nodes):
            return nodes.reduce(1) { saturatingMultiply($0, complexity(of: $1)) }
        case .branch(_, let condition, let thenBody, let elseBody):
            return branchPaths(condition: condition, thenBody: thenBody, elseBody: elseBody)
        case .loop(_, let condition, let body):
            let inner = saturatingAdd(saturatingAdd(1, condition.logicalOps.count), complexity(of: body))
            return saturatingMultiply(inner, closureFactor(condition))
        case .switchChoice(let subject, let cases):
            return switchPaths(subject: subject, cases: cases)
        case .doCatch(let body, let catches):
            return catches.reduce(complexity(of: body)) { saturatingAdd($0, complexity(of: $1.body)) }
        case .closure(let body):
            return complexity(of: body)
        case .expression(let condition):
            return saturatingMultiply(max(1, condition.logicalOps.count), closureFactor(condition))
        default:
            return 1
        }
    }

    private static func branchPaths(
        condition: ConditionFacts,
        thenBody: ControlNode,
        elseBody: ControlNode?
    ) -> Int {
        let elsePaths = elseBody.map(complexity(of:)) ?? 1
        let thenPaths = complexity(of: thenBody)
        let combined = saturatingAdd(saturatingAdd(elsePaths, thenPaths), condition.logicalOps.count)
        return saturatingMultiply(combined, closureFactor(condition))
    }

    private static func switchPaths(subject: ConditionFacts, cases: [SwitchCaseFacts]) -> Int {
        var total = subject.logicalOps.count
        for choice in cases {
            let bodyPaths = complexity(of: choice.body)
            let extraItems = max(0, choice.itemCount - 1)
            let caseBase = saturatingAdd(saturatingAdd(bodyPaths, extraItems), choice.condition.logicalOps.count)
            let casePaths = saturatingMultiply(caseBase, closureFactor(choice.condition))
            total = saturatingAdd(total, casePaths)
        }
        return saturatingMultiply(max(1, total), closureFactor(subject))
    }

    private static func closureFactor(_ condition: ConditionFacts) -> Int {
        condition.nestedClosures.reduce(1) { saturatingMultiply($0, complexity(of: $1)) }
    }

    private static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        guard lhs >= 0, rhs >= 0 else { return Int.max }
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : sum
    }

    private static func saturatingMultiply(_ lhs: Int, _ rhs: Int) -> Int {
        guard lhs >= 0, rhs >= 0 else { return Int.max }
        if lhs == 0 || rhs == 0 {
            return 0
        }
        let (product, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? Int.max : product
    }
}

public enum NestingMetrics {
    public static func depth(of node: ControlNode) -> Int {
        maxDepth(of: node, currentDepth: 0)
    }

    private static func maxDepth(of node: ControlNode, currentDepth: Int) -> Int {
        switch node {
        case .sequence(let nodes):
            return nodes.reduce(currentDepth) { max($0, maxDepth(of: $1, currentDepth: currentDepth)) }
        case .branch(_, let condition, let thenBody, let elseBody):
            return branchDepth(condition: condition, thenBody: thenBody, elseBody: elseBody, currentDepth: currentDepth)
        case .loop(_, let condition, let body):
            let condDepth = closureDepth(condition, currentDepth: currentDepth)
            return max(condDepth, maxDepth(of: body, currentDepth: currentDepth + 1))
        case .switchChoice(let subject, let cases):
            return switchDepth(subject: subject, cases: cases, currentDepth: currentDepth)
        case .doCatch(let body, let catches):
            return doCatchDepth(body: body, catches: catches, currentDepth: currentDepth)
        case .closure(let body):
            return maxDepth(of: body, currentDepth: currentDepth)
        case .expression(let condition):
            return closureDepth(condition, currentDepth: currentDepth)
        default:
            return currentDepth
        }
    }

    private static func branchDepth(
        condition: ConditionFacts,
        thenBody: ControlNode,
        elseBody: ControlNode?,
        currentDepth: Int
    ) -> Int {
        let condDepth = closureDepth(condition, currentDepth: currentDepth)
        let thenDepth = maxDepth(of: thenBody, currentDepth: currentDepth + 1)
        let elseDepth = elseBranchDepth(elseBody, currentDepth: currentDepth)
        return max(condDepth, thenDepth, elseDepth)
    }

    private static func elseBranchDepth(_ elseBody: ControlNode?, currentDepth: Int) -> Int {
        guard let elseBody else { return currentDepth }
        if case .branch(kind: .elseIfBranch, _, _, _) = elseBody {
            return maxDepth(of: elseBody, currentDepth: currentDepth)
        }
        return maxDepth(of: elseBody, currentDepth: currentDepth + 1)
    }

    private static func switchDepth(
        subject: ConditionFacts,
        cases: [SwitchCaseFacts],
        currentDepth: Int
    ) -> Int {
        let subjectDepth = closureDepth(subject, currentDepth: currentDepth)
        let innerDepth = currentDepth + 1
        let casesDepth = cases.reduce(innerDepth) { deepest, choice in
            let condDepth = closureDepth(choice.condition, currentDepth: innerDepth)
            let bodyDepth = maxDepth(of: choice.body, currentDepth: innerDepth)
            return max(deepest, condDepth, bodyDepth)
        }
        return max(subjectDepth, casesDepth)
    }

    private static func doCatchDepth(
        body: ControlNode,
        catches: [CatchFacts],
        currentDepth: Int
    ) -> Int {
        let innerDepth = currentDepth + 1
        let bodyDepth = maxDepth(of: body, currentDepth: innerDepth)
        return catches.reduce(bodyDepth) { deepest, clause in
            max(deepest, maxDepth(of: clause.body, currentDepth: innerDepth))
        }
    }

    private static func closureDepth(_ condition: ConditionFacts, currentDepth: Int) -> Int {
        condition.nestedClosures.reduce(currentDepth) { deepest, closure in
            max(deepest, maxDepth(of: closure, currentDepth: currentDepth))
        }
    }
}

public enum CognitiveMetrics {
    public static func complexity(of node: ControlNode) -> Int {
        score(node, nesting: 0)
    }

    private static func score(_ node: ControlNode, nesting: Int) -> Int {
        switch node {
        case .sequence(let nodes):
            return nodes.reduce(0) { $0 + score($1, nesting: nesting) }
        case .branch(let kind, let condition, let thenBody, let elseBody):
            return branchScore(kind: kind, condition: condition, thenBody: thenBody, elseBody: elseBody, nesting: nesting)
        case .loop(_, let condition, let body):
            return nesting + 1 + conditionScore(condition, nesting: nesting) + score(body, nesting: nesting + 1)
        case .switchChoice(let subject, let cases):
            return switchScore(subject: subject, cases: cases, nesting: nesting)
        case .doCatch(let body, let catches):
            return doCatchScore(body: body, catches: catches, nesting: nesting)
        case .closure(let body):
            return score(body, nesting: nesting + 1)
        case .expression(let condition):
            return conditionScore(condition, nesting: nesting)
        default:
            return leafScore(node)
        }
    }

    private static func leafScore(_ node: ControlNode) -> Int {
        switch node {
        case .labeledJump:
            return 1
        case .directRecursion:
            return 1
        default:
            return 0
        }
    }

    private static func branchScore(
        kind: BranchKind,
        condition: ConditionFacts,
        thenBody: ControlNode,
        elseBody: ControlNode?,
        nesting: Int
    ) -> Int {
        let structural = kind == .elseIfBranch ? 1 : (nesting + 1)
        let condCost = conditionScore(condition, nesting: nesting)
        let thenCost = score(thenBody, nesting: nesting + 1)
        let elseCost = elseScore(kind: kind, elseBody: elseBody, nesting: nesting)
        return structural + condCost + thenCost + elseCost
    }

    private static func elseScore(kind: BranchKind, elseBody: ControlNode?, nesting: Int) -> Int {
        guard let elseBody else { return 0 }
        if kind == .ternary {
            return score(elseBody, nesting: nesting + 1)
        }
        if case .branch(kind: .elseIfBranch, _, _, _) = elseBody {
            return score(elseBody, nesting: nesting)
        }
        return 1 + score(elseBody, nesting: nesting + 1)
    }

    private static func switchScore(
        subject: ConditionFacts,
        cases: [SwitchCaseFacts],
        nesting: Int
    ) -> Int {
        let innerNesting = nesting + 1
        let casesTotal = cases.reduce(0) { total, choice in
            total + conditionScore(choice.condition, nesting: innerNesting) + score(choice.body, nesting: innerNesting)
        }
        return nesting + 1 + conditionScore(subject, nesting: nesting) + casesTotal
    }

    private static func doCatchScore(
        body: ControlNode,
        catches: [CatchFacts],
        nesting: Int
    ) -> Int {
        let bodyScore = score(body, nesting: nesting)
        return catches.reduce(bodyScore) { total, clause in
            total + (nesting + 1) + score(clause.body, nesting: nesting + 1)
        }
    }

    private static func conditionScore(_ condition: ConditionFacts, nesting: Int) -> Int {
        let opRuns = logicalOpRuns(condition.logicalOps)
        let nestedCost = condition.nestedClosures.reduce(0) { $0 + score($1, nesting: nesting + 1) }
        return opRuns + nestedCost
    }

    private static func logicalOpRuns(_ ops: [LogicalOp]) -> Int {
        var count = 0
        var previous: LogicalOp?
        for op in ops {
            if op != previous {
                count += 1
                previous = op
            }
        }
        return count
    }
}
