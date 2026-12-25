import Foundation
import MesswiftCore
import Testing

private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("messwift-ruleset-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func writeXML(_ xml: String, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(xml.utf8).write(to: url)
}

@Test func loadsAllBuiltinRulesetsAndCanonicalForms() throws {
    let codesize = try RulesetLoader.load(spec: "codesize")
    let design = try RulesetLoader.load(spec: "design")
    let unused = try RulesetLoader.load(spec: "unusedcode")
    let swift = try RulesetLoader.load(spec: "swift")
    let opinionated = try RulesetLoader.load(spec: "opinionated")

    #expect(codesize.rules.count == 13)
    #expect(design.rules.count == 8)
    #expect(unused.rules.count == 4)
    #expect(swift.rules.count == 21)
    #expect(opinionated.rules.count == 4)

    let canonical = try RulesetLoader.load(spec: "rulesets/codesize.xml")
    #expect(canonical.rules.map(\.descriptor.name) == codesize.rules.map(\.descriptor.name))

    let combined = try RulesetLoader.load(spec: " codesize , , unusedcode , codesize ")
    #expect(combined.rules.count == 17)

    let overlapping = try RulesetLoader.load(spec: "codesize,swift")
    #expect(overlapping.rules.count == 21)
}

@Test func canonicalRulesetPathYieldsToRealFileOnDisk() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let shadowFile = dir.appendingPathComponent("rulesets/codesize.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Shadow CodeSize">
            <rule ref="codesize/CyclomaticComplexity">
                <properties>
                    <property name="reportLevel" value="42"/>
                </properties>
            </rule>
        </ruleset>
        """,
        to: shadowFile
    )

    let parentFile = dir.appendingPathComponent("parent.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Parent">
            <rule ref="rulesets/codesize.xml"/>
        </ruleset>
        """,
        to: parentFile
    )

    let loaded = try RulesetLoader.load(spec: parentFile.path)
    #expect(loaded.rules.count == 1)
    #expect(loaded.rules[0].descriptor.name == "CyclomaticComplexity")
    #expect(loaded.rules[0].properties.int("reportLevel", default: 0) == 42)
}

@Test func resolvesSingleRuleReferencesAndRejectsUnknowns() throws {
    let prefixed = try RulesetLoader.load(spec: "codesize/CyclomaticComplexity")
    #expect(prefixed.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])

    let canonicalSingle = try RulesetLoader.load(spec: "rulesets/codesize.xml/NPathComplexity")
    #expect(canonicalSingle.rules.map(\.descriptor.name) == ["NPathComplexity"])

    let bare = try RulesetLoader.load(spec: "CyclomaticComplexity,ExitExpression")
    #expect(bare.rules.map(\.descriptor.name) == ["CyclomaticComplexity", "ExitExpression"])

    #expect(throws: RulesetError.unknownRule("codesize/NoSuchRule")) {
        try RulesetLoader.load(spec: "codesize/NoSuchRule")
    }
    #expect(throws: RulesetError.unknownRule("swift/ExitExpression")) {
        try RulesetLoader.load(spec: "swift/ExitExpression")
    }
    #expect(throws: RulesetError.unknownRuleset("definitely_missing_ruleset")) {
        try RulesetLoader.load(spec: "definitely_missing_ruleset")
    }
}

