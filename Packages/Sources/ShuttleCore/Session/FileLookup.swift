import Foundation

/// Whether something is at a path, told apart from not being able to look.
public enum FileLookup: Sendable, Equatable {
    case present, absent, unknown

    public static func at(_ path: String) -> FileLookup {
        guard path.hasPrefix("/") else { return .unknown }
        var info = stat()
        if stat(path, &info) == 0 { return .present }
        return errno == ENOENT ? .absent : .unknown
    }

    /// Also when only the case of the name differs, where the volume ignores it.
    public static func isSameFile(_ path: String, _ other: String) -> Bool {
        var (a, b) = (stat(), stat())
        return stat(path, &a) == 0 && stat(other, &b) == 0 && a.st_ino == b.st_ino && a.st_dev == b.st_dev
    }
}
