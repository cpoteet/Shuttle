// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcCore/Utilities/DirectoryWatcher.swift, Apache License 2.0. Changed: one stream over a replaceable set of directories, reports changed paths, no actor or logging.
import CoreServices
import Darwin
import Foundation
import Synchronization

// See docs/notes/implementation-notes.md#refreshing-the-sidebar
public final class HistoryWatcher: @unchecked Sendable {
    private final class Sink: Sendable {
        let onChange: @Sendable ([String]) -> Void
        let isActive = Atomic(true)

        init(onChange: @escaping @Sendable ([String]) -> Void) {
            self.onChange = onChange
        }
    }

    private struct Stream: @unchecked Sendable {
        let ref: FSEventStreamRef
    }

    private let latency: CFTimeInterval
    private let sink: Sink
    private let queue = DispatchQueue(label: "Shuttle.HistoryWatcher", qos: .utility)
    /// Confined to `queue`.
    private var stream: Stream?
    /// Confined to `queue`.
    private var paths: [String] = []

    public init(latency: Duration, onChange: @escaping @Sendable ([String]) -> Void) {
        let (seconds, attoseconds) = latency.components
        self.latency = Double(seconds) + Double(attoseconds) / 1e18
        sink = Sink(onChange: onChange)
    }

    deinit {
        sink.isActive.store(false, ordering: .relaxed)
        if let stream {
            queue.async { Self.end(stream) }
        }
    }

    /// Replaces the watched set; changes anywhere below these directories are reported.
    public func watch(_ directories: [URL]) {
        sink.isActive.store(true, ordering: .relaxed)
        queue.async { [self] in replace(with: directories) }
    }

    public func stop() {
        sink.isActive.store(false, ordering: .relaxed)
        queue.async { [self] in replace(with: []) }
    }

    /// Real path, resolving links through the deepest folder that exists; FSEvents reports paths this way.
    package static func canonicalPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while true {
            if let resolved = realpath(existing.path(percentEncoded: false), nil) {
                defer { free(resolved) }
                let base = String(cString: resolved)
                guard !missing.isEmpty else { return base }
                return (base == "/" ? "" : base) + "/" + missing.reversed().joined(separator: "/")
            }
            let parent = existing.deletingLastPathComponent()
            guard parent.path != existing.path else { return FolderPath.key(url) }
            missing.append(existing.lastPathComponent)
            existing = parent
        }
    }

    private func replace(with directories: [URL]) {
        let wanted = Array(Set(directories.map(Self.canonicalPath))).sorted()
        guard wanted != paths || (stream == nil && !wanted.isEmpty) else { return }
        let old = stream
        stream = wanted.isEmpty ? nil : start(wanted)
        paths = wanted
        if let old { Self.end(old) }
    }

    private func start(_ paths: [String]) -> Stream? {
        let info = Unmanaged.passUnretained(sink).toOpaque()
        var context = FSEventStreamContext(
            version: 0, info: info,
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<Sink>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<Sink>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info, count > 0 else { return }
            let sink = Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue()
            guard sink.isActive.load(ordering: .relaxed),
                  let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            sink.onChange(paths)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let ref = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray,
                                            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        else { return nil }
        FSEventStreamSetDispatchQueue(ref, queue)
        guard FSEventStreamStart(ref) else {
            FSEventStreamInvalidate(ref)
            FSEventStreamRelease(ref)
            return nil
        }
        return Stream(ref: ref)
    }

    private static func end(_ stream: Stream) {
        FSEventStreamStop(stream.ref)
        FSEventStreamInvalidate(stream.ref)
        FSEventStreamRelease(stream.ref)
    }
}
