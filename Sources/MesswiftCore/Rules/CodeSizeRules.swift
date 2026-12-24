public enum CodeSizeRules {
    public static let ruleSetName = "Code Size Rules"

    public static let allEntries: [RuleEntry] =
        CodeSizeFunctionRules.entries + CodeSizeTypeRules.entries

    public static var defaultRules: [ConfiguredRule] {
        allEntries.map { $0.makeConfiguredRule() }
    }
}
