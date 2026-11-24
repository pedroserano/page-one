import CoreSpotlight
import Foundation
import PageOneCore
import UniformTypeIdentifiers

/// Puts entries in the on-device Spotlight index, linked to their App Entity so Siri and
/// Apple Intelligence can find them. Only runs when the user has opted in.
enum SpotlightIndexer {
    static var searchIndex: CSSearchableIndex { CSSearchableIndex(name: "PageOne") }

    static func index(_ entries: [Entry], enabled: Bool) {
        guard enabled, !entries.isEmpty else { return }
        let items = entries.map { entry -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = entry.title.isEmpty ? "Untitled entry" : entry.title
            attributes.contentDescription = entry.excerpt
            attributes.textContent = entry.body
            attributes.contentCreationDate = entry.date
            attributes.contentModificationDate = entry.modified
            attributes.keywords = entry.tags + [entry.journal]
            if let location = entry.location {
                attributes.namedLocation = location.displayName
                if let lat = location.latitude, let lon = location.longitude {
                    attributes.latitude = NSNumber(value: lat)
                    attributes.longitude = NSNumber(value: lon)
                }
            }
            let item = CSSearchableItem(uniqueIdentifier: entry.id, domainIdentifier: entry.journal, attributeSet: attributes)
            item.associateAppEntity(JournalEntryEntity(entry), priority: 1)
            return item
        }
        for start in stride(from: 0, to: items.count, by: 500) {
            searchIndex.indexSearchableItems(Array(items[start..<min(start + 500, items.count)])) { _ in }
        }
    }

    static func remove(ids: [String]) {
        searchIndex.deleteSearchableItems(withIdentifiers: ids) { _ in }
    }

    static func removeAll() {
        searchIndex.deleteAllSearchableItems { _ in }
    }
}
