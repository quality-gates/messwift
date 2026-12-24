import Foundation

struct FileViolationGroup {
    let file: String
    let violations: [Violation]
}

enum MarkupEscaping {
    private static let validXML10Ranges: [ClosedRange<UInt32>] = [
        0x9...0xA,
        0xD...0xD,
        0x20...0x7E,
        0x80...0xD7FF,
        0xE000...0xFFFD,
        0x10000...0x10FFFF,
    ]

    private static let xmlEntities: [Character: String] = [
        "&": "&amp;",
        "<": "&lt;",
        ">": "&gt;",
        "\"": "&quot;",
        "'": "&#039;",
    ]

    private static let gitlabSeverities: [Int: String] = [
        1: "critical",
        2: "major",
        3: "minor",
    ]

    private static let checkstyleSeverities: [Int: String] = [
        1: "error",
        2: "error",
        3: "warning",
    ]

    private static let sarifLevels: [Int: String] = [
        1: "error",
        2: "warning",
        3: "warning",
    ]

    static func xmlEscape(_ input: String) -> String {
        let filtered = String(
            String.UnicodeScalarView(
                input.unicodeScalars.filter(isValidXML10Scalar)
            )
        )
        var output = ""
        output.reserveCapacity(filtered.count)
        for char in filtered {
            if let entity = xmlEntities[char] {
                output.append(entity)
            } else {
                output.append(char)
            }
        }
        return output
    }

    static func htmlEscape(_ input: String) -> String {
        xmlEscape(input)
    }

    static func githubEscape(_ input: String) -> String {
        input
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }

    static func githubEscapeProperty(_ input: String) -> String {
        githubEscape(input)
            .replacingOccurrences(of: ":", with: "%3A")
            .replacingOccurrences(of: ",", with: "%2C")
    }

    static func gitlabSeverity(priority: Int) -> String {
        gitlabSeverities[priority] ?? "info"
    }

    static func checkstyleSeverity(priority: Int) -> String {
        checkstyleSeverities[priority] ?? "info"
    }

    static func sarifLevel(priority: Int) -> String {
        sarifLevels[priority] ?? "note"
    }

    static func fingerprint(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let hex = String(hash, radix: 16, uppercase: false)
        let padding = max(0, 16 - hex.count)
        return String(repeating: "0", count: padding) + hex
    }

    static func normalizedPath(_ raw: String) -> String {
        var result = raw.replacingOccurrences(of: "\\", with: "/")
        while result.hasPrefix("./") {
            result = String(result.dropFirst(2))
        }
        return result
    }

    static func groupConsecutiveByFile(_ violations: [Violation]) -> [FileViolationGroup] {
        var groups: [FileViolationGroup] = []
        var currentFile: String?
        var currentItems: [Violation] = []

        for violation in violations {
            if currentFile == violation.file {
                currentItems.append(violation)
            } else {
                if let file = currentFile {
                    groups.append(FileViolationGroup(file: file, violations: currentItems))
                }
                currentFile = violation.file
                currentItems = [violation]
            }
        }
        if let file = currentFile {
            groups.append(FileViolationGroup(file: file, violations: currentItems))
        }
        return groups
    }

    static func groupAllByFile(_ violations: [Violation]) -> [FileViolationGroup] {
        var order: [String] = []
        var buckets: [String: [Violation]] = [:]

        for violation in violations {
            if buckets[violation.file] == nil {
                order.append(violation.file)
                buckets[violation.file] = []
            }
            buckets[violation.file, default: []].append(violation)
        }
        return order.map { file in
            FileViolationGroup(file: file, violations: buckets[file] ?? [])
        }
    }

    private static func isValidXML10Scalar(_ scalar: Unicode.Scalar) -> Bool {
        validXML10Ranges.contains { $0.contains(scalar.value) }
    }
}
