import SwiftSyntax

struct LoweringContext {
    let functionName: String?
    let runs: PostfixRuns
    let converter: PhysicalLines
}

struct ControlFlowResult {
    let node: ControlNode
    let emptyCatchLines: [Int]
    let loopCountHits: [LoopCountHit]
}

struct LoweringAccumulator {
    var emptyCatchLines: [Int] = []
    var loopCountHits: [LoopCountHit] = []
}

enum ControlFlowLowerer {
    static func lower(block: CodeBlockSyntax, context: LoweringContext) -> ControlFlowResult {
        lower(statements: block.statements, context: context)
    }

    static func lower(statements: CodeBlockItemListSyntax, context: LoweringContext) -> ControlFlowResult {
        var accumulator = LoweringAccumulator()
        let node = lowerStatements(statements, context: context, accumulator: &accumulator)
        return ControlFlowResult(
            node: node,
            emptyCatchLines: accumulator.emptyCatchLines,
            loopCountHits: accumulator.loopCountHits
        )
    }

    static func lowerStatements(
        _ statements: CodeBlockItemListSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        var nodes: [ControlNode] = []
        for item in statements {
            let lowered = lowerItem(item, context: context, accumulator: &accumulator)
            if lowered != .empty {
                nodes.append(lowered)
            }
        }
        return collapse(nodes)
    }

    static func collapse(_ nodes: [ControlNode]) -> ControlNode {
        let filtered = nodes.filter { $0 != .empty }
        if filtered.isEmpty {
            return .empty
        }
        if filtered.count == 1 {
            return filtered[0]
        }
        return .sequence(filtered)
    }

    private static func lowerItem(
        _ item: CodeBlockItemSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        switch item.item {
        case .stmt(let stmt):
            lowerStmt(stmt, context: context, accumulator: &accumulator)
        case .expr(let expr):
            ExprControlLowerer.lowerExpr(expr, context: context, accumulator: &accumulator)
        case .decl(let decl):
            lowerDecl(decl, context: context, accumulator: &accumulator)
        }
    }

    private static func lowerDecl(
        _ decl: DeclSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        if let ifConfig = decl.as(IfConfigDeclSyntax.self) {
            var nodes: [ControlNode] = []
            for clause in ifConfig.clauses {
                if case .statements(let stmts) = clause.elements {
                    nodes.append(lowerStatements(stmts, context: context, accumulator: &accumulator))
                }
            }
            return collapse(nodes)
        }
        guard let variable = decl.as(VariableDeclSyntax.self) else { return .empty }
        var nodes: [ControlNode] = []
        for binding in variable.bindings {
            if let initExpr = binding.initializer?.value {
                nodes.append(ExprControlLowerer.lowerExpr(initExpr, context: context, accumulator: &accumulator))
            }
        }
        return collapse(nodes)
    }

    private static func lowerStmt(
        _ stmt: StmtSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        if let labeled = stmt.as(LabeledStmtSyntax.self) {
            return lowerStmt(labeled.statement, context: context, accumulator: &accumulator)
        }
        if let exprStmt = stmt.as(ExpressionStmtSyntax.self) {
            return ExprControlLowerer.lowerExpr(exprStmt.expression, context: context, accumulator: &accumulator)
        }
        if let ret = stmt.as(ReturnStmtSyntax.self) {
            guard let expr = ret.expression else { return .empty }
            return ExprControlLowerer.lowerExpr(expr, context: context, accumulator: &accumulator)
        }
        if let thrown = stmt.as(ThrowStmtSyntax.self) {
            return ExprControlLowerer.lowerExpr(thrown.expression, context: context, accumulator: &accumulator)
        }
        return lowerControlStmt(stmt, context: context, accumulator: &accumulator)
    }

    private static func lowerControlStmt(
        _ stmt: StmtSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        if let guardStmt = stmt.as(GuardStmtSyntax.self) {
            let condition = ConditionLowerer.lowerConditions(guardStmt.conditions) { stmts in
                lowerStatements(stmts, context: context, accumulator: &accumulator)
            }
            let body = lowerStatements(guardStmt.body.statements, context: context, accumulator: &accumulator)
            return .branch(kind: .guardBranch, condition: condition, thenBody: body, elseBody: nil)
        }
        if let doStmt = stmt.as(DoStmtSyntax.self) {
            return lowerDoStmt(doStmt, context: context, accumulator: &accumulator)
        }
        if let deferStmt = stmt.as(DeferStmtSyntax.self) {
            return lowerStatements(deferStmt.body.statements, context: context, accumulator: &accumulator)
        }
        return lowerLoopOrJumpStmt(stmt, context: context, accumulator: &accumulator)
    }