@Test func loadsCustomXMLWithExcludesPatternsPrioritiesPropertiesAndRelativeRefs() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let childFile = dir.appendingPathComponent("nested/child.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Child Rules">
            <rule ref="unusedcode/UnusedLocalVariable">
                <properties>
                    <property name="exceptions">
                        <value>ignored,scratch</value>
                    </property>
                </properties>
            </rule>
        </ruleset>
        """,
        to: childFile
    )

    let mainFile = dir.appendingPathComponent("custom.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Custom Suite">
            <exclude-pattern>.*/Generated/.*</exclude-pattern>
            <exclude-pattern>  .*/Tests/.*  </exclude-pattern>
            <rule ref="codesize">
                <exclude name="ExcessiveMethodLength"/>
                <exclude name="TooManyFields"/>
            </rule>
            <rule ref="codesize/CyclomaticComplexity">
                <priority>1</priority>
                <properties>
                    <property name="reportLevel" value="15"/>
                </properties>
            </rule>
            <rule ref="nested/child.xml"/>
        </ruleset>
        """,
        to: mainFile
    )

    let loaded = try RulesetLoader.load(spec: mainFile.path)
    #expect(loaded.excludePatterns == [".*/Generated/.*", ".*/Tests/.*"])

    let names = Set(loaded.rules.map(\.descriptor.name))
    #expect(!names.contains("ExcessiveMethodLength"))
    #expect(!names.contains("TooManyFields"))
    #expect(names.contains("CyclomaticComplexity"))
    #expect(names.contains("UnusedLocalVariable"))
    #expect(loaded.rules.count == 12)

    let cc = try #require(loaded.rules.first { $0.descriptor.name == "CyclomaticComplexity" })
    #expect(cc.priority == 1)
    #expect(cc.properties.int("reportLevel", default: 0) == 15)

    let unusedLocal = try #require(loaded.rules.first { $0.descriptor.name == "UnusedLocalVariable" })
    #expect(unusedLocal.properties.string("exceptions", default: "") == "ignored,scratch")
}

