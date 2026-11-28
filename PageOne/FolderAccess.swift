import Foundation

/// Remembers the journal folder the user picked across launches, using a security-scoped bookmark.
/// Also used by App Intents, which run without the app's UI.
enum FolderAccess {
    private static let bookmarkKey = "journalFolderBookmark"

    private static let pathKey = "journalFolderPath"

    static var hasSavedFolder: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }
    static var savedPath: String? { UserDefaults.standard.string(forKey: pathKey) }

    static func save(_ url: URL) throws {
        UserDefaults.standard.set(url.path, forKey: pathKey)
        #if os(macOS)
        let data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
        UserDefaults.standard.set(data, forKey: bookmarkKey)
    }

    /// The saved folder, with security-scoped access started. Nil if none was chosen or it is gone.
    static func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        if stale { try? save(url) }
        return url
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }

    /// `Documents/Page One` inside the app's container — visible in the Files app on iPhone and iPad.
    static func defaultFolder() throws -> URL {
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = documents.appending(path: "Page One", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "Journal", directoryHint: .isDirectory),
                                                withIntermediateDirectories: true)
        return folder
    }
}
