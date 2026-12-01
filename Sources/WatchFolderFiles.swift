import Darwin
import Foundation

enum WatchFolderFiles {
    struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    struct Snapshot: Equatable, Sendable {
        let identity: Identity
        let size: Int
        let modificationSeconds: Int
        let modificationNanoseconds: Int
        let changeSeconds: Int
        let changeNanoseconds: Int

        init?(_ info: stat) {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
                  info.st_size <= TorrentMetainfo.maximumMetadataBytes else { return nil }
            identity = Identity(info)
            size = Int(info.st_size)
            modificationSeconds = info.st_mtimespec.tv_sec
            modificationNanoseconds = info.st_mtimespec.tv_nsec
            changeSeconds = info.st_ctimespec.tv_sec
            changeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// Keep the selected root open during enumeration and reads. A renamed
    /// root can still be read through its descriptor but no longer authorizes an add.
    final class Directory {
        let identity: Identity
        private let path: String
        private let descriptor: Int32

        init?(path rawPath: String) {
            var path = rawPath
            // A trailing slash or "." would make open follow a terminal symlink.
            while path.count > 1, path.hasSuffix("/") || path.hasSuffix("/.") { path.removeLast() }
            let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                close(descriptor)
                return nil
            }
            self.path = path
            self.descriptor = descriptor
            identity = Identity(info)
        }

        deinit { close(descriptor) }

        var isCurrent: Bool {
            var info = stat()
            return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && Identity(info) == identity
        }

        func scan() -> [(name: String, snapshot: Snapshot)] {
            guard isCurrent else { return [] }
            let cursor = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard cursor >= 0 else { return [] }
            guard let entries = fdopendir(cursor) else {
                close(cursor)
                return []
            }
            defer { closedir(entries) }
            var candidates: [(name: String, snapshot: Snapshot)] = []
            while let entry = readdir(entries) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                    String(bytes: bytes.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
                }
                guard let name, (name as NSString).pathExtension.caseInsensitiveCompare("torrent") == .orderedSame,
                      let snapshot = snapshot(named: name) else { continue }
                candidates.append((name, snapshot))
            }
            guard isCurrent else { return [] }
            return candidates.sorted { $0.name < $1.name }
        }

        func snapshot(named name: String) -> Snapshot? {
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            return Snapshot(info)
        }

        func read(_ name: String, expecting expected: Snapshot) -> Data? {
            guard isCurrent else { return nil }
            let file = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(file, &info) == 0, Snapshot(info) == expected,
                  let data = try? handle.read(upToCount: expected.size + 1), data.count == expected.size,
                  fstat(file, &info) == 0, Snapshot(info) == expected,
                  snapshot(named: name) == expected, isCurrent else { return nil }
            return data
        }
    }
}