@Test func explicitOverrideWinsRegardlessOfOrderAndConflictsAreRejected() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let overrideBefore = dir.appendingPathComponent("override-before.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Override First">
            <rule ref="codesize/CyclomaticComplexity">
                <priority>1</priority>
                <properties>
                    <property name="reportLevel" value="18"/>
                </properties>
            </rule>
            <rule ref="codesize"/>
        </ruleset>
        """,
        to: overrideBefore
    )

    let loadedBefore = try RulesetLoader.load(spec: overrideBefore.path)
    let ccBefore = try #require(loadedBefore.rules.first { $0.descriptor.name == "CyclomaticComplexity" })
    #expect(ccBefore.priority == 1)
    #expect(ccBefore.properties.int("reportLevel", default: 0) == 18)

    let identicalOverrides = dir.appendingPathComponent("identical.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Identical">
            <rule ref="codesize/CyclomaticComplexity">
                <priority>2</priority>
                <properties><property name="reportLevel" value="14"/></properties>
            </rule>
            <rule ref="codesize/CyclomaticComplexity">
                <priority>2</priority>
                <properties><property name="reportLevel" value="14"/></properties>
            </rule>
        </ruleset>
        """,
        to: identicalOverrides
    )
    let loadedIdentical = try RulesetLoader.load(spec: identicalOverrides.path)
    #expect(loadedIdentical.rules.count == 1)
    #expect(loadedIdentical.rules[0].properties.int("reportLevel", default: 0) == 14)

    let conflicting = dir.appendingPathComponent("conflicting.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Conflicting">
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="12"/></properties>
            </rule>
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="20"/></properties>
            </rule>
        </ruleset>
        """,
        to: conflicting
    )
    #expect(throws: RulesetError.conflictingOverrides(rule: "CyclomaticComplexity")) {
        try RulesetLoader.load(spec: conflicting.path)
    }
}

@Test func detectsCyclesAllowsDiamondsAndRejectsInvalidXMLOrPriority() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let aFile = dir.appendingPathComponent("a.xml")
    let bFile = dir.appendingPathComponent("b.xml")
    try writeXML("<ruleset name=\"A\"><rule ref=\"b.xml\"/></ruleset>", to: aFile)
    try writeXML("<ruleset name=\"B\"><rule ref=\"a.xml\"/></ruleset>", to: bFile)

    var sawCycle = false
    do {
        _ = try RulesetLoader.load(spec: aFile.path)
    } catch let error as RulesetError {
        if case .cyclicReference(let chain) = error {
            sawCycle = chain.count >= 3
        }
    }
    #expect(sawCycle)

    let leaf = dir.appendingPathComponent("leaf.xml")
    let left = dir.appendingPathComponent("left.xml")
    let right = dir.appendingPathComponent("right.xml")
    let diamond = dir.appendingPathComponent("diamond.xml")
    try writeXML("<ruleset name=\"Leaf\"><rule ref=\"codesize/CyclomaticComplexity\"/></ruleset>", to: leaf)
    try writeXML("<ruleset name=\"Left\"><rule ref=\"leaf.xml\"/></ruleset>", to: left)
    try writeXML("<ruleset name=\"Right\"><rule ref=\"leaf.xml\"/></ruleset>", to: right)
    try writeXML("<ruleset name=\"Diamond\"><rule ref=\"left.xml\"/><rule ref=\"right.xml\"/></ruleset>", to: diamond)

    let diamondLoaded = try RulesetLoader.load(spec: diamond.path)
    #expect(diamondLoaded.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])

    let malformed = dir.appendingPathComponent("malformed.xml")
    try writeXML("<ruleset><rule ref=\"codesize\"", to: malformed)
    var sawMalformed = false
    do {
        _ = try RulesetLoader.load(spec: malformed.path)
    } catch let error as RulesetError {
        if case .malformedXML = error {
            sawMalformed = true
        }
    }
    #expect(sawMalformed)

    let badRoot = dir.appendingPathComponent("bad-root.xml")
    try writeXML("<notaruleset/>", to: badRoot)
    #expect(throws: RulesetError.invalidRootElement(source: badRoot.path, actual: "notaruleset")) {
        try RulesetLoader.load(spec: badRoot.path)
    }

    let badPriority = dir.appendingPathComponent("bad-priority.xml")
    try writeXML(
        """
        <ruleset name="Bad">
            <rule ref="codesize/CyclomaticComplexity">
                <priority>9</priority>
            </rule>
        </ruleset>
        """,
        to: badPriority
    )
    #expect(throws: RulesetError.invalidPriority(rule: "codesize/CyclomaticComplexity", value: "9")) {
        try RulesetLoader.load(spec: badPriority.path)
    }
}

@Test func directDefinitionsUnknownPropertiesAndUnimplementedClasses() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let custom = dir.appendingPathComponent("direct.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Direct">
            <rule name="CyclomaticComplexity"
                  class="PHPMD\\Rule\\CyclomaticComplexity"
                  message="Custom CC message {0} {1} {2} {3}">
                <priority>2</priority>
                <properties>
                    <property name="reportLevel" value="11"/>
                    <property name="bogusProp" value="99"/>
                </properties>
            </rule>
            <rule name="FutureRule" class="PHPMD\\Rule\\CleanCode\\NotImplementedYet"/>
        </ruleset>
        """,
        to: custom
    )

    let quiet = try RulesetLoader.load(spec: custom.path)
    #expect(quiet.rules.count == 1)
    #expect(quiet.rules[0].descriptor.messageTemplate == "Custom CC message {0} {1} {2} {3}")
    #expect(quiet.rules[0].priority == 2)
    #expect(quiet.rules[0].properties.int("reportLevel", default: 0) == 11)
    #expect(quiet.warnings == [#"rule CyclomaticComplexity has no property "bogusProp"; ignored"#])

    let verbose = try RulesetLoader.load(spec: custom.path, options: RulesetLoadOptions(verbose: true))
    #expect(verbose.warnings.contains { $0.contains("skipping unimplemented rule FutureRule") })
    #expect(verbose.warnings.contains(#"rule CyclomaticComplexity has no property "bogusProp"; ignored"#))
}

@Test func priorityBoundsAndEnableDisableFilters() throws {
    let onlyHigh = try RulesetLoader.load(
        spec: "design,codesize",
        options: RulesetLoadOptions(minPriority: 1)
    )
    #expect(Set(onlyHigh.rules.map(\.descriptor.name)) == ["ExitExpression", "GotoStatement"])

    let onlyPrio2 = try RulesetLoader.load(
        spec: "design,codesize",
        options: RulesetLoadOptions(minPriority: 2, maxPriority: 2)
    )
    #expect(!onlyPrio2.rules.isEmpty)
    #expect(onlyPrio2.rules.allSatisfy { $0.priority == 2 })

    let filtered = try RulesetLoader.load(
        spec: "codesize",
        options: RulesetLoadOptions(
            enable: ["CyclomaticComplexity", "NPathComplexity"],
            disable: ["NPathComplexity"],
            verbose: true
        )
    )
    #expect(filtered.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])
    #expect(filtered.warnings.isEmpty)

    let disabledSingle = try RulesetLoader.load(
        spec: "codesize/CyclomaticComplexity",
        options: RulesetLoadOptions(
            disable: ["CyclomaticComplexity", "NonExistentFilter"],
            verbose: true
        )
    )
    #expect(disabledSingle.rules.isEmpty)
    #expect(disabledSingle.warnings.contains { $0.contains("no rules selected") })
    #expect(disabledSingle.warnings.contains { $0.contains(#"no rule named "NonExistentFilter""#) })
}

