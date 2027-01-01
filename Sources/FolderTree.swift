import Foundation

/// The sidebar's folder hierarchy, built from the torrents' normalized download dirs.
///
/// A node is a dir that holds torrents or where the paths branch; chains of other
/// dirs collapse into the node below them. The dir all paths share gets no node
/// unless it holds torrents itself.
///
/// With `nested` off there is one row per dir, labelled by its shortest unique
/// path ending, and a row stands only for its own dir.
struct FolderTree: Sendable {
    struct Node: Sendable {
        let path: String
        /// `path` relative to the enclosing node (or to the hidden shared dir).
        let title: String
        let children: [Node]
    }

    /// The download dirs the tree was built from.
    let dirs: Set<String>
    let nested: Bool
    let roots: [Node]
    /// The path of every node.
    let paths: Set<String>
    /// The shared dir that `roots` hang from, when it has no node of its own.
    private let hiddenRoot: String?

    init(dirs: Set<String> = [], nested: Bool = true) {
        self.dirs = dirs
        self.nested = nested
        guard nested else {
            roots = Self.suffixLabels(dirs)
                .map { Node(path: $0.key, title: $0.value, children: []) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            paths = dirs
            hiddenRoot = nil
            return
        }
        var subdirs: [String: Set<String>] = [:]
        var tops: Set<String> = []
        for dir in dirs {
            var path = dir
            while let parent = Self.parent(of: path) {
                // Already linked: so is everything above it.
                guard subdirs[parent, default: []].insert(path).inserted else { break }
                path = parent
            }
            if Self.parent(of: path) == nil { tops.insert(path) }
        }

        var paths: Set<String> = []
        func compressed(_ path: String) -> String {
            var path = path
            while !dirs.contains(path), let only = subdirs[path], only.count == 1 { path = only.first! }
            return path
        }
        func nodes(_ children: Set<String>, under base: String?) -> [Node] {
            children.map { child in
                let path = compressed(child)
                paths.insert(path)
                let title = base.map { String(path.dropFirst($0 == "/" ? 1 : $0.count + 1)) }
                    ?? (path as NSString).lastPathComponent
                return Node(path: path, title: title, children: nodes(subdirs[path] ?? [], under: path))
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }

        let shared = tops.count == 1 ? tops.first.map(compressed) : nil
        if let shared, !dirs.contains(shared) {
            hiddenRoot = shared
            roots = nodes(subdirs[shared] ?? [], under: shared)
        } else {
            hiddenRoot = nil
            roots = nodes(tops, under: nil)
        }
        self.paths = paths
    }

    /// The shortest trailing-path suffix that tells each dir apart: the leaf, grown
    /// toward the root while it's shared, e.g. "2024/11" and "2025/11".
    private static func suffixLabels(_ dirs: Set<String>) -> [String: String] {
        let components = Dictionary(uniqueKeysWithValues: dirs.map { dir in
            (dir, dir.split(separator: "/"))
        })
        var depth = components.mapValues { _ in 1 }
        func label(for dir: String) -> String {
            let suffix = components[dir, default: []].suffix(depth[dir, default: 1])
            return suffix.isEmpty ? dir : suffix.joined(separator: "/")
        }
        while true {
            var grew = false
            for group in Dictionary(grouping: dirs, by: label).values where group.count > 1 {
                for dir in group where depth[dir, default: 1] < components[dir, default: []].count {
                    depth[dir, default: 1] += 1
                    grew = true
                }
            }
            if !grew { break }
        }
        return Dictionary(uniqueKeysWithValues: dirs.map { ($0, label(for: $0)) })
    }

    /// The dir above a normalized path, or nil at the top.
    static func parent(of path: String) -> String? {
        guard path != "/", let slash = path.lastIndex(of: "/") else { return nil }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    /// `path` and every dir above it.
    private static func lineage(of path: String) -> some Sequence<String> {
        sequence(first: path, next: parent(of:))
    }

    /// Whether `path` is one of `folders` or lies below one.
    static func path(_ path: String, isWithin folders: Set<String>) -> Bool {
        // Compares bytes in place: this runs per torrent on every poll.
        folders.contains { folder in
            guard path.utf8.starts(with: folder.utf8) else { return false }
            let rest = path.utf8.dropFirst(folder.utf8.count)
            return rest.isEmpty || folder == "/" || (!folder.isEmpty && rest.first == UInt8(ascii: "/"))
        }
    }

    /// Carry a folder selection over to this tree. A selected dir that lost its
    /// node to chain compression moves to the node that absorbed it; one with
    /// nothing left below it is dropped. A selection covering the hidden shared
    /// dir covers everything, so it clears.
    func resolve(_ selected: Set<String>) -> Set<String> {
        if let hiddenRoot, Self.path(hiddenRoot, isWithin: selected) { return [] }
        var result = selected.intersection(paths)
        let gone = selected.subtracting(paths)
        guard nested, !gone.isEmpty else { return result }
        func adopt(_ nodes: [Node]) {
            for node in nodes {
                if Self.path(node.path, isWithin: gone) { result.insert(node.path) } else { adopt(node.children) }
            }
        }
        adopt(roots)
        return result
    }

    /// The topmost nodes that neither lie within `excluded` nor contain any of it.
    func outside(_ excluded: Set<String>) -> Set<String> {
        guard nested else { return paths.subtracting(excluded) }
        let containing = Set(excluded.flatMap { Self.lineage(of: $0) })
        var result: Set<String> = []
        func visit(_ nodes: [Node]) {
            for node in nodes where !Self.path(node.path, isWithin: excluded) {
                if containing.contains(node.path) { visit(node.children) } else { result.insert(node.path) }
            }
        }
        visit(roots)
        return result
    }
}
