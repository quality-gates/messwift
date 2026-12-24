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
