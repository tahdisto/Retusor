import Foundation

/// Tells when a file is renamed, deleted or replaced, or its disk goes. It follows the file, not the name.
public final class FileWatcher: Sendable {
    private let source: (any DispatchSourceFileSystemObject)?

    /// `changed` is called on a queue of the watcher's.
    public init(_ url: URL, changed: @escaping @Sendable () -> Void) {
        let file = Darwin.open(url.path(percentEncoded: false), O_EVTONLY)
        guard file >= 0 else {
            source = nil
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: [.rename, .delete, .revoke], queue: .global(qos: .utility))
        source.setEventHandler(handler: changed)
        source.setCancelHandler { close(file) }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }
}
