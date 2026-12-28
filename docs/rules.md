# Rules and rulesets

Pass rulesets by name (comma-separated) or pass a path to a PHPMD-format ruleset XML file.

## Built-in rulesets

| Ruleset | Membership | Purpose |
| :--- | :--- | :--- |
| `swift` | `codesize`, `design` (excluding `ExitExpression`, `CountInLoopExpression`, `GlobalVariable`), and `unusedcode` (excluding `UnusedFormalParameter`). | Recommended low-noise default. |
| `codesize` | `CyclomaticComplexity`, `NPathComplexity`, `ExcessiveMethodLength`, `ExcessiveClassLength`, `ExcessiveParameterList`, `ExcessivePublicCount`, `TooManyFields`, `TooManyMethods`, `TooManyPublicMethods`, `ExcessiveClassComplexity`, `NestingDepth`, `CognitiveComplexity`, `ExcessiveReturnCount`. | Complexity, length, nesting, parameter count, return arity, and type size rules. |
| `design` | `ExitExpression`, `GotoStatement`, `CountInLoopExpression`, `DevelopmentCodeFragment`, `EmptyCatchBlock`, `CouplingBetweenObjects`, `GlobalVariable`, `LackOfCohesionOfMethods`. | Cohesion, coupling, mutable globals, empty catch blocks, debug calls, loop counts, and exit calls. |
| `unusedcode` | `UnusedPrivateField`, `UnusedLocalVariable`, `UnusedPrivateMethod`, `UnusedFormalParameter`. | Dead private stored properties, private methods, local variables, and formal parameters. |
| `opinionated` | `ExitExpression`, `CountInLoopExpression`, `GlobalVariable`, `UnusedFormalParameter`. | Opt-in stricter band containing the rules omitted from `swift`. |

## Code Size rules (`codesize`)

All `codesize` rules default to priority `3`.

| Rule | Property | Default | Trigger | Scope |
| :--- | :--- | :---: | :---: | :--- |
| `CyclomaticComplexity` | `reportLevel`, `showMethodsComplexity`, `showClassesComplexity` | `10`, `true`, `true` | `>=` | Functions, methods, initializers, subscripts, accessors |
| `NPathComplexity` | `minimum` | `200` | `>=` | Functions, methods, initializers, subscripts, accessors |
| `ExcessiveMethodLength` | `minimum`, `ignore-whitespace` | `100`, `false` | `>=` | Functions, methods, initializers, subscripts, accessors |
| `ExcessiveClassLength` | `minimum`, `ignore-whitespace` | `1000`, `false` | `>=` | Nominal types (including merged same-module extensions) |
| `ExcessiveParameterList` | `minimum` | `10` | `>=` | Functions, methods, initializers, subscripts |
| `ExcessivePublicCount` | `minimum` | `45` | `>=` | Nominal types (`open`/`public` fields + methods; skips protocols) |
| `TooManyFields` | `maxfields` | `15` | `>` | Nominal types (stored properties only; computed properties excluded) |
| `TooManyMethods` | `maxmethods`, `maxifacemethods`, `ignorepattern` | `25`, `10`, `(^(set\|get\|is\|has\|with))i` | `>` | Nominal types (`maxmethods`) and protocols (`maxifacemethods`) |
| `TooManyPublicMethods` | `maxmethods`, `ignorepattern` | `10`, `(^(set\|get\|is\|has\|with))i` | `>` | Nominal types (`open`/`public` methods; skips protocols) |
| `ExcessiveClassComplexity` | `maximum` | `50` | `>=` | Nominal types (Weighted Method Count: sum of method CCNs; skips protocols) |
| `NestingDepth` | `maxdepth` | `5` | `>` | Functions, methods, initializers, subscripts, accessors (`else if` chains do not add depth) |
| `CognitiveComplexity` | `reportLevel` | `20` | `>=` | Functions, methods, initializers, subscripts, accessors (SonarSource algorithm) |
| `ExcessiveReturnCount` | `maxresults` | `3` | `>` | Functions and methods returning tuples with more than `maxresults` elements. Parentheses and optional wrappers do not change the tuple count. The syntax check treats unqualified `Optional` as `Swift.Optional`, even if a custom type has that name. |

`CyclomaticComplexity` accepts `showClassesComplexity` for PHPMD compatibility (mirroring `messgo`). Per-type aggregate complexity is reported by `ExcessiveClassComplexity`.

## Design rules (`design`)

