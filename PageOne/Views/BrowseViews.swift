import AVFoundation
import CoreLocation
import MapKit
import PageOneCore
import SwiftUI

// MARK: - Calendar

/// Every month from the first entry to now, scrolling continuously, with a photo behind each day that has one.
struct CalendarView: View {
    @Environment(AppModel.self) private var model
    @State private var days: [String: Day] = [:]
    @State private var months: [Date] = CalendarView.months(from: .now)
    private var calendar: Calendar { Calendar.current }

    struct Day {
        let entries: [Entry]
        let photo: URL?
    }

    static func key(_ year: Int, _ month: Int, _ day: Int) -> String { "\(year)-\(month)-\(day)" }

    /// Every month from `first` (at least a year back) to this one.
    static func months(from first: Date) -> [Date] {
        let calendar = Calendar.current
        let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: .now)) ?? .now
        var start = calendar.date(from: calendar.dateComponents([.year, .month], from: first)) ?? thisMonth
        start = min(start, calendar.date(byAdding: .month, value: -11, to: thisMonth) ?? start)
        var result: [Date] = []
        var cursor = start
        while cursor <= thisMonth {
            result.append(cursor)
            cursor = calendar.date(byAdding: .month, value: 1, to: cursor) ?? thisMonth.addingTimeInterval(1)
        }
        return result
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(months, id: \.self) { month in
                        Section {
                            monthGrid(month)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 16)
                        } header: {
                            Text(month.formatted(.dateTime.month(.wide).year()))
                                .font(.title.bold())
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.bar)
                        }
                        .id(month)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                        Text(symbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.bar)
            }
            // Start at the newest month without scrolling: scrolling a long lazy stack to its end is slow and lands short.
            .defaultScrollAnchor(.bottom)
            .overlay(alignment: .bottomTrailing) {
                Button("Today", systemImage: "arrow.down.to.line") {
                    proxy.scrollTo(months.last, anchor: .bottom)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(12)
            }
        }
        .navigationTitle("Calendar")
        .task(id: model.visibleVersion) { rebuild() }
    }

    /// Groups the list's entries by day (in each entry's own time zone) and picks a photo for each.
    private func rebuild() {
        let hidden = Set(model.journalStyles.filter { !$0.value.showInCalendar }.keys)
        let wantPhotos = Pref.bool(Pref.showPhotosInCalendar)
        var calendars: [String: Calendar] = [:]
        var grouped: [String: [Entry]] = [:]
        var earliest = Date.now
        for entry in model.visibleEntries where !hidden.contains(entry.journal) {
            let zone = entry.timeZone.identifier
            var cal = calendars[zone] ?? Calendar(identifier: .gregorian)
            if calendars[zone] == nil { cal.timeZone = entry.timeZone; calendars[zone] = cal }
            let c = cal.dateComponents([.year, .month, .day], from: entry.date)
            grouped[Self.key(c.year ?? 0, c.month ?? 0, c.day ?? 0), default: []].append(entry)
            earliest = min(earliest, entry.date)
        }
        var result: [String: Day] = [:]
        result.reserveCapacity(grouped.count)
        for (key, list) in grouped {
            let sorted = list.sorted { $0.date > $1.date }
            var photo: URL?
            if wantPhotos {
                for entry in sorted {
                    if let link = entry.attachmentPaths.first(where: { MediaKind(link: $0) == .photo }) {
                        photo = model.attachmentURL(link, for: entry)
                        break
                    }
                }
            }
            result[key] = Day(entries: sorted, photo: photo)
        }
        days = result
        let wanted = Self.months(from: earliest)
        if wanted.first != months.first { months = wanted }
    }

    private func monthGrid(_ month: Date) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
            ForEach(Array(daysInGrid(month).enumerated()), id: \.offset) { _, day in
                if let day {
                    let c = calendar.dateComponents([.year, .month, .day], from: day)
                    DayCell(day: day, info: days[Self.key(c.year ?? 0, c.month ?? 0, c.day ?? 0)])
                } else {
                    Color.clear.aspectRatio(1, contentMode: .fit)
                }
            }
        }
    }

    private var weekdaySymbols: [String] {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    private func daysInGrid(_ month: Date) -> [Date?] {
        guard let range = calendar.range(of: .day, in: .month, for: month) else { return [] }
        let leading = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: leading) + range.map { calendar.date(byAdding: .day, value: $0 - 1, to: month) }
    }
}

