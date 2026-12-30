# Changelog

All notable changes to this project will be documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.0.0/), and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- Swift 6.0+ CLI and `MesswiftCore` library powered by `swift-syntax` (`SwiftParser` and `SwiftParserDiagnostics`).
- Immutable `Sendable` fact model, normalized `ControlNode` IR, and cross-file extension merging (`TypeMerger`).
- Complete `codesize` ruleset (13 rules): `CyclomaticComplexity`, `NPathComplexity`, `ExcessiveMethodLength`, `ExcessiveClassLength`, `ExcessiveParameterList`, `ExcessivePublicCount`, `TooManyFields`, `TooManyMethods`, `TooManyPublicMethods`, `ExcessiveClassComplexity`, `NestingDepth`, `CognitiveComplexity`, and `ExcessiveReturnCount`.
- Complete `design` ruleset (8 rules): `ExitExpression`, `GotoStatement` (compatibility no-op), `CountInLoopExpression`, `DevelopmentCodeFragment`, `EmptyCatchBlock`, `CouplingBetweenObjects`, mutation-aware `GlobalVariable`, and LCOM4 `LackOfCohesionOfMethods`.
- Complete `unusedcode` ruleset (4 rules): `UnusedPrivateField`, `UnusedLocalVariable`, `UnusedPrivateMethod`, and `UnusedFormalParameter`.
- Built-in `swift` (recommended low-noise default) and `opinionated` rulesets plus custom PHPMD XML ruleset loading with `<rule ref>`, `<exclude>`, `<exclude-pattern>`, `<priority>`, `<properties>`, cycle detection, and override conflict checks.
- All nine `quality-gates/mess*` report formats: `text`, `xml`, `json`, `html`, `ansi`, `github`, `gitlab`, `checkstyle`, and `sarif`.
- Strict self-analysis CI gate enforcing `design,unusedcode,codesize` default thresholds across `Sources/` with zero grandfathering.

### Changed
- `messwift` is faster: it parses and extracts files on several threads and repeats less work. Report content and order do not change.

### Fixed
- `UnusedPrivateField` and `UnusedPrivateMethod` count access through other instances of the same type, including inferred locals, nested extensions, and `self` rebound with backticks ([#1](https://github.com/quality-gates/messwift/issues/1)).
- Parenthesized calls and member accesses resolve like plain ones across all rules ([#2](https://github.com/quality-gates/messwift/issues/2)).
- `DevelopmentCodeFragment` and `ExitExpression` ignore declarations that shadow `print`, `exit`, and similar functions ([#3](https://github.com/quality-gates/messwift/issues/3)).
- `UnusedPrivateField` counts `$name` and `_name` reads of wrapped properties ([#4](https://github.com/quality-gates/messwift/issues/4)).
- Nested functions and local types are analyzed as their own callables and types ([#5](https://github.com/quality-gates/messwift/issues/5)).
- Backtick-escaped identifiers match their plain spelling ([#6](https://github.com/quality-gates/messwift/issues/6)).
- `CouplingBetweenObjects` counts enum associated value types ([#7](https://github.com/quality-gates/messwift/issues/7)).
- `UnusedLocalVariable` follows `case` bindings through `fallthrough` ([#8](https://github.com/quality-gates/messwift/issues/8)).
- Rulesets keep the `<exclude-pattern>` entries of the rulesets they reference ([#9](https://github.com/quality-gates/messwift/issues/9)).
- `UnusedPrivateMethod` reports methods that only call themselves ([#10](https://github.com/quality-gates/messwift/issues/10)).