| Rule | Priority | Property | Default | Trigger / Semantics |
| :--- | :---: | :--- | :---: | :--- |
| `ExitExpression` | `1` | — | — | Flags `exit`, `_exit`, `abort` (and `Darwin`/`Glibc`/`Foundation`/`UCrt` qualified forms) inside functions and methods. Top-level `main.swift` startup code is exempt. |
| `GotoStatement` | `1` | — | — | Quiet no-op compatibility rule (Swift has no `goto`). |
| `CountInLoopExpression` | `2` | — | — | Flags `.count` or `count(...)` inside `while` and `repeat-while` loop conditions. `for-in` loops evaluate their sequence once and stay silent. |
| `DevelopmentCodeFragment` | `2` | `unwanted-functions`, `ignore-namespaces` | `print,debugPrint,dump,NSLog`, `false` | Flags debug calls inside callables, including `Swift.` and `Foundation.` qualified calls. |
| `EmptyCatchBlock` | `2` | — | — | Flags `catch` clauses with zero statements, including comment-only catch bodies. |
| `CouplingBetweenObjects` | `2` | `maximum` | `13` (`>=`) | Counts distinct non-builtin external types referenced in property types, enum associated value payloads, method signatures, inheritance clauses, and generic arguments. Excludes Swift standard library primitives, core protocols, generic type parameters, and self-references. |
| `GlobalVariable` | `2` | `report-immutable` | `false` | Mutation-aware across the module. Flags top-level `var` and `static var` declarations mutated anywhere in the module. Mutation tracking covers syntax-level assignments, compound assignments, and `inout` (`&x`) expressions, without type-inferred mutating method calls such as `.append()`. `let` and `static let` never fire. Set `report-immutable=true` to flag unmutated `var` declarations as well. |
| `LackOfCohesionOfMethods` | `2` | `maximum` | `1` (`>`) | Computes LCOM4 connected components across instance methods linked by shared stored properties or intra-type calls. Excludes `init`, `deinit`, `static` methods, pure stateless helpers, and trivial single-field accessors (while counting calls to trivial accessors as uses of their wrapped field). |

## Unused Code rules (`unusedcode`)

All `unusedcode` rules default to priority `3`.

| Rule | Property | Default | Semantics |
| :--- | :--- | :---: | :--- |
| `UnusedPrivateField` | — | — | Flags `private` and `fileprivate` stored properties that are never read (pure `=` writes in `init` or setters do not count as reads). Exempts types conforming to synthesized `Codable`, `Decodable`, `Encodable`, `Equatable`, or `Hashable`. Custom attributes (excluding known built-in Swift attributes) treat `$name` and `_name` reads as uses. External attribute declarations are not resolved across modules, so custom non-wrapper attributes such as `@MyActor` or `@MyMacro` share this syntactic check. |
| `UnusedLocalVariable` | `exceptions`, `allow-unused-foreach-variables` | `""`, `false` | Flags unread local bindings (`let`, `var`, `if let`, `guard let`, `while let`, `for`, `case let`, `catch let`) with lexical shadowing and closure capture tracking. Unescaped `_` wildcards are ignored; backtick-escaped identifiers such as `` `_` `` are normalized and tracked. |
| `UnusedPrivateMethod` | — | — | Flags `private` and `fileprivate` methods never called or referenced outside their own body across the type, same-file extensions, property initializers, type-qualified calls, or same-module protocol witnesses. Self-only recursion does not count as a use. |
| `UnusedFormalParameter` | — | — | Flags unread parameters in functions, methods, and initializers. Exempts `_` internal names, `inout` writes, `override` methods, and bodyless protocol requirements. |

## Extension merging

For private fields and methods, reads and calls on other instances count inside the type and its same-file extensions, including extensions of nested types. A unique non-generic free function in the same file can supply the receiver type through its explicit return type. If the receiver type cannot be determined (for example, the result of an overloaded factory), the analyzer counts the access as a possible use. This can hide an unused member when another type has a member with the same name.

`messwift` merges extensions within the same inferred module onto their nominal type declaration before computing whole-type metrics (`ExcessiveClassLength`, `TooManyMethods`, `TooManyPublicMethods`, `ExcessivePublicCount`, `ExcessiveClassComplexity`, `CouplingBetweenObjects`, `LackOfCohesionOfMethods`, `UnusedPrivateField`, and `UnusedPrivateMethod`). Splitting a large type across extensions does not hide its size or complexity. `private` and `fileprivate` nominal types stay scoped to their file.

## Custom XML rulesets

Custom rulesets support `<ruleset>`, `<exclude-pattern>`, `<rule ref="...">`, `<exclude name="..."/>`, `<priority>`, `<properties><property name="..." value="..."/></properties>` (and child `<value>` elements), and direct `<rule name="..." class="..." message="...">` definitions. Explicit single-rule overrides take precedence over inherited rules regardless of order, conflicting explicit overrides are rejected, and cyclic XML references fail cleanly.