/// One day: its photo (or a tint) behind the date. Tap opens the day's latest entry.
struct DayCell: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let info: CalendarView.Day?

    var body: some View {
        let entries = info?.entries ?? []
        let isSelected = entries.contains { $0.id == model.selectedEntryID }
        let isToday = Calendar.current.isDateInToday(day)
        Button {
            if let first = entries.first { model.selectedEntryID = first.id }
        } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let photo = info?.photo {
                        DayPhoto(url: photo)
                    } else if !entries.isEmpty {
                        Rectangle().fill(.tint.opacity(0.25))
                    }
                }
                .overlay {
                    Text(day.formatted(.dateTime.day()))
                        .font(.callout.weight(entries.isEmpty ? .regular : .bold).monospacedDigit())
                        .foregroundStyle(info?.photo != nil ? AnyShapeStyle(.white) : entries.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .shadow(color: .black.opacity(info?.photo != nil ? 0.7 : 0), radius: 2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay {
                    if isSelected || isToday {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), lineWidth: isSelected ? 3 : 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(entries.isEmpty)
        .contextMenu {
            ForEach(entries) { entry in
                Button(entry.title.isEmpty ? "Untitled" : entry.title) { model.selectedEntryID = entry.id }
            }
            Button("New Entry on This Day", systemImage: "square.and.pencil") { model.newEntry(on: day) }
        }
        .accessibilityLabel("\(day.formatted(date: .complete, time: .omitted)), \(entries.count) entries")
    }
}

/// A day's photo, decoded small and cropped to fill the square.
struct DayPhoto: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { proxy in
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .task(id: url) { image = await ThumbnailCache.shared.image(for: url, maxPixels: 180) }
    }
}

// MARK: - Map

/// Entries with a place, drawn as clusters so thousands of pins stay fast: zoomed out you see a few
/// numbered groups; zoom in and they split into single entries.
/// The map's "current location" button does nothing until the app has location permission.
@MainActor
enum MapLocationAccess {
    private static let manager = CLLocationManager()

    static func request() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }
}

struct EntryMapView: View {
    @Environment(AppModel.self) private var model
    @State private var position = MapCameraPosition.region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 20, longitude: 0), span: MKCoordinateSpan(latitudeDelta: 120, longitudeDelta: 180)))
    @State private var region: MKCoordinateRegion?
    @State private var clusters: [Cluster] = []
    @State private var selection: String?
    @State private var points: [Point] = []

    struct Point: Sendable {
        let id: String
        let title: String
        let latitude: Double
        let longitude: Double
        let starred: Bool
    }

    struct Cluster: Identifiable {
        let id: String
        let latitude: Double
        let longitude: Double
        let count: Int
        let first: Point
    }

    var body: some View {
        Map(position: $position, selection: $selection) {
            UserAnnotation()
            ForEach(clusters) { cluster in
                if cluster.count > 1 {
                    Marker("\(cluster.count)", systemImage: "circle.grid.2x2.fill",
                           coordinate: CLLocationCoordinate2D(latitude: cluster.latitude, longitude: cluster.longitude))
                        .tint(.orange)
                        .tag(cluster.id)
                } else {
                    Marker(cluster.first.title, systemImage: cluster.first.starred ? "star.fill" : "book.closed",
                           coordinate: CLLocationCoordinate2D(latitude: cluster.latitude, longitude: cluster.longitude))
                        .tag(cluster.id)
                }
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .task { MapLocationAccess.request() }
        .onMapCameraChange(frequency: .onEnd) { context in
            region = context.region
            recluster()
        }
        .overlay {
            if points.isEmpty {
                ContentUnavailableView("No Places Yet", systemImage: "map", description: Text("Entries with a location appear here."))
            }
        }
        .overlay(alignment: .topLeading) {
            if !points.isEmpty {
                Text("\(points.count.formatted()) places")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
            }
        }
        .onChange(of: selection) { _, id in
            guard let id else { return }
            selection = nil
            if let cluster = clusters.first(where: { $0.id == id }) {
                if cluster.count == 1 {
                    model.selectedEntryID = cluster.first.id
                } else if let region {
                    // Zoom in on the group.
                    let span = MKCoordinateSpan(latitudeDelta: max(region.span.latitudeDelta / 3, 0.002),
                                                longitudeDelta: max(region.span.longitudeDelta / 3, 0.002))
                    withAnimation {
                        position = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: cluster.latitude, longitude: cluster.longitude), span: span))
                    }
                }
            }
        }
        .task(id: model.visibleVersion) {
            points = model.visibleEntries.compactMap { entry in
                guard let l = entry.location, let lat = l.latitude, let lon = l.longitude else { return nil }
                return Point(id: entry.id, title: entry.title.isEmpty ? "Untitled" : entry.title, latitude: lat, longitude: lon, starred: entry.starred)
            }
            // Frame the places once, explicitly: an automatic camera re-frames whenever the pins change,
            // which re-clusters, which changes the pins again.
            if let fit = Self.region(fitting: points) {
                region = fit
                position = .region(fit)
            }
            recluster()
        }
        .navigationTitle("Map")
    }

    private static func region(fitting points: [Point]) -> MKCoordinateRegion? {
        guard let first = points.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude, minLon = first.longitude, maxLon = first.longitude
        for p in points {
            minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude); maxLon = max(maxLon, p.longitude)
        }
        let span = MKCoordinateSpan(latitudeDelta: min(max((maxLat - minLat) * 1.4, 0.05), 150),
                                    longitudeDelta: min(max((maxLon - minLon) * 1.4, 0.05), 350))
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2), span: span)
    }

    /// Buckets the points into a grid sized to the visible area (at most about 10 × 10 cells).
    private func recluster() {
        guard !points.isEmpty else { clusters = []; return }
        let region = self.region
        let all = points
        let latSpan = region?.span.latitudeDelta ?? 180
        let lonSpan = region?.span.longitudeDelta ?? 360
        let cellLat = max(latSpan / 9, 0.0005)
        let cellLon = max(lonSpan / 9, 0.0005)
        var buckets: [String: (lat: Double, lon: Double, count: Int, first: Point)] = [:]
        for point in all {
            if let region {
                // Only what's on screen (with a margin), so panning stays cheap.
                if abs(point.latitude - region.center.latitude) > latSpan * 0.75 || abs(point.longitude - region.center.longitude) > lonSpan * 0.75 { continue }
            }
            let key = "\(Int(floor(point.latitude / cellLat))):\(Int(floor(point.longitude / cellLon)))"
            if var bucket = buckets[key] {
                bucket.lat += point.latitude; bucket.lon += point.longitude; bucket.count += 1
                buckets[key] = bucket
            } else {
                buckets[key] = (point.latitude, point.longitude, 1, point)
            }
        }
        let next = buckets.map { key, b in
            Cluster(id: "\(key)-\(b.count)", latitude: b.lat / Double(b.count), longitude: b.lon / Double(b.count), count: b.count, first: b.first)
        }
        .sorted { $0.id < $1.id }
        if next.map(\.id) != clusters.map(\.id) { clusters = next }
    }
}