    private static func lowerLoopOrJumpStmt(
        _ stmt: StmtSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        if let forStmt = stmt.as(ForStmtSyntax.self) {
            return LoopControlLowerer.lowerFor(forStmt, context: context, accumulator: &accumulator)
        }
        if let whileStmt = stmt.as(WhileStmtSyntax.self) {
            return LoopControlLowerer.lowerWhile(whileStmt, context: context, accumulator: &accumulator)
        }
        if let repeatStmt = stmt.as(RepeatStmtSyntax.self) {
            return LoopControlLowerer.lowerRepeat(repeatStmt, context: context, accumulator: &accumulator)
        }
        return lowerJumpStmt(stmt)
    }

    private static func lowerJumpStmt(_ stmt: StmtSyntax) -> ControlNode {
        if let brk = stmt.as(BreakStmtSyntax.self), brk.label != nil {
            return .labeledJump
        }
        if let cont = stmt.as(ContinueStmtSyntax.self), cont.label != nil {
            return .labeledJump
        }
        return .empty
    }

    private static func lowerDoStmt(
        _ doStmt: DoStmtSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let body = lowerStatements(doStmt.body.statements, context: context, accumulator: &accumulator)
        let catches: [CatchFacts] = doStmt.catchClauses.map { clause in
            let line = SyntaxHelpers.line(of: clause, converter: context.converter)
            let isEmpty = clause.body.statements.isEmpty
            if isEmpty {
                accumulator.emptyCatchLines.append(line)
            }
            let catchBody = lowerStatements(clause.body.statements, context: context, accumulator: &accumulator)
            return CatchFacts(line: line, isEmpty: isEmpty, body: catchBody)
        }
        return .doCatch(body: body, catches: catches)
    }
}

enum LoopControlLowerer {
    static func lowerFor(
        _ forStmt: ForStmtSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let seqNode = ExprControlLowerer.lowerExpr(forStmt.sequence, context: context, accumulator: &accumulator)
        let condition: ConditionFacts
        if let whereExpr = forStmt.whereClause?.condition {
            condition = ConditionLowerer.lowerExpr(whereExpr) { stmts in
                ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
            }
        } else {
            condition = .empty
        }
        let body = ControlFlowLowerer.lowerStatements(forStmt.body.statements, context: context, accumulator: &accumulator)
        let loopNode = ControlNode.loop(kind: .forIn, condition: condition, body: body)
        return ControlFlowLowerer.collapse([seqNode, loopNode])
    }

    static func lowerWhile(
        _ whileStmt: WhileStmtSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let hits = ConditionLowerer.findLoopCountHits(
            in: Syntax(whileStmt.conditions),
            loopKind: "while",
            converter: context.converter
        )
        accumulator.loopCountHits.append(contentsOf: hits)
        let condition = ConditionLowerer.lowerConditions(whileStmt.conditions) { stmts in
            ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
        }
        let body = ControlFlowLowerer.lowerStatements(whileStmt.body.statements, context: context, accumulator: &accumulator)
        return .loop(kind: .whileLoop, condition: condition, body: body)
    }

    static func lowerRepeat(
        _ repeatStmt: RepeatStmtSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let hits = ConditionLowerer.findLoopCountHits(
            in: Syntax(repeatStmt.condition),
            loopKind: "repeat-while",
            converter: context.converter
        )
        accumulator.loopCountHits.append(contentsOf: hits)
        let condition = ConditionLowerer.lowerExpr(repeatStmt.condition) { stmts in
            ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
        }
        let body = ControlFlowLowerer.lowerStatements(repeatStmt.body.statements, context: context, accumulator: &accumulator)
        return .loop(kind: .repeatWhile, condition: condition, body: body)
    }
}

enum BranchControlLowerer {
    static func lowerIf(
        _ ifExpr: IfExprSyntax,
        kind: BranchKind,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let condition = ConditionLowerer.lowerConditions(ifExpr.conditions) { stmts in
            ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
        }
        let thenBody = ControlFlowLowerer.lowerStatements(ifExpr.body.statements, context: context, accumulator: &accumulator)
        let elseBody = lowerElseBody(ifExpr.elseBody, context: context, accumulator: &accumulator)
        return .branch(kind: kind, condition: condition, thenBody: thenBody, elseBody: elseBody)
    }

    static func lowerSwitch(
        _ switchExpr: SwitchExprSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let subject = ConditionLowerer.lowerExpr(switchExpr.subject) { stmts in
            ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
        }
        var cases: [SwitchCaseFacts] = []
        collectSwitchCases(switchExpr.cases, context: context, accumulator: &accumulator, into: &cases)
        return .switchChoice(subject: subject, cases: cases)
    }

