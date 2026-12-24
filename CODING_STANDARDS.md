# Coding standards

## Tests

- Prefer behavior and integration tests over unit tests tied to internal helpers.
- Exercise the real `Analyzer`, `RulesetLoader`, `ReportRenderer`, `CommandLineTool`, and compiled `messwift` binary against concrete Swift fixtures.
- Do not mock code owned by this repository.
- Every rule test checks below, at, and above its threshold boundary as well as key Swift edge cases.

## Comments and documentation

- Use ASD-STE100 Simplified Technical English in docs and comments.
- Ground terms in `GLOSSARY.md`. Do not invent synonyms for glossary terms.
- Do not write comments that restate what the code already shows.
- Avoid brittle claims (hardcoded counts that drift, temporary paths, machine-local paths) in documentation.

## Swift

- Target Swift 6.0+ with strict concurrency (`Sendable` value types by default).
- Parse Swift exclusively with `swift-syntax` inside `Sources/MesswiftCore/Extraction/`. Do not leak `SwiftSyntax` types into `Model/`, `Metrics/`, `Rules/`, `Rulesets/`, `Reporting/`, or `CLI/`.
- Preserve cross-platform macOS and Linux support (`#if canImport(FoundationXML)` for `XMLParser`, no Darwin-only frameworks).
- Keep the PHPMD and `messgo` CLI contract intact: `<paths> <format> <ruleset[,...]> [options]` and exit codes `0` clean, `1` error, `2` violations, `3` processing error.
- Keep `Sources/` clean under `.build/release/messwift Sources text design,unusedcode,codesize --ignore-tests` with zero grandfathering. Never weaken a rule or cheat a metric with denser syntax or hidden branching.
- Local quality hooks live in `githooks/` and are activated with `git config core.hooksPath githooks`.
