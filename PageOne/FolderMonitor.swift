import Foundation
#if os(macOS)
import CoreServices
#endif

/// Calls `onChange` when anything in the journal folder changes: edits from Obsidian or Finder,
/// files arriving from iCloud, or another device's changes. Calls are bursty; the caller debounces.
///
/// - macOS: FSEvents sees every write, including from apps that don't use file coordination.
/// - iOS/iPadOS: NSFilePresenter sees coordinated writes from File Provider (iCloud Drive, Dropbox…)
///   and other apps; the app also rescans when it becomes active.
final class FolderMonitor: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private let onChange: @Sendable () -> Void
    private var started = false
    #if os(macOS)
    private var stream: FSEventStreamRef?
    #endif

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        NSFileCoordinator.addFilePresenter(self)
        #if os(macOS)
        startEventStream()
        #endif
    }

    func stop() {
        guard started else { return }
        started = false
        NSFileCoordinator.removeFilePresenter(self)
        #if os(macOS)
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        #endif
    }

    deinit { stop() }

    // MARK: NSFilePresenter

    func presentedItemDidChange() { onChange() }
    func presentedSubitemDidChange(at url: URL) { onChange() }
    func presentedSubitemDidAppear(at url: URL) { onChange() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onChange() }
    func presentedSubitem(at url: URL, didGain version: NSFileVersion) { onChange() }
    func presentedSubitem(at url: URL, didResolve version: NSFileVersion) { onChange() }

    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping @Sendable (Error?) -> Void) {
        onChange()
        completionHandler(nil)
    }

    // MARK: FSEvents

    #if os(macOS)
    private func startEventStream() {
        guard let path = presentedItemURL?.path else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderMonitor>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.global(qos: .utility))
        FSEventStreamStart(stream)
        self.stream = stream
    }
    #endif
}
