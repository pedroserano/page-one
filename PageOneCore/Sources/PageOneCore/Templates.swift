import Foundation

/// A reusable starting point for an entry, stored as a Markdown file in `<root>/Templates/`.
public struct EntryTemplate: Identifiable, Hashable, Sendable {
    public var id: String { fileName }
    public let fileName: String
    public let name: String
    public let body: String
    public let tags: [String]
    /// Journal new entries from this template go to, if the template names one.
    public let journal: String?

    /// The body with placeholders filled in: `{{date}}`, `{{time}}`, `{{weekday}}`, `{{prompt}}`.
    public func render(date: Date = .now, prompt: String = Prompts.prompt(for: .now)) -> String {
        TemplateRenderer.render(body, date: date, prompt: prompt)
    }
}

public enum TemplateRenderer {
    public static func render(_ text: String, date: Date, prompt: String) -> String {
        text.replacingOccurrences(of: "{{date}}", with: date.formatted(date: .long, time: .omitted))
            .replacingOccurrences(of: "{{time}}", with: date.formatted(date: .omitted, time: .shortened))
            .replacingOccurrences(of: "{{weekday}}", with: date.formatted(.dateTime.weekday(.wide)))
            .replacingOccurrences(of: "{{prompt}}", with: prompt)
    }
}

extension JournalStore {
    public var templatesDirectory: URL { root.appending(path: "Templates", directoryHint: .isDirectory) }

    /// Templates in `<root>/Templates/`, sorted by name. Front matter `tags` and `journal` are honoured.
    public func templates() -> [EntryTemplate] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: templatesDirectory, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return [] }
        return files.filter { $0.pathExtension.lowercased() == "md" }.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let (yaml, body) = FrontMatter.split(text)
            var tags: [String] = []
            var journal: String?
            for field in FrontMatter.parse(yaml ?? "") {
                if field.key == "tags", case .list(let items) = field.value { tags = items }
                if field.key == "journal" { journal = field.value.stringValue }
            }
            return EntryTemplate(fileName: url.lastPathComponent, name: url.deletingPathExtension().lastPathComponent,
                                 body: body.trimmingCharacters(in: .newlines), tags: tags, journal: journal)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Writes a few starter templates the first time; never overwrites the user's own.
    public func installDefaultTemplates() throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: templatesDirectory.path) else { return }
        try fm.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let defaults: [(String, String)] = [
            ("Daily Reflection", """
            # {{weekday}}, {{date}}

            ## What happened today

            ## What I'm grateful for

            ## What's on my mind
            """),
            ("Gratitude", """
            ---
            tags: [gratitude]
            ---

            # Three good things

            1.
            2.
            3.
            """),
            ("Prompt", """
            # {{prompt}}

            """),
            ("Travel Day", """
            ---
            tags: [travel]
            ---

            # {{date}}

            **Where I am:**

            **Best moment:**

            **What I ate:**
            """)
        ]
        for (name, body) in defaults {
            try Data((body + "\n").utf8).write(to: templatesDirectory.appending(path: "\(name).md"), options: .atomic)
        }
    }
}

extension JournalStore {
    /// Writes (or replaces) `Templates/<name>.md`. Returns the file name.
    @discardableResult
    public func saveTemplate(name: String, body: String) throws -> String {
        let clean = EntryFileNaming.sanitize(name)
        guard !clean.isEmpty else { throw JournalStoreError.invalidJournalName(name) }
        try FileManager.default.createDirectory(at: templatesDirectory, withIntermediateDirectories: true)
        let fileName = clean + ".md"
        try coordinatedWrite(Data((body.hasSuffix("\n") ? body : body + "\n").utf8),
                             to: templatesDirectory.appending(path: fileName))
        return fileName
    }

    /// The template file's full text (front matter included), for editing.
    public func templateText(fileName: String) -> String {
        (try? String(contentsOf: templatesDirectory.appending(path: fileName), encoding: .utf8)) ?? ""
    }

