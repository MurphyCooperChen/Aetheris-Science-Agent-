import Foundation

/// Detects implementation-progress language, stable internal identifiers and
/// machine-specific paths in user-facing string literals. The scanner is
/// deliberately line based and ignores code identifiers such as `labCrew...`
/// notification names: only text inside string literals is inspected.
enum CopyGuard {
    enum Rule: String, CaseIterable {
        case engineeringProgress = "工程进度词"
        case legacyBrand = "旧品牌"
        case internalUUID = "内部 UUID"
        case localAbsolutePath = "本机绝对路径"
    }

    struct Violation: Equatable {
        let file: String
        let line: Int
        let rule: Rule
        let text: String
    }

    static let progressTerms = [
        "即将开放", "后续批次", "正在接入", "接入中", "待接入",
        "后续版本", "后续阶段", "后续开放", "尚未接入", "尚未开放"
    ]

    private static let literalRegex = try? NSRegularExpression(
        pattern: #""(?:\\.|[^"\\])*""#
    )
    private static let uuidRegex = try? NSRegularExpression(
        pattern: #"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"#
    )
    private static let pathRegex = try? NSRegularExpression(
        pattern: #"/(?:Users|Volumes)/[A-Za-z0-9._-]+/"#
    )
    private static let brandRegex = try? NSRegularExpression(
        pattern: #"\bLabCrew\b|(?<![A-Z_])LABCREW(?![A-Z_])"#
    )

    static func scan(text: String, file: String) -> [Violation] {
        var violations: [Violation] = []
        for (index, line) in text.components(separatedBy: .newlines).enumerated() {
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            let matches = literalRegex?.matches(in: line, range: range) ?? []
            for match in matches {
                guard match.range.location != NSNotFound else { continue }
                let literal = nsLine.substring(with: match.range)
                let visible = String(literal.dropFirst().dropLast())
                for term in progressTerms where visible.contains(term) {
                    violations.append(Violation(
                        file: file, line: index + 1, rule: .engineeringProgress, text: term
                    ))
                }
                if firstMatch(in: visible, regex: uuidRegex) != nil {
                    violations.append(Violation(
                        file: file, line: index + 1, rule: .internalUUID, text: visible
                    ))
                }
                if firstMatch(in: visible, regex: pathRegex) != nil {
                    violations.append(Violation(
                        file: file, line: index + 1, rule: .localAbsolutePath, text: visible
                    ))
                }
                if firstMatch(in: visible, regex: brandRegex) != nil {
                    violations.append(Violation(
                        file: file, line: index + 1, rule: .legacyBrand, text: visible
                    ))
                }
            }
        }
        return violations
    }

    private static func firstMatch(in text: String, regex: NSRegularExpression?) -> NSTextCheckingResult? {
        guard let regex else { return nil }
        return regex.firstMatch(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length)
        )
    }
}
