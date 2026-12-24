# Glossary

`messwift` is a Swift-native mess detector in the PHPMD and `messgo` lineage. It parses Swift source with `swift-syntax`, applies structural maintainability rules without compiling the target project, and emits CI-ready reports.

## Terms

**Mess sign**:
A structural maintainability problem detectable from syntax alone, such as oversized functions or types, high cyclomatic or cognitive complexity, tangled coupling, weak cohesion, mutable global state, or dead private code.
_Avoid_: compiler error, type bug (those belong to `swiftc`).

**Nominal type**:
A Swift `class`, `struct`, `enum`, or `actor` declaration, combined with any same-module `extension` fragments that extend it.

**Type fragment**:
One source declaration block for a nominal type, protocol, or extension extracted from a single file before cross-file merging.

**Control node**:
An element of the normalized control-flow intermediate representation (`ControlNode`) produced from Swift syntax so Cyclomatic, NPath, Cognitive, and NestingDepth metrics share one lowering pass.

**Self-analysis gate**:
Running `messwift` on its own `Sources/` directory with `design,unusedcode,codesize` at default thresholds and zero grandfathering.

**Git hooks**:
Committed shell scripts in `githooks/`, activated per clone via `git config core.hooksPath githooks`.
_Avoid_: calling them "pre-commit" as a tool name; "pre-commit" names only the git hook stage.
