import SwiftSyntax

enum ConditionLowerer {
    static func lowerConditions(
        _ conditions: ConditionElementListSyntax,
        lowerBlock: (CodeBlockItemListSyntax) -> ControlNode
    ) -> ConditionFacts {
        var ops: [LogicalOp] = []
        var closures: [ControlNode] = []

        for (index, element) in conditions.enumerated() {
            if index > 0 {
                ops.append(.and)
            }
            if let expr = expression(from: element) {
                collect(from: Syntax(expr), lowerBlock: lowerBlock, ops: &ops, closures: &closures)
            }
        }
        return ConditionFacts(logicalOps: ops, nestedClosures: closures)
    }

    static func lowerExpr(
        _ expr: ExprSyntax,
        lowerBlock: (CodeBlockItemListSyntax) -> ControlNode
    ) -> ConditionFacts {
        var ops: [LogicalOp] = []
        var closures: [ControlNode] = []
        collect(from: Syntax(expr), lowerBlock: lowerBlock, ops: &ops, closures: &closures)
        return ConditionFacts(logicalOps: ops, nestedClosures: closures)
    }

    static func lowerSlice(
        _ elements: [ExprSyntax],
        lowerBlock: (CodeBlockItemListSyntax) -> ControlNode
    ) -> ConditionFacts {
        var ops: [LogicalOp] = []
        var closures: [ControlNode] = []
        for element in elements {
            collect(from: Syntax(element), lowerBlock: lowerBlock, ops: &ops, closures: &closures)
        }
        return ConditionFacts(logicalOps: ops, nestedClosures: closures)
    }

    static func findLoopCountHits(
        in node: Syntax,
        loopKind: String,
        converter: SourceLocationConverter
    ) -> [LoopCountHit] {
        var hits: [LoopCountHit] = []
        scanLoopCounts(in: node, loopKind: loopKind, converter: converter, into: &hits)
        return hits
    }

    private static func expression(from element: ConditionElementSyntax) -> ExprSyntax? {
        switch element.condition {
        case .expression(let expr):
            expr
        case .optionalBinding(let binding):
            binding.initializer?.value
        case .matchingPattern(let matching):
            matching.initializer.value
        case .availability:
            nil
        }
    }

    private static func collect(
        from node: Syntax,
        lowerBlock: (CodeBlockItemListSyntax) -> ControlNode,
        ops: inout [LogicalOp],
        closures: inout [ControlNode]
    ) {
        if let closure = node.as(ClosureExprSyntax.self) {
            closures.append(lowerBlock(closure.statements))
            return
        }
        if let binary = node.as(BinaryOperatorExprSyntax.self) {
            appendLogicalOp(binary.operator.text, into: &ops)
            return
        }
        if let infix = node.as(InfixOperatorExprSyntax.self) {
            collect(from: Syntax(infix.leftOperand), lowerBlock: lowerBlock, ops: &ops, closures: &closures)
            appendLogicalOp(infix.operator.trimmedDescription, into: &ops)
            collect(from: Syntax(infix.rightOperand), lowerBlock: lowerBlock, ops: &ops, closures: &closures)
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            collect(from: child, lowerBlock: lowerBlock, ops: &ops, closures: &closures)
        }
    }

    private static func appendLogicalOp(_ text: String, into ops: inout [LogicalOp]) {
        if text == "&&" {
            ops.append(.and)
        } else if text == "||" {
            ops.append(.or)
        }
    }

    private static func scanLoopCounts(
        in node: Syntax,
        loopKind: String,
        converter: SourceLocationConverter,
        into hits: inout [LoopCountHit]
    ) {
        if node.is(ClosureExprSyntax.self) {
            return
        }
        if let call = node.as(FunctionCallExprSyntax.self) {
            scanCallLoopCount(call, loopKind: loopKind, converter: converter, into: &hits)
            return
        }
        if let member = node.as(MemberAccessExprSyntax.self),
           SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text) == "count" {
            let line = SyntaxHelpers.line(of: member.declName, converter: converter)
            hits.append(LoopCountHit(name: member.trimmedDescription, loopKind: loopKind, line: line))
            if let base = member.base {
                scanLoopCounts(in: Syntax(base), loopKind: loopKind, converter: converter, into: &hits)
            }
            return
        }
        for child in node.children(viewMode: .sourceAccurate) {
            scanLoopCounts(in: child, loopKind: loopKind, converter: converter, into: &hits)
        }
    }

    private static func scanCallLoopCount(
        _ call: FunctionCallExprSyntax,
        loopKind: String,
        converter: SourceLocationConverter,
        into hits: inout [LoopCountHit]
    ) {
        let called = ExprUnwrapper.unwrapParentheses(call.calledExpression)
        let hitName = countCallName(called)
        if let hitName {
            let line = SyntaxHelpers.line(of: called, converter: converter)
            hits.append(LoopCountHit(name: hitName, loopKind: loopKind, line: line))
            if let member = called.as(MemberAccessExprSyntax.self), let base = member.base {
                scanLoopCounts(in: Syntax(base), loopKind: loopKind, converter: converter, into: &hits)
            }
        } else {
            scanLoopCounts(in: Syntax(called), loopKind: loopKind, converter: converter, into: &hits)
        }
        for arg in call.arguments {
            scanLoopCounts(in: Syntax(arg.expression), loopKind: loopKind, converter: converter, into: &hits)
        }
    }

    private static func countCallName(_ called: ExprSyntax) -> String? {
        if let ref = called.as(DeclReferenceExprSyntax.self),
           SyntaxHelpers.normalizedIdentifier(ref.baseName.text) == "count" {
            return "count"
        }
        if let member = called.as(MemberAccessExprSyntax.self),
           SyntaxHelpers.normalizedIdentifier(member.declName.baseName.text) == "count" {
            return member.trimmedDescription
        }
        return nil
    }
}