@Test func priorityFilteringRunsAfterMergingXMLOverrides() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let demoted = dir.appendingPathComponent("demoted.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Demote Debug">
            <rule ref="design"/>
            <rule ref="design/DevelopmentCodeFragment">
                <priority>4</priority>
            </rule>
        </ruleset>
        """,
        to: demoted
    )

    let filtered = try RulesetLoader.load(
        spec: demoted.path,
        options: RulesetLoadOptions(minPriority: 2)
    )
    let names = Set(filtered.rules.map(\.descriptor.name))
    #expect(!names.contains("DevelopmentCodeFragment"))
    #expect(names.contains("ExitExpression"))
    #expect(names.contains("CouplingBetweenObjects"))

    let filteredWithEnable = try RulesetLoader.load(
        spec: demoted.path,
        options: RulesetLoadOptions(
            minPriority: 2,
            enable: ["DevelopmentCodeFragment", "GhostRule"],
            verbose: true
        )
    )
    #expect(filteredWithEnable.rules.isEmpty)
    #expect(filteredWithEnable.warnings.contains { $0.contains("no rules selected") })
    #expect(filteredWithEnable.warnings.contains { $0.contains(#"no rule named "GhostRule""#) })
    #expect(!filteredWithEnable.warnings.contains { $0.contains(#"no rule named "DevelopmentCodeFragment""#) })
}

@Test func nestedXMLExclusionsAndOverridesComposeCleanly() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let innerSingles = dir.appendingPathComponent("inner-singles.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Inner Singles">
            <rule ref="codesize/CyclomaticComplexity"/>
            <rule ref="codesize/NPathComplexity"/>
        </ruleset>
        """,
        to: innerSingles
    )

    let outerExcluding = dir.appendingPathComponent("outer-excluding.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Outer Excluding">
            <rule ref="inner-singles.xml">
                <exclude name="CyclomaticComplexity"/>
            </rule>
        </ruleset>
        """,
        to: outerExcluding
    )

    let excludedLoaded = try RulesetLoader.load(spec: outerExcluding.path)
    #expect(excludedLoaded.rules.map(\.descriptor.name) == ["NPathComplexity"])

    let innerWithOverride = dir.appendingPathComponent("inner-override.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Inner Override">
            <rule ref="codesize"/>
            <rule ref="codesize/ExcessiveMethodLength">
                <properties>
                    <property name="minimum" value="15"/>
                </properties>
            </rule>
        </ruleset>
        """,
        to: innerWithOverride
    )

    let outerReplacingOverride = dir.appendingPathComponent("outer-replace.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Outer Replace">
            <rule ref="inner-override.xml"/>
            <rule ref="codesize/ExcessiveMethodLength">
                <properties>
                    <property name="minimum" value="20"/>
                </properties>
            </rule>
        </ruleset>
        """,
        to: outerReplacingOverride
    )

    let replaced = try RulesetLoader.load(spec: outerReplacingOverride.path)
    let replacedMethodLen = try #require(
        replaced.rules.first { $0.descriptor.name == "ExcessiveMethodLength" }
    )
    #expect(replacedMethodLen.properties.int("minimum", default: 0) == 20)

    let outerMergedPriority = dir.appendingPathComponent("outer-merge-priority.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Outer Merge Priority">
            <rule ref="inner-override.xml"/>
            <rule ref="inner-override.xml/ExcessiveMethodLength">
                <priority>2</priority>
            </rule>
        </ruleset>
        """,
        to: outerMergedPriority
    )

    let mergedPriority = try RulesetLoader.load(spec: outerMergedPriority.path)
    let mergedMethodLen = try #require(
        mergedPriority.rules.first { $0.descriptor.name == "ExcessiveMethodLength" }
    )
    #expect(mergedMethodLen.priority == 2)
    #expect(mergedMethodLen.properties.int("minimum", default: 0) == 15)

    let topA = dir.appendingPathComponent("top-a.xml")
    let topB = dir.appendingPathComponent("top-b.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Top A">
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="12"/></properties>
            </rule>
        </ruleset>
        """,
        to: topA
    )
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Top B">
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="20"/></properties>
            </rule>
        </ruleset>
        """,
        to: topB
    )
    #expect(throws: RulesetError.conflictingOverrides(rule: "CyclomaticComplexity")) {
        try RulesetLoader.load(spec: "\(topA.path),\(topB.path)")
    }
}

