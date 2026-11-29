import Foundation

/// An ordered, client-side destination rule for a single server profile.
struct DownloadFolderRule: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case filename
        case fileExtension
    }

    enum ValidationIssue: Equatable, Sendable { case folder, pattern }

    var kind: Kind
    var pattern: String
    var folder: String

    var validationIssue: ValidationIssue? {
        if !RemoteDownloadPath.isAbsolute(folder) { return .folder }
        return matchingPattern == nil ? .pattern : nil
    }

    var isValid: Bool { validationIssue == nil }

    static func == (lhs: Self, rhs: Self) -> Bool {
        // The remote filesystem can distinguish different Unicode spellings.
        lhs.kind == rhs.kind && lhs.pattern.utf8.elementsEqual(rhs.pattern.utf8)
            && lhs.folder.utf8.elementsEqual(rhs.folder.utf8)
    }

    /// Rules have priority over file order. Matching never edits the server path.
    static func firstMatch(in rules: [Self], filenames: [String]) -> Self? {
        let leaves = filenames.compactMap { path -> String? in
            guard let leaf = path.split(separator: "/", omittingEmptySubsequences: false).last,
                  !leaf.isEmpty else { return nil }
            return leaf.lowercased()
        }
        return rules.first { rule in
            guard RemoteDownloadPath.isAbsolute(rule.folder), let pattern = rule.matchingPattern else { return false }
            switch rule.kind {
            case .filename:
                let mask = Array(pattern)
                return leaves.contains { wildcardMatches(Array($0), mask: mask) }
            case .fileExtension:
                return leaves.contains { name in
                    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
                    return name[name.index(after: dot)...] == pattern
                }
            }
        }
    }

    private var matchingPattern: String? {
        var value = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .fileExtension {
            if value.hasPrefix(".") { value.removeFirst() }
            guard !value.contains(where: { ".?*".contains($0) }) else { return nil }
        }
        guard !value.isEmpty, !value.contains(where: { "/\\".contains($0) }),
              !value.utf8.contains(where: { $0 < 32 || $0 == 127 }) else { return nil }
        return value.lowercased()
    }

    /// A single star checkpoint handles backtracking without recursion or regex.
    private static func wildcardMatches(_ name: [Character], mask: [Character]) -> Bool {
        var filenameIndex = 0
        var maskIndex = 0
        var star: (nextMaskIndex: Int, consumedThrough: Int)?
        while filenameIndex < name.count {
            if maskIndex < mask.count, mask[maskIndex] == "*" {
                maskIndex += 1
                star = (maskIndex, filenameIndex)
            } else if maskIndex < mask.count, mask[maskIndex] == "?" || mask[maskIndex] == name[filenameIndex] {
                maskIndex += 1
                filenameIndex += 1
            } else if let prior = star {
                filenameIndex = prior.consumedThrough + 1
                maskIndex = prior.nextMaskIndex
                star = (maskIndex, filenameIndex)
            } else {
                return false
            }
        }
        return mask[maskIndex...].allSatisfy { $0 == "*" }
    }
}

enum RemoteDownloadPath {
    /// Check only the path form because the server's platform is unknown here.
    static func isAbsolute(_ path: String) -> Bool {
        guard !path.utf8.contains(0) else { return false }
        if path.hasPrefix("/") || (path.hasPrefix("\\\\") && path.utf8.count > 2) { return true }
        let prefix = Array(path.utf8.prefix(3))
        guard prefix.count >= 2, (65...90).contains(prefix[0]) || (97...122).contains(prefix[0]),
              prefix[1] == UInt8(ascii: ":") else { return false }
        return prefix.count == 2 || prefix[2] == UInt8(ascii: "/") || prefix[2] == UInt8(ascii: "\\")
    }
}
