import AppIntents
import PageOneCore
import SwiftUI
import WidgetKit

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

/// Reads the snapshot the app writes after every change; refreshes again after midnight
/// so "On This Day" and the prompt move on even if the app isn't opened.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: .now, snapshot: context.isPreview ? .placeholder : current()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let midnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86_400))
        completion(Timeline(entries: [SnapshotEntry(date: .now, snapshot: current())], policy: .after(midnight)))
    }

    private func current() -> WidgetSnapshot {
        var snapshot = SharedContainer.readSnapshot() ?? WidgetSnapshot()
        // A snapshot from yesterday shouldn't claim "wrote today" or show yesterday's prompt.
        if !Calendar.current.isDateInToday(snapshot.updated) {
            snapshot.wroteToday = false
            snapshot.prompt = Prompts.prompt(for: .now)
            snapshot.onThisDay = []
        }
        return snapshot
    }
}

// MARK: - Widgets

struct QuickEntryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.pageone.journal.quick-entry", provider: SnapshotProvider()) { entry in
            QuickEntryWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("New Entry")
        .description("Start an entry, or write about today's prompt.")
        .supportedFamilies(families)
    }

    private var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular]
        #else
        [.systemSmall, .systemMedium]
        #endif
    }
}

struct QuickEntryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular:
            Image(systemName: "square.and.pencil").font(.title2)
                .widgetURL(URL(string: "pageone://new"))
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Label("Page One", systemImage: "book.pages").font(.headline)
                Text(entry.snapshot.prompt).font(.caption).lineLimit(2)
            }
            .widgetURL(URL(string: "pageone://prompt"))
        #endif
        case .systemMedium:
            HStack(spacing: 12) {
                Link(destination: URL(string: "pageone://new")!) {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "square.and.pencil").font(.title2).foregroundStyle(.tint)
                        Spacer()
                        Text("New Entry").font(.headline)
                        Text(entry.snapshot.wroteToday ? "You wrote today" : "Nothing yet today")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                Link(destination: URL(string: "pageone://prompt")!) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Prompt", systemImage: "lightbulb").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                        Text(entry.snapshot.prompt).font(.subheadline).lineLimit(4)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "square.and.pencil").font(.title).foregroundStyle(.tint)
                Spacer()
                Text("New Entry").font(.headline)
                Text(entry.snapshot.prompt).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(URL(string: "pageone://new"))
        }
    }
}

struct OnThisDayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.pageone.journal.on-this-day", provider: SnapshotProvider()) { entry in
            OnThisDayWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("On This Day")
        .description("What you wrote on this date in past years.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct OnThisDayWidgetView: View {
    let entry: SnapshotEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("On This Day", systemImage: "calendar.badge.clock").font(.caption.weight(.semibold)).foregroundStyle(.tint)
            if entry.snapshot.isPrivate {
                Spacer()
                Label("Open Page One to see your memories", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
            } else if let memory = entry.snapshot.onThisDay.first {
                Text("\(memory.yearsAgo) year\(memory.yearsAgo == 1 ? "" : "s") ago").font(.caption).foregroundStyle(.secondary)
                Text(memory.title).font(.headline).lineLimit(2)
                Text(memory.excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                Spacer(minLength: 0)
                if entry.snapshot.onThisDay.count > 1 {
                    Text("+\(entry.snapshot.onThisDay.count - 1) more").font(.caption2).foregroundStyle(.tint)
                }
            } else {
                Spacer()
                Text("No entries from this date yet.").font(.caption).foregroundStyle(.secondary)
                Text("Write one today and it'll be here next year.").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: entry.snapshot.onThisDay.first.map { "pageone://entry/\($0.id)" } ?? "pageone://onthisday"))
    }
}

struct StreakWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.pageone.journal.streak", provider: SnapshotProvider()) { entry in
            StreakWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Streak")
        .description("Days in a row you've written, and this year's total.")
        .supportedFamilies(families)
    }

    private var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .accessoryCircular, .accessoryInline]
        #else
        [.systemSmall]
        #endif
    }
}

struct StreakWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        let s = entry.snapshot
        switch family {
        #if os(iOS)
        case .accessoryCircular:
            Gauge(value: Double(min(s.currentStreak, 30)), in: 0...30) {
                Image(systemName: "flame.fill")
            } currentValueLabel: {
                Text("\(s.currentStreak)")
            }
            .gaugeStyle(.accessoryCircular)
        case .accessoryInline:
            Label("\(s.currentStreak)-day streak", systemImage: "flame.fill")
        #endif
        default:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "flame.fill").font(.title).foregroundStyle(s.currentStreak > 0 ? .orange : .secondary)
                Spacer()
                Text("\(s.currentStreak)").font(.system(size: 40, weight: .bold, design: .rounded))
                Text(s.currentStreak == 1 ? "day in a row" : "days in a row").font(.caption).foregroundStyle(.secondary)
                Text(s.wroteToday ? "✓ Written today" : "\(s.entriesThisYear) entries this year")
                    .font(.caption2).foregroundStyle(s.wroteToday ? .green : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(URL(string: "pageone://new"))
        }
    }
}

// MARK: - Control Center

#if os(iOS)
struct NewEntryControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.pageone.journal.control.new-entry") {
            ControlWidgetButton(action: OpenPageOneIntent(route: "new")) {
                Label("New Entry", systemImage: "square.and.pencil")
            }
        }
        .displayName("New Journal Entry")
        .description("Start a Page One entry from Control Center, the Lock Screen or the Action button.")
    }
}

/// Opens Page One at a route such as `new` or `onthisday`.
struct OpenPageOneIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Page One"
    static let isDiscoverable = false

    @Parameter(title: "Route") var route: String

    init() { route = "new" }
    init(route: String) { self.route = route }

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "pageone://\(route)")!))
    }
}
#endif

@main
struct PageOneWidgetBundle: WidgetBundle {
    var body: some Widget {
        QuickEntryWidget()
        OnThisDayWidget()
        StreakWidget()
        #if os(iOS)
        NewEntryControl()
        #endif
    }
}