@Test func scopedRuleSelectionAndExcludesSkipUnrelatedConflictsAndDiamondWarningsStayLinear() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let innerConflict = dir.appendingPathComponent("inner-conflict.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Inner With Conflict">
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="12"/></properties>
            </rule>
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="20"/></properties>
            </rule>
            <rule ref="codesize/NoSuchRule"/>
            <rule ref="codesize/NPathComplexity">
                <properties><property name="minimum" value="50"/></properties>
            </rule>
        </ruleset>
        """,
        to: innerConflict
    )

    let outerSelectSingle = dir.appendingPathComponent("outer-select-single.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Outer Select Single">
            <rule ref="inner-conflict.xml/NPathComplexity"/>
        </ruleset>
        """,
        to: outerSelectSingle
    )

    let selectedViaXML = try RulesetLoader.load(spec: outerSelectSingle.path)
    #expect(selectedViaXML.rules.map(\.descriptor.name) == ["NPathComplexity"])
    #expect(selectedViaXML.rules[0].properties.int("minimum", default: 0) == 50)

    let selectedTopLevel = try RulesetLoader.load(spec: "\(innerConflict.path)/NPathComplexity")
    #expect(selectedTopLevel.rules.map(\.descriptor.name) == ["NPathComplexity"])
    #expect(selectedTopLevel.rules[0].properties.int("minimum", default: 0) == 50)

    let innerConflictOnly = dir.appendingPathComponent("inner-conflict-only.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Inner Conflict Only">
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="12"/></properties>
            </rule>
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="20"/></properties>
            </rule>
            <rule ref="codesize/NPathComplexity"/>
        </ruleset>
        """,
        to: innerConflictOnly
    )

    let outerExcludingConflict = dir.appendingPathComponent("outer-exclude-conflict.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Outer Exclude Conflict">
            <rule ref="inner-conflict-only.xml">
                <exclude name="CyclomaticComplexity"/>
            </rule>
        </ruleset>
        """,
        to: outerExcludingConflict
    )

    let excludedConflict = try RulesetLoader.load(spec: outerExcludingConflict.path)
    #expect(excludedConflict.rules.map(\.descriptor.name) == ["NPathComplexity"])

    let leafWarn = dir.appendingPathComponent("d0.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Leaf Warning">
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="bogusProp" value="1"/></properties>
            </rule>
        </ruleset>
        """,
        to: leafWarn
    )
    for level in 1...20 {
        let prev = "d\(level - 1).xml"
        let current = dir.appendingPathComponent("d\(level).xml")
        try writeXML(
            """
            <?xml version="1.0"?>
            <ruleset name="Diamond \(level)">
                <rule ref="\(prev)"/>
                <rule ref="\(prev)"/>
            </ruleset>
            """,
            to: current
        )
    }
    let diamondTop = dir.appendingPathComponent("d20.xml")
    let loadedDiamond = try RulesetLoader.load(spec: diamondTop.path)
    #expect(loadedDiamond.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])
    #expect(loadedDiamond.warnings == [#"rule CyclomaticComplexity has no property "bogusProp"; ignored"#])
}

@Test func diamondWithDistinctIrrelevantExcludesExpandsLinearly() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let leaf = dir.appendingPathComponent("e0.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Leaf">
            <rule ref="codesize/CyclomaticComplexity"/>
            <rule ref="codesize/NPathComplexity"/>
        </ruleset>
        """,
        to: leaf
    )
    for level in 1...10 {
        let prev = "e\(level - 1).xml"
        let current = dir.appendingPathComponent("e\(level).xml")
        try writeXML(
            """
            <?xml version="1.0"?>
            <ruleset name="Excluded Diamond \(level)">
                <rule ref="\(prev)">
                    <exclude name="Irrelevant\(level)A"/>
                </rule>
                <rule ref="\(prev)">
                    <exclude name="Irrelevant\(level)B"/>
                </rule>
            </ruleset>
            """,
            to: current
        )
    }

    let top = dir.appendingPathComponent("e10.xml")
    let clock = ContinuousClock()
    var loaded = LoadedRuleSet(rules: [])
    let elapsed = try clock.measure {
        loaded = try RulesetLoader.load(spec: top.path)
    }
    #expect(loaded.rules.map(\.descriptor.name) == ["CyclomaticComplexity", "NPathComplexity"])
    #expect(elapsed < .seconds(2))
}

