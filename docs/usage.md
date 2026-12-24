# Usage

Command shape:

```console
messwift <paths> <format> <ruleset[,ruleset...]> [options]
```

- **paths**: comma-separated files or directories. Directories are walked recursively. `.git/`, `.build/`, `.swiftpm/`, `DerivedData/`, `node_modules/`, `vendor/`, `Pods/`, `Carthage/`, and `.worktrees/` are skipped automatically. Missing explicit paths fail with exit code `1`.
- **format**: `text`, `xml`, `json`, `html`, `ansi`, `github`, `gitlab`, `checkstyle`, or `sarif`.
- **ruleset**: one or more built-in names (`codesize`, `design`, `unusedcode`, `swift`, `opinionated`) or paths to PHPMD-format ruleset XML. Canonical paths like `rulesets/codesize.xml` resolve to built-ins unless a real file exists at that path. Unknown properties emit a warning to stderr.

`text` format prints one finding per line as `file:line  Rule  message` with column alignment. Parse errors print as `file\t-\tmessage`.

## Examples

```console
messwift Sources text codesize
messwift Sources json design,unusedcode,codesize --ignore-tests
messwift Sources/App.swift xml codesize,design --minimumpriority 2
messwift Sources text codesize,design --only CyclomaticComplexity,GlobalVariable
messwift Sources text swift --disable DevelopmentCodeFragment
messwift Sources sarif swift --ignore-tests --reportfile reports/messwift.sarif
```

`--only` (alias `--enable`) and `--disable` filter by rule name within the loaded rulesets. `--only` keeps the listed rules, and `--disable` drops them. Combine both to whitelist and then subtract.

## Options

| Option | Effect |
| :--- | :--- |
| `--minimumpriority <n>` | Only run rules with priority <= n (1 is highest priority). Alias: `--minimum-priority`. |
| `--maximumpriority <n>` | Only run rules with priority >= n. Alias: `--maximum-priority`. |
| `--reportfile <file>` | Write the report to a file instead of stdout, creating parent directories if needed. Alias: `--report-file`. |
| `--suffixes <list>` | File extensions to scan (default: `swift`). |
| `--exclude <list>` | Path substrings to exclude. Leading `./` prefixes are cleaned from both candidate paths and patterns. |
| `--enable`, `--only <list>` | Run only these rules (comma-separated names) from the loaded rulesets. |
| `--disable <list>` | Skip these rules (comma-separated names). |
| `--ignore-tests` | Skip `*Tests.swift`, `*Test.swift`, and files under `Tests/` directories. |
| `--strict` | Reserved for future source suppressions. |
| `--color` | Colorize `text` output using ANSI codes. |
| `--verbose`, `-v` | Emit verbose diagnostics (for example, skipped unimplemented rule classes in custom XML). |
| `--ignore-errors-on-exit` | Exit `0` (or `2` if violations exist) even when parse errors occur. |
| `--ignore-violations-on-exit` | Exit `0` even when violations are found. |
| `--version` | Print the `messwift` version and exit `0`. |
| `--help`, `-h`, `help` | Show usage text and exit `0`. |

Flags that take values accept both `--flag value` and `--flag=value`.

## Exit codes

| Code | Meaning |
| :--: | :--- |
| **0** | Clean (no non-ignored violations or parse errors) |
| **1** | Error (bad arguments, unknown format or ruleset, unreadable path, invalid XML) |
| **2** | Violations found |
| **3** | Processing error (malformed or unreadable Swift file). Takes precedence over `2`. |

## Reports

All nine formats match the `quality-gates/mess*` family:

- `text`: column-aligned plain text.
- `ansi`: column-aligned text with yellow rule names and red descriptions.
- `xml`: PMD-compatible `<pmd>` XML.
- `json`: PHPMD-compatible JSON grouped by file.
- `html`: standalone HTML tables grouped by file.
- `github`: GitHub Actions `::warning` and `::error` workflow commands.
- `gitlab`: GitLab Code Quality JSON array with deterministic fingerprints.
- `checkstyle`: Checkstyle XML.
- `sarif`: SARIF 2.1.0 JSON for GitHub Code Scanning and IDE integrations.