// MARK: - Media

/// A square-thumbnail grid of every photo, video, audio clip and PDF, filterable by type.
/// The date sits translucent in the bottom right corner of each tile.
struct MediaGridView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [Item] = []

    struct Item: Identifiable {
        let id: String
        let entryID: String
        let url: URL
        let kind: MediaKind
        let date: Date
        let timeZone: TimeZone
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("Media type", selection: $model.mediaKind) {
                ForEach(MediaKindFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 3)], spacing: 3) {
                    ForEach(items) { item in
                        Button {
                            model.selectedEntryID = item.entryID
                        } label: {
                            MediaTile(item: item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.kind) from \(item.date.formatted(date: .long, time: .omitted))")
                    }
                }
                .padding(3)
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("No Media", systemImage: "photo.on.rectangle", description: Text("Photos, videos, audio and PDFs from your entries appear here."))
            }
        }
        .navigationTitle("Media")
        .task(id: MediaKey(version: model.visibleVersion, kind: model.mediaKind)) { rebuild() }
    }

    private struct MediaKey: Equatable { let version: Int; let kind: MediaKindFilter }

    private func rebuild() {
        var result: [Item] = []
        for entry in model.visibleEntries where !entry.attachmentPaths.isEmpty {
            for link in entry.attachmentPaths {
                let kind = MediaKind(link: link)
                guard kind != .other, model.mediaKind.matches(kind), let url = model.attachmentURL(link, for: entry) else { continue }
                result.append(Item(id: entry.id + link, entryID: entry.id, url: url, kind: kind, date: entry.date, timeZone: entry.timeZone))
            }
        }
        items = result
    }
}

private struct MediaTile: View {
    let item: MediaGridView.Item

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { AttachmentThumbnail(url: item.url, size: 160, fill: true) }
            .overlay(alignment: .bottomTrailing) {
                VStack(alignment: .trailing, spacing: -4) {
                    Text(day).font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(monthYear).font(.system(size: 11, weight: .semibold)).tracking(0.5)
                }
                .foregroundStyle(.white.opacity(0.78))
                .shadow(color: .black.opacity(0.45), radius: 3)
                .padding(7)
            }
            .overlay(alignment: .topLeading) {
                if item.kind == .video {
                    Image(systemName: "play.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(6)
                }
            }
            .clipped()
            .contentShape(Rectangle())
    }

    private var day: String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = item.timeZone
        return String(cal.component(.day, from: item.date))
    }

    private var monthYear: String {
        item.date.formatted(Date.FormatStyle(timeZone: item.timeZone).month(.abbreviated).year()).uppercased()
    }
}

// MARK: - Thumbnails

/// Keeps decoded thumbnails in memory so scrolling a big grid stays smooth.
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, CGImage>()

    init() { cache.countLimit = 1_500 }

    func image(for url: URL, maxPixels: CGFloat) async -> CGImage? {
        let key = "\(url.path)|\(Int(maxPixels))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image: CGImage? = await Task.detached(priority: .utility) {
            switch MediaKind(link: url.lastPathComponent) {
            case .video: return await Self.videoFrame(url: url, maxPixels: maxPixels)
            case .photo: return AttachmentThumbnail.thumbnail(url: url, maxPixels: maxPixels)
            default: return nil
            }
        }.value
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    private static func videoFrame(url: URL, maxPixels: CGFloat) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        return try? await generator.image(at: .zero).image
    }
}