@Test func scopedSingleRuleImportSkipsUnrelatedCyclicAndMalformedSiblingRefs() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let malformed = dir.appendingPathComponent("bad.xml")
    try writeXML("<ruleset><rule ref=\"codesize\"", to: malformed)

    let cycleA = dir.appendingPathComponent("cycle-a.xml")
    let cycleB = dir.appendingPathComponent("cycle-b.xml")
    try writeXML("<ruleset name=\"CycleA\"><rule ref=\"cycle-b.xml\"/></ruleset>", to: cycleA)
    try writeXML("<ruleset name=\"CycleB\"><rule ref=\"cycle-a.xml\"/></ruleset>", to: cycleB)

    let target = dir.appendingPathComponent("b.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Mixed">
            <rule ref="codesize/CyclomaticComplexity">
                <properties><property name="reportLevel" value="14"/></properties>
            </rule>
            <rule ref="bad.xml/NPathComplexity"/>
            <rule ref="cycle-a.xml/ExcessiveMethodLength"/>
            <rule ref="bad.xml">
                <exclude name="CyclomaticComplexity"/>
            </rule>
        </ruleset>
        """,
        to: target
    )

    let loadedDirect = try RulesetLoader.load(spec: "\(target.path)/CyclomaticComplexity")
    #expect(loadedDirect.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])
    #expect(loadedDirect.rules[0].properties.int("reportLevel", default: 0) == 14)

    let wrapper = dir.appendingPathComponent("wrapper.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Wrapper">
            <rule ref="b.xml/CyclomaticComplexity"/>
        </ruleset>
        """,
        to: wrapper
    )
    let loadedViaWrapper = try RulesetLoader.load(spec: wrapper.path)
    #expect(loadedViaWrapper.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])
    #expect(loadedViaWrapper.rules[0].properties.int("reportLevel", default: 0) == 14)
}

@Test func conflictingDiamondWithExcludedLeafConflictAndDistinctIrrelevantExcludesExpandsLinearly() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let leaf = dir.appendingPathComponent("c0.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Conflicting Leaf">
            <rule ref="codesize/CyclomaticComplexity"/>
            <rule ref="codesize/NPathComplexity">
                <properties><property name="minimum" value="50"/></properties>
            </rule>
            <rule ref="codesize/NPathComplexity">
                <properties><property name="minimum" value="100"/></properties>
            </rule>
        </ruleset>
        """,
        to: leaf
    )
    for level in 1...12 {
        let prev = "c\(level - 1).xml"
        let current = dir.appendingPathComponent("c\(level).xml")
        try writeXML(
            """
            <?xml version="1.0"?>
            <ruleset name="Conflicting Diamond \(level)">
                <rule ref="\(prev)">
                    <exclude name="Irrelevant\(level)A"/>
                </rule>
                <rule ref="\(prev)">
                    <exclude name="Irrelevant\(level)B"/>
                </rule>
            </ruleset>
            """,
            to: current
        )
    }

    let top = dir.appendingPathComponent("top.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Top Excluding Conflict">
            <rule ref="c12.xml">
                <exclude name="NPathComplexity"/>
            </rule>
        </ruleset>
        """,
        to: top
    )

    let clock = ContinuousClock()
    var loaded = LoadedRuleSet(rules: [])
    let elapsed = try clock.measure {
        loaded = try RulesetLoader.load(spec: top.path)
    }
    #expect(loaded.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])
    #expect(elapsed < .seconds(2))
}