    private static func collectSwitchCases(
        _ caseList: SwitchCaseListSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator,
        into cases: inout [SwitchCaseFacts]
    ) {
        for element in caseList {
            switch element {
            case .switchCase(let switchCase):
                cases.append(lowerSwitchCase(switchCase, context: context, accumulator: &accumulator))
            case .ifConfigDecl(let ifConfig):
                for clause in ifConfig.clauses {
                    if case .switchCases(let nested) = clause.elements {
                        collectSwitchCases(nested, context: context, accumulator: &accumulator, into: &cases)
                    }
                }
            }
        }
    }

    private static func lowerElseBody(
        _ elseBody: IfExprSyntax.ElseBody?,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode? {
        guard let elseBody else { return nil }
        switch elseBody {
        case .codeBlock(let block):
            return ControlFlowLowerer.lowerStatements(block.statements, context: context, accumulator: &accumulator)
        case .ifExpr(let elseIf):
            return lowerIf(elseIf, kind: .elseIfBranch, context: context, accumulator: &accumulator)
        }
    }

    private static func lowerSwitchCase(
        _ switchCase: SwitchCaseSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> SwitchCaseFacts {
        let body = ControlFlowLowerer.lowerStatements(switchCase.statements, context: context, accumulator: &accumulator)
        switch switchCase.label {
        case .default:
            return SwitchCaseFacts(isDefault: true, itemCount: 0, condition: .empty, body: body)
        case .case(let label):
            var ops: [LogicalOp] = []
            var closures: [ControlNode] = []
            for item in label.caseItems {
                if let whereExpr = item.whereClause?.condition {
                    ops.append(.and)
                    let facts = ConditionLowerer.lowerExpr(whereExpr) { stmts in
                        ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
                    }
                    ops.append(contentsOf: facts.logicalOps)
                    closures.append(contentsOf: facts.nestedClosures)
                }
            }
            return SwitchCaseFacts(
                isDefault: false,
                itemCount: label.caseItems.count,
                condition: ConditionFacts(logicalOps: ops, nestedClosures: closures),
                body: body
            )
        }
    }
}

enum ExprControlLowerer {
    static func lowerExpr(
        _ expr: ExprSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        if let run = context.runs[expr.id] {
            return lowerRun(run, context: context, accumulator: &accumulator)
        }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            guard let base = member.base else { return .empty }
            return lowerExpr(base, context: context, accumulator: &accumulator)
        }
        if let ifExpr = expr.as(IfExprSyntax.self) {
            return BranchControlLowerer.lowerIf(ifExpr, kind: .ifBranch, context: context, accumulator: &accumulator)
        }
        if let switchExpr = expr.as(SwitchExprSyntax.self) {
            return BranchControlLowerer.lowerSwitch(switchExpr, context: context, accumulator: &accumulator)
        }
        if let ternary = expr.as(TernaryExprSyntax.self) {
            return lowerTernary(ternary, context: context, accumulator: &accumulator)
        }
        if let sequence = expr.as(SequenceExprSyntax.self) {
            return lowerSequence(Array(sequence.elements), context: context, accumulator: &accumulator)
        }
        return lowerLeafExpr(expr, context: context, accumulator: &accumulator)
    }

    private static func lowerRun(
        _ run: PostfixRun,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        guard case .chain(let chain) = run else { return .empty }
        var node = lowerExpr(chain.base, context: context, accumulator: &accumulator)
        for call in chain.operands.reversed() {
            node = lowerOperands(call, callee: node, context: context, accumulator: &accumulator)
        }
        return node
    }

    private static func lowerLeafExpr(
        _ expr: ExprSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        if let closure = expr.as(ClosureExprSyntax.self) {
            let body = ControlFlowLowerer.lowerStatements(closure.statements, context: context, accumulator: &accumulator)
            return .closure(body)
        }
        if let infix = expr.as(InfixOperatorExprSyntax.self) {
            return lowerInfix(infix, context: context, accumulator: &accumulator)
        }
        if let call = expr.as(FunctionCallExprSyntax.self) {
            return lowerCall(call, context: context, accumulator: &accumulator)
        }
        return lowerChildren(Syntax(expr), context: context, accumulator: &accumulator)
    }

    private static func lowerTernary(
        _ ternary: TernaryExprSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let condition = ConditionLowerer.lowerExpr(ternary.condition) { stmts in
            ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
        }
        let thenBody = lowerExpr(ternary.thenExpression, context: context, accumulator: &accumulator)
        let elseBody = lowerExpr(ternary.elseExpression, context: context, accumulator: &accumulator)
        return .branch(kind: .ternary, condition: condition, thenBody: thenBody, elseBody: elseBody)
    }

    private static func lowerSequence(
        _ elements: [ExprSyntax],
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        if let qIndex = elements.firstIndex(where: { $0.is(UnresolvedTernaryExprSyntax.self) }),
           let unresolved = elements[qIndex].as(UnresolvedTernaryExprSyntax.self) {
            let condSlice = Array(elements[..<qIndex])
            let elseSlice = Array(elements[(qIndex + 1)...])
            let condition = ConditionLowerer.lowerSlice(condSlice) { stmts in
                ControlFlowLowerer.lowerStatements(stmts, context: context, accumulator: &accumulator)
            }
            let thenBody = lowerExpr(unresolved.thenExpression, context: context, accumulator: &accumulator)
            let elseBody = lowerSequence(elseSlice, context: context, accumulator: &accumulator)
            return .branch(kind: .ternary, condition: condition, thenBody: thenBody, elseBody: elseBody)
        }
        return lowerNonTernarySequence(elements, context: context, accumulator: &accumulator)
    }

    private static func lowerNonTernarySequence(
        _ elements: [ExprSyntax],
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        var nodes: [ControlNode] = []
        var ops: [LogicalOp] = []
        for element in elements {
            if let binary = element.as(BinaryOperatorExprSyntax.self) {
                if binary.operator.text == "&&" {
                    ops.append(.and)
                } else if binary.operator.text == "||" {
                    ops.append(.or)
                }
            } else {
                nodes.append(lowerExpr(element, context: context, accumulator: &accumulator))
            }
        }
        if !ops.isEmpty {
            nodes.insert(.expression(ConditionFacts(logicalOps: ops)), at: 0)
        }
        return ControlFlowLowerer.collapse(nodes)
    }

    private static func lowerInfix(
        _ infix: InfixOperatorExprSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        var nodes: [ControlNode] = []
        let opText = infix.operator.trimmedDescription
        if opText == "&&" {
            nodes.append(.expression(ConditionFacts(logicalOps: [.and])))
        } else if opText == "||" {
            nodes.append(.expression(ConditionFacts(logicalOps: [.or])))
        }
        nodes.append(lowerExpr(infix.leftOperand, context: context, accumulator: &accumulator))
        nodes.append(lowerExpr(infix.rightOperand, context: context, accumulator: &accumulator))
        return ControlFlowLowerer.collapse(nodes)
    }

    private static func lowerCall(
        _ call: FunctionCallExprSyntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        let target = call.calledExpression
        let callee: ControlNode = isDirectRecursion(target, functionName: context.functionName)
            ? .directRecursion
            : lowerExpr(target, context: context, accumulator: &accumulator)
        guard call.hasOperands else { return callee }
        return lowerOperands(call, callee: callee, context: context, accumulator: &accumulator)
    }

    private static func lowerOperands(
        _ call: FunctionCallExprSyntax,
        callee: ControlNode,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        var nodes = [callee]
        for arg in call.arguments {
            nodes.append(lowerExpr(arg.expression, context: context, accumulator: &accumulator))
        }
        if let trailing = call.trailingClosure {
            let body = ControlFlowLowerer.lowerStatements(trailing.statements, context: context, accumulator: &accumulator)
            nodes.append(.closure(body))
        }
        for extra in call.additionalTrailingClosures {
            let body = ControlFlowLowerer.lowerStatements(extra.closure.statements, context: context, accumulator: &accumulator)
            nodes.append(.closure(body))
        }
        return ControlFlowLowerer.collapse(nodes)
    }

    private static func isDirectRecursion(_ called: ExprSyntax, functionName: String?) -> Bool {
        guard let functionName, !functionName.isEmpty else { return false }
        let unwrapped = ExprUnwrapper.unwrapParentheses(called)
        if let ref = unwrapped.as(DeclReferenceExprSyntax.self) {
            return SyntaxHelpers.normalizedIdentifier(ref.baseName.text) == functionName
        }
        if let member = unwrapped.as(MemberAccessExprSyntax.self),
           let rawBase = member.base,
           let base = ExprUnwrapper.unwrapParentheses(rawBase).as(DeclReferenceExprSyntax.self),
           base.baseName.text == "self" {
            return SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text) == functionName
        }
        return false
    }

    private static func lowerChildren(
        _ node: Syntax,
        context: LoweringContext,
        accumulator: inout LoweringAccumulator
    ) -> ControlNode {
        var nodes: [ControlNode] = []
        for child in node.children(viewMode: .sourceAccurate) where child.kind != .token {
            if let expr = child.as(ExprSyntax.self) {
                nodes.append(lowerExpr(expr, context: context, accumulator: &accumulator))
            } else {
                nodes.append(lowerChildren(child, context: context, accumulator: &accumulator))
            }
        }
        return ControlFlowLowerer.collapse(nodes)
    }
}
