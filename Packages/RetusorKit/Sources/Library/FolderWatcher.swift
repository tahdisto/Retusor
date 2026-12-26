import CoreServices
import Foundation

/// Tells which folders have changed on disk. One stream of events for all of them, and an open descriptor for each,
/// which goes on seeing a folder that's renamed.
public final class FolderWatcher: Sendable {
    public enum Change: Hashable, Sendable {
        /// Something in this folder, but not in those inside it.
        case contents(URL)
        /// Everything in it may be different.
        case everything(URL)
        /// It was renamed, moved or deleted, or its disk is gone.
        case root(URL)
    }

    /// Ends when the watcher goes.
    public let changes: AsyncStream<Set<Change>>
    /// To hand on to the watcher that takes this one's place.
    public var lastEvent: FSEventStreamEventId { stream.map(FSEventStreamGetLatestEventId) ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow) }
    private let queue = DispatchQueue(label: "local.retusor.folders", qos: .utility)
    private nonisolated(unsafe) let stream: FSEventStreamRef?
    private let descriptors: [any DispatchSourceFileSystemObject]
    private let send: AsyncStream<Set<Change>>.Continuation

    private final class Target: Sendable {
        let send: AsyncStream<Set<Change>>.Continuation
        init(_ send: AsyncStream<Set<Change>>.Continuation) { self.send = send }
    }

    /// `since` is an event of before the last watcher was let go, so that nothing in between is missed.
    public init(_ roots: [URL], since: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)) {
        let (changes, send) = AsyncStream.makeStream(of: Set<Change>.self)
        (self.changes, self.send) = (changes, send)
        let target = Target(send)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(target).toOpaque(),
            retain: { info in info.map { UnsafeRawPointer(Unmanaged<Target>.fromOpaque($0).retain().toOpaque()) } },
            release: { info in if let info { Unmanaged<Target>.fromOpaque(info).release() } }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            var all = Set<Change>()
            for index in 0..<count {
                let flag = Int(flags[index]), url = URL(filePath: paths[index], directoryHint: .isDirectory)
                if flag & kFSEventStreamEventFlagHistoryDone != 0 { continue }
                all.insert(flag & kFSEventStreamEventFlagRootChanged != 0 ? .root(url)
                    : flag & kFSEventStreamEventFlagMustScanSubDirs != 0 ? .everything(url) : .contents(url))
            }
            if !all.isEmpty { Unmanaged<Target>.fromOpaque(info).takeUnretainedValue().send.yield(all) }
        }
        let paths = roots.map { $0.path(percentEncoded: false) }
        stream = roots.isEmpty ? nil : FSEventStreamCreate(nil, callback, &context, paths as CFArray, since, 0.2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot))
        var sources: [any DispatchSourceFileSystemObject] = []
        for root in roots {
            let file = open(root.path(percentEncoded: false), O_EVTONLY)
            guard file >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: [.rename, .delete, .revoke], queue: queue)
            source.setEventHandler { send.yield([.root(root)]) }
            source.setCancelHandler { close(file) }
            source.resume()
            sources.append(source)
        }
        descriptors = sources
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        for source in descriptors { source.cancel() }
        send.finish()
    }
}