    public func deleteTemplate(fileName: String) throws {
        try FileManager.default.removeItem(at: templatesDirectory.appending(path: fileName))
    }
}

/// Ready-made templates the user can add from the gallery.
public enum TemplateGallery {
    public static let items: [(name: String, body: String)] = [
        ("Daily Reflection", "# {{weekday}}, {{date}}\n\n## What happened today\n\n## What I'm grateful for\n\n## What's on my mind"),
        ("Gratitude", "---\ntags: [gratitude]\n---\n\n# Three good things\n\n1.\n2.\n3."),
        ("Prompt", "# {{prompt}}\n"),
        ("Morning Pages", "---\ntags: [morning-pages]\n---\n\n# Morning pages, {{date}}\n\nWrite three pages without stopping. No editing.\n"),
        ("Weekly Review", "---\ntags: [weekly-review]\n---\n\n# Week of {{date}}\n\n## Wins\n\n## What was hard\n\n## What I learned\n\n## Next week's focus"),
        ("Dream Log", "---\ntags: [dreams]\n---\n\n# Dream, {{date}}\n\n**What happened:**\n\n**How it felt:**\n\n**Anything familiar:**"),
        ("Travel Day", "---\ntags: [travel]\n---\n\n# {{date}}\n\n**Where I am:**\n\n**Best moment:**\n\n**What I ate:**"),
        ("Workout", "---\ntags: [fitness]\n---\n\n# Workout, {{date}}\n\n- Activity:\n- Duration:\n- How I felt:"),
        ("Book Notes", "---\ntags: [reading]\n---\n\n# Book:\n\n**Author:**\n\n## Favourite passages\n\n## What stays with me"),
        ("Daily Self", "# {{weekday}} check-in\n\n- [ ] Slept well\n- [ ] Moved my body\n- [ ] Ate well\n- [ ] Connected with someone\n\n**Mood (1–10):**\n\n**One sentence about today:**")
    ]
}

/// Writing prompts. The prompt of the day is stable for a given date.
public enum Prompts {
    public static let all: [String] = [
        "What made you smile today?",
        "What is something you learned this week?",
        "Describe a place where you feel at peace.",
        "What are you looking forward to?",
        "Who made a difference in your day, and how?",
        "What would you tell yourself a year ago?",
        "What is a small win from today?",
        "What drained your energy today, and what restored it?",
        "Describe today using only your five senses.",
        "What is something you want to remember about this season of life?",
        "What challenged you today?",
        "What are three things you're grateful for right now?",
        "What did you notice today that you usually overlook?",
        "If today were a chapter, what would its title be?",
        "What is a decision you're weighing, and what matters most in it?",
        "Describe a conversation that stuck with you.",
        "What habit are you building, and how is it going?",
        "What does a perfect ordinary day look like for you?",
        "What is something you're proud of that nobody saw?",
        "What did you eat today that you'd want to eat again?",
        "Write about a song, book or film that's on your mind.",
        "What worry can you set down tonight?",
        "Who do you miss, and what do you miss about them?",
        "What surprised you today?",
        "What would make tomorrow great?",
        "What are you curious about lately?",
        "Describe the view from where you're sitting.",
        "What is a kindness you gave or received?",
        "What did you do today just for yourself?",
        "What do you want to let go of?",
        "What is one thing you'd like to do more often?",
        "Write a letter to someone you'll never send.",
        "What has been on repeat in your head today?",
        "What is a memory this time of year brings back?",
        "What does rest look like for you right now?",
        "What made today different from yesterday?",
        "What would you like to remember about the people around you?",
        "What did your body tell you today?",
        "Finish this sentence: Lately I've been…",
        "What is something you're still figuring out?"
    ]

    public static func prompt(for date: Date, calendar: Calendar = .current) -> String {
        let day = calendar.ordinality(of: .day, in: .era, for: date) ?? 0
        return all[day % all.count]
    }
}
