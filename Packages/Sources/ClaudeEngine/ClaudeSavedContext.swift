import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#context-of-a-saved-session
/// Each saved session's context, kept until its file changes and read by one process at a time.
actor ClaudeSavedContext {
    private struct Key: Hashable {
        let sessionID: String
        let model: String?
    }

    private var readings: [Key: (stamp: FileStamp, usage: ContextUsage)] = [:]
    /// Ends once its process is gone.
    private var running: Task<Void, Never>?

    /// nil without a process when the caller was cancelled before its turn came.
    func usage(of sessionID: String, model: String?, stamp: FileStamp,
               open: @escaping @Sendable () async -> ClaudeLiveSession?) async -> ContextUsage? {
        let key = Key(sessionID: sessionID, model: model)
        while true {
            if let reading = readings[key], reading.stamp == stamp { return reading.usage }
            guard !Task.isCancelled else { return nil }
            guard let running else { break }
            await running.value
        }
        let (answers, continuation) = AsyncStream.makeStream(of: ContextUsage?.self)
        running = Task {
            let session = await open()
            let usage = await session?.reportedContext(within: .seconds(10))
            if let usage { readings[key] = (stamp, usage) }
            continuation.yield(usage)
            continuation.finish()
            await session?.close()
            running = nil
        }
        for await answer in answers { return answer }
        return nil
    }

    func forget() {
        readings = [:]
    }
}
