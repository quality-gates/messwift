# messwift

Catch structural maintainability problems in Swift before they calcify: oversized functions and types, tangled dependencies, weak cohesion, dead private code, and deeply nested control flow.

`messwift` is a local CLI modeled on [messgo](https://github.com/quality-gates/messgo) and PHPMD. It parses Swift with `swift-syntax` (`SwiftParser`), never builds or runs your project, and needs no target dependencies installed. Swift 6.0+.

## Quick start

```console
swift build -c release
.build/release/messwift Sources text swift --ignore-tests
```

That scans `Sources` with the recommended low-noise policy and prints findings on stdout. Exit `0` is clean, `2` means findings, `1` means the tool failed, and `3` means a source file failed to parse.

Common next steps:

```console
messwift Sources text design,unusedcode,codesize --ignore-tests
messwift Sources text swift,opinionated --ignore-tests
messwift Sources sarif swift --ignore-tests --reportfile reports/messwift.sarif
messwift Sources github swift --ignore-tests
```

Full command syntax, options, and discovery rules live in [docs/usage.md](docs/usage.md). What each ruleset and rule checks lives in [docs/rules.md](docs/rules.md).

## Install

Build from a local checkout:

```console
swift build -c release
cp .build/release/messwift /usr/local/bin/messwift
messwift --version
```

Run with Docker:

```console
docker build -t messwift .
docker run --rm -v "$PWD":/code messwift /code/Sources text swift --ignore-tests
```

## Tune the gate

Start with `swift`. Add `opinionated` when you want the stricter checks the recommended set leaves out (`ExitExpression`, `CountInLoopExpression`, `GlobalVariable`, and `UnusedFormalParameter`). Pass `design,unusedcode,codesize` to run every built-in rule at its default threshold. Point at a custom XML ruleset when thresholds or membership need to live in the repo:

```xml
<ruleset name="team policy">
  <exclude-pattern>**/Generated/**</exclude-pattern>
  <rule ref="swift">
    <exclude name="DevelopmentCodeFragment" />
  </rule>
  <rule ref="CyclomaticComplexity">
    <priority>2</priority>
    <properties>
      <property name="reportLevel" value="12" />
    </properties>
  </rule>
</ruleset>
```

```console
messwift Sources text path/to/team-policy.xml --ignore-tests
```

Existing PHPMD ruleset references carry over. `rulesets/codesize.xml` and `rulesets/design.xml/CouplingBetweenObjects` resolve to the built-in sets unless a real file exists at that path.

## Suppress one intentional exception

`messwift` has no per-line disable comment yet. Drop a rule for the whole run with `--disable`, skip paths with `--exclude`, or encode the exception in a team ruleset:

```xml
<rule ref="swift">
  <exclude name="RuleName" />
</rule>
```

`--strict` is reserved for when source suppressions land. Today it does not change the report.

## Drop it into CI

```yaml
# GitHub Actions
- uses: actions/checkout@v4
- run: swift build -c release
- run: .build/release/messwift Sources github swift --ignore-tests
```

```yaml
# GitLab Code Quality
script: messwift Sources gitlab swift --reportfile gl-code-quality-report.json
artifacts:
  reports:
    codequality: gl-code-quality-report.json
```

This repository self-checks its own `Sources/` directory with `design,unusedcode,codesize` at default thresholds and no grandfathering. A finding fails the job with exit code `2`.

## Maintainers

Command reference: [docs/usage.md](docs/usage.md).
Rulesets and thresholds: [docs/rules.md](docs/rules.md).
Coding standards: [CODING_STANDARDS.md](CODING_STANDARDS.md).
Domain vocabulary: [GLOSSARY.md](GLOSSARY.md).

Development checks:

```console
swift test
swift build -c release
.build/release/messwift Sources text design,unusedcode,codesize --ignore-tests
```