@Test func diamondImportingSingleRuleWithDistinctRealUnimportedSiblingExcludesExpandsLinearly() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let leaf = dir.appendingPathComponent("s0.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Single Rule Leaf">
            <rule ref="codesize/CyclomaticComplexity"/>
        </ruleset>
        """,
        to: leaf
    )

    let realSiblings = [
        "NPathComplexity",
        "ExcessiveMethodLength",
        "TooManyFields",
        "TooManyMethods",
        "CognitiveComplexity",
        "NestingDepth",
        "ExcessiveClassLength",
        "ExcessiveParameterList",
        "ExcessivePublicCount",
        "TooManyPublicMethods",
        "ExcessiveClassComplexity",
        "ExcessiveReturnCount",
    ]

    for level in 1...10 {
        let prev = "s\(level - 1).xml"
        let current = dir.appendingPathComponent("s\(level).xml")
        let leftExclude = realSiblings[level - 1]
        let rightExclude = realSiblings[10 + (level % 2)]
        try writeXML(
            """
            <?xml version="1.0"?>
            <ruleset name="Real Sibling Diamond \(level)">
                <rule ref="\(prev)">
                    <exclude name="\(leftExclude)"/>
                </rule>
                <rule ref="\(prev)">
                    <exclude name="\(rightExclude)"/>
                </rule>
            </ruleset>
            """,
            to: current
        )
    }

    let top = dir.appendingPathComponent("s10.xml")
    let clock = ContinuousClock()
    var loaded = LoadedRuleSet(rules: [])
    let elapsed = try clock.measure {
        loaded = try RulesetLoader.load(spec: top.path)
    }
    #expect(loaded.rules.map(\.descriptor.name) == ["CyclomaticComplexity"])
    #expect(elapsed < .seconds(1))
}

@Test func referencedRulesetExcludePatternsPropagateTransitivelyAndDeduplicate() throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }

    let leaf = dir.appendingPathComponent("leaf.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Leaf">
            <exclude-pattern>**/Generated/**</exclude-pattern>
            <exclude-pattern>**/Vendor/**</exclude-pattern>
            <rule ref="design/DevelopmentCodeFragment"/>
            <rule ref="design/EmptyCatchBlock"/>
        </ruleset>
        """,
        to: leaf
    )

    let left = dir.appendingPathComponent("left.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Left">
            <exclude-pattern>**/Fixtures/**</exclude-pattern>
            <rule ref="leaf.xml"/>
        </ruleset>
        """,
        to: left
    )

    let right = dir.appendingPathComponent("right.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Right">
            <exclude-pattern>**/Vendor/**</exclude-pattern>
            <rule ref="leaf.xml"/>
        </ruleset>
        """,
        to: right
    )

    let top = dir.appendingPathComponent("top.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Top">
            <exclude-pattern>**/Build/**</exclude-pattern>
            <rule ref="left.xml"/>
            <rule ref="right.xml"/>
        </ruleset>
        """,
        to: top
    )

    let loaded = try RulesetLoader.load(spec: top.path)
    #expect(loaded.excludePatterns == [
        "**/Build/**",
        "**/Fixtures/**",
        "**/Generated/**",
        "**/Vendor/**",
    ])

    let singleRuleImporter = dir.appendingPathComponent("single-only.xml")
    try writeXML(
        """
        <?xml version="1.0"?>
        <ruleset name="Single Only">
            <rule ref="leaf.xml/DevelopmentCodeFragment"/>
        </ruleset>
        """,
        to: singleRuleImporter
    )

    let singleLoaded = try RulesetLoader.load(spec: singleRuleImporter.path)
    #expect(singleLoaded.rules.map(\.descriptor.name) == ["DevelopmentCodeFragment"])
    #expect(singleLoaded.excludePatterns.isEmpty)
}
