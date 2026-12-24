import Foundation

enum GlobMatcher {
    static func compile(_ pattern: String) -> NSRegularExpression? {
        let cleaned = normalizePath(pattern.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleaned.isEmpty else {
            return nil
        }
        let regexPattern = "^(?:\(translate(cleaned)))$"
        return try? NSRegularExpression(pattern: regexPattern)
    }

    static func matches(_ regex: NSRegularExpression, path: String) -> Bool {
        let cleaned = normalizePath(path)
        var slice = cleaned[...]
        while true {
            let candidate = String(slice)
            if fullMatch(regex, in: candidate) {
                return true
            }
            if !candidate.hasPrefix("/"), fullMatch(regex, in: "/\(candidate)") {
                return true
            }
            guard let slash = slice.firstIndex(of: "/") else {
                return false
            }
            slice = slice[slice.index(after: slash)...]
        }
    }

    static func normalizePath(_ raw: String) -> String {
        var result = raw.replacingOccurrences(of: "\\", with: "/")
        while result.hasPrefix("./") {
            result = String(result.dropFirst(2))
        }
        return result
    }

    private static func fullMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func translate(_ pattern: String) -> String {
        let chars = Array(pattern)
        let end = chars.endIndex
        var index = chars.startIndex
        var output = ""

        while index < end {
            let step = translateToken(chars: chars, at: index, end: end)
            output += step.fragment
            index += step.consumed
        }
        return output
    }

    private static func translateToken(
        chars: [Character],
        at index: Int,
        end: Int
    ) -> (fragment: String, consumed: Int) {
        let current = chars[index]
        if current == "*" {
            return translateStar(chars: chars, at: index, end: end)
        }
        if current == "?" {
            return ("[^/]", 1)
        }
        return (NSRegularExpression.escapedPattern(for: String(current)), 1)
    }

    private static func translateStar(
        chars: [Character],
        at index: Int,
        end: Int
    ) -> (fragment: String, consumed: Int) {
        let next = index + 1
        guard next < end, chars[next] == "*" else {
            return ("[^/]*", 1)
        }
        let afterDouble = index + 2
        if afterDouble < end, chars[afterDouble] == "/" {
            return ("(?:.*/)?", 3)
        }
        return (".*", 2)
    }
}
