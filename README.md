# Page One

A journal for iPhone, iPad and Mac that keeps every entry as a plain Markdown file, with photos as ordinary files, in a folder you choose (iCloud Drive, on device, or an Obsidian vault). Imports Day One JSON exports.

## Layout

| Path | What it is |
| --- | --- |
| `PageOneCore/` | Swift package: file format, journal folder store, Day One importer, zip reader, search. No third-party dependencies. |
| `PageOne/` | SwiftUI multiplatform app (iOS/iPadOS 18+, macOS 15+), App Intents for Shortcuts and Siri, Spotlight indexing. |
| `PageOneCore/Sources/pageone` | `pageone` command-line tool and MCP server (`PageOneTools`), modelled on Day One's `dayone2`. |
| `PageOne.xcodeproj` | Xcode project; the `PageOne` folder is a synchronized group, so new files are picked up automatically. |
| `FORMAT.md` | The on-disk format, so the files stay readable without the app. |

## Build and test

```bash
cd PageOneCore && swift test
```

```bash
xcodebuild -project PageOne.xcodeproj -scheme PageOne -destination 'generic/platform=iOS Simulator' build
```

```bash
xcodebuild -project PageOne.xcodeproj -scheme PageOne -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```

To run on a device or a signed Mac build, open the project in Xcode and pick your team under Signing & Capabilities. The bundle id is `app.pageone.journal`.

## Status

Done (Foundation phase + first app shell):

- Entry format with YAML front matter; unknown keys preserved byte for byte; files without front matter load with a stable id.
- Journal folder store: save, move between journals, attachments, trash, coordinated writes.
- Day One JSON zip import: entries, photos/videos/audio/PDFs, tags, star, pin, location, weather, time zones, extra Day One fields under `dayone:`; idempotent re-import; report saved to `.pageone/`.
- App: folder onboarding, journals sidebar, month-grouped timeline with thumbnails, search, starred, On This Day, editor with autosave, photo picker, Day One import with progress and report.
- Shortcuts / Siri: Create Entry, Append to Today, Find Entries, On This Day, Random Entry, Delete Entry, plus App Shortcuts phrases; opt-in Spotlight indexing linked to the entry entity.

- Sync: the folder is watched (FSEvents on Mac, file presenters on iPhone/iPad) so edits from Obsidian, Finder or other devices show up; iCloud placeholders are downloaded on demand, with an optional "keep everything downloaded".
- Conflicts: iCloud conflict versions are saved as `… (conflict <device> <date>).md` beside the entry; sync-app copies that reuse an entry's id are detected too. A Conflicts view lets you compare and keep either version; the loser goes to the journal's `.trash`.

- New entries: open ready to type, pick up location (and weather, with WeatherKit) a few seconds later, get their title in the file name, and are discarded if left empty.
- App lock: Face ID / Touch ID / passcode on open and when returning; entries hidden in the app switcher.
- Browse: calendar (entries per day in their own time zone, write for a past day), map of entry places, media grid.
- Day One import preview: pick which journals to import, rename them, choose whether to update changed entries.

### Weather

Weather comes from WeatherKit, which needs a signed build with the WeatherKit capability (and the App ID enabled for WeatherKit in your developer account). Without it, entries still get their location.

### Turning on "Use iCloud Drive"

Picking any folder inside iCloud Drive already syncs. To get the one-tap "Use iCloud Drive" button (the app's own `iCloud Drive/Page One` folder), sign the app with your team and either set `CODE_SIGN_ENTITLEMENTS = Config/PageOne-iCloud.entitlements` or add the iCloud capability (iCloud Documents, container `iCloud.app.pageone.journal`). `Config/PageOne-Info.plist` already names the folder "Page One" in Files and Finder.

### Running the Mac app without a team

```bash
xcodebuild -project PageOne.xcodeproj -scheme PageOne -destination 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS=Config/PageOne-macOS-unsigned.entitlements -derivedDataPath build/dd build && open "build/dd/Build/Products/Debug/Page One.app"
```

### Also built

- Look and feel: Day One–style three columns — sidebar with Today, More, On This Day, coloured journal chips with counts, Trash and Settings; a list / media / map / calendar switcher; a continuously scrolling photo calendar; an entry pane with the date and time on top, a big title, and a bottom bar (journal, word count, place, tags, attachments, formatting).
- Writing: formatting bar and shortcuts (⌘B, ⌘I, ⌘K), reading view, templates (in `Templates/`), daily prompts, audio notes with on-device transcription, files and PDFs, document scanning (iPhone/iPad), Apple Journaling Suggestions (iPhone).
- Organising: pin and star, saved searches and filters (tags, media, date), journal colours and icons, Trash with restore (emptied after 30 days), full-text search (SQLite FTS5, kept in Caches).
- Habits: streaks, year stats, daily reminder, On This Day notifications.
- Export: PDF book, Markdown + media, Day One JSON (round-trips into Day One and back).
- Mac: menu bar quick entry, entries in their own windows, File > Import/Export.
- Extensions: Home/Lock Screen widgets (New Entry, On This Day, Streak), a Control Center button, and a share extension (iPhone/iPad).
- Text colour and highlight colour (written as `<span style="color:…">` / `<mark style="background:…">`, which Obsidian also renders), video recording, and Add Media from Today (needs the Photos permission).
- App icon: a white bookmark on a blue tile; `Config/make_icon.swift` draws it, rerun to change it.

### Command line and AI assistants

`pageone` works on the same folder as the app (`--folder`, `PAGEONE_FOLDER`, or `pageone config set-folder`):

```bash
cd PageOneCore && swift run pageone --help
swift run pageone new "Walked to the lake" -t outdoors -j Journal
swift run pageone search lake --json
```

`pageone mcp` runs a Model Context Protocol server on stdio (add `--read-only` to block writes), so an assistant such as Claude can search, read and add entries. Example config:

```json
{ "mcpServers": { "pageone": { "command": "/path/to/pageone", "args": ["--folder", "/path/to/Journals", "mcp"] } } }
```

### Folders, speed and syncing

Page One does not run its own sync. The folder (iCloud Drive by default, or any folder you pick) is the source of truth, and the bottom left of the sidebar shows where it is; click it to open it in Finder or Files. The app rescans when it becomes active and when the folder changes.

To keep launches fast, a per-folder index (entry metadata, with each file's size and modified time) is kept in Caches. On launch the list appears from the index at once and only new or changed files are read. If the folder can't be reached (moved, permission revoked, offline) the app says so and keeps what it has instead of showing an empty journal. The index and the search database are safe to delete; they rebuild.

The index is also shared through the folder (`.pageone/index/`, one compressed file per journal and year, written in one piece), so a device that has never opened the journal starts from it instead of reading every file. Entries are still checked against each file's size and modified time before they're trusted, and a missing, stale or damaged shard just means those files are read again.

Per-journal settings (description, colour, icon, sort order, which views it shows in, default template, conceal content) live in `.pageone/journals.json`; the dragged order of journals in `.pageone/journal-order.json`.

### Signing notes

Widgets and the share extension share data with the app through the App Group `group.app.pageone.journal`. On a Mac, App Groups need a provisioning profile, so local builds without a team use `Config/PageOne-macOS-unsigned.entitlements` (see the build command above) and Mac widgets show placeholder data until you sign with your team. Weather (WeatherKit), the one-tap iCloud folder and Journaling Suggestions also need capabilities enabled for your team.

Later (per the PRD): on-device AI, activity and music metadata, Apple Watch, encrypted journals.
