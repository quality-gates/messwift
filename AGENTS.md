# messwift

A PHPMD-style mess detector for Swift source code, modeled on `quality-gates/messgo`. Parses Swift with `swift-syntax` (`SwiftParser`) and applies rules faithful to Swift semantics without building or running the target project.

## Definition of Ready

Before starting work in this repo:

1. Activate git hooks: `git config core.hooksPath githooks`

## Build and test

```console
swift build
swift test
```

Release build and strict self-analysis:

```console
swift build -c release
.build/release/messwift Sources text design,unusedcode,codesize --ignore-tests
```

## Key modules

| Directory | Responsibility |
| :--- | :--- |
| `Sources/messwift/` | Thin executable entrypoint (`main.swift`) |
| `Sources/MesswiftCore/Model/` | Immutable `Sendable` fact types (`SourceSpan`, `ControlNode`, `Facts`) |
| `Sources/MesswiftCore/Extraction/` | Only module that imports `SwiftSyntax` / `SwiftParser`; extracts facts and merges extensions |
| `Sources/MesswiftCore/Metrics/` | Pure complexity folds (`CyclomaticMetrics`, `NPathMetrics`, `NestingMetrics`, `CognitiveMetrics`) and LCOM4 (`CohesionMetrics`) |
| `Sources/MesswiftCore/Rules/` | Rule contracts, `RuleCatalog`, and `codesize`, `design`, and `unusedcode` implementations |
| `Sources/MesswiftCore/Engine/` | `Analyzer` pipeline and deterministic violation sorting |
| `Sources/MesswiftCore/Rulesets/` | Cross-platform `XMLTreeParser` (`FoundationXML` on Linux) and PHPMD `RulesetLoader` |
| `Sources/MesswiftCore/Reporting/` | All nine report renderers (`text`, `xml`, `json`, `html`, `ansi`, `github`, `gitlab`, `checkstyle`, `sarif`) |
| `Sources/MesswiftCore/Discovery/` | Recursive `SourceFinder` and `GlobMatcher` |
| `Sources/MesswiftCore/CLI/` | `ArgumentParser` and `CommandLineTool` |

## Self-analysis gate

All production Swift code under `Sources/` must pass every default threshold of `design`, `unusedcode`, and `codesize` with zero grandfathering, zero disables, and zero exclusions:

```console
.build/release/messwift Sources text design,unusedcode,codesize --ignore-tests
```

Exit codes match PHPMD and `messgo`: `0` clean, `1` error, `2` violations found, `3` processing error.

## Conventions

- Keep all `SwiftSyntax` and `SwiftParser` imports confined to `Sources/MesswiftCore/Extraction/`.
- Keep `Sources/MesswiftCore/` free of `print()`, `exit()`, and mutable globals. Write CLI output via `FileHandle.standardOutput` / `FileHandle.standardError` or injectable buffers.
- Keep macOS and Linux parity: guard `FoundationXML` imports with `#if canImport(FoundationXML)` and avoid Darwin-only frameworks.
- Keep comments minimal and ASD-STE100 compliant: explain non-obvious constraints only.
- Git worktrees live in `.worktrees/` (gitignored).

## Agent skills

### Issue tracker

Track issues and specs in [GitHub Issues](https://github.com/quality-gates/messwift/issues). See [`docs/agents/issue-tracker.md`](docs/agents/issue-tracker.md).

### Triage labels

Use the default triage labels in [`docs/agents/triage-labels.md`](docs/agents/triage-labels.md).

### Domain docs

Use the single-context layout with `GLOSSARY.md` at the root and decisions in `docs/adr/`. See [`docs/agents/domain.md`](docs/agents/domain.md).
