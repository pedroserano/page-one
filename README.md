# Page One

A journal for iPhone, iPad and Mac that keeps every entry as a plain Markdown file, with photos as ordinary files, in a folder you choose (iCloud Drive, on device, or an Obsidian vault). Imports Day One JSON exports.

## Layout

| Path | What it is |
| --- | --- |
| `PageOneCore/` | Swift package: file format, journal folder store, Day One importer, zip reader, search. No third-party dependencies. |
| `PageOne/` | SwiftUI multiplatform app (iOS/iPadOS 18+, macOS 15+), App Intents for Shortcuts and Siri, Spotlight indexing. |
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

### Turning on "Use iCloud Drive"

Picking any folder inside iCloud Drive already syncs. To get the one-tap "Use iCloud Drive" button (the app's own `iCloud Drive/Page One` folder), sign the app with your team and either set `CODE_SIGN_ENTITLEMENTS = Config/PageOne-iCloud.entitlements` or add the iCloud capability (iCloud Documents, container `iCloud.app.pageone.journal`). `Config/PageOne-Info.plist` already names the folder "Page One" in Files and Finder.

### Running the Mac app without a team

```bash
xcodebuild -project PageOne.xcodeproj -scheme PageOne -destination 'platform=macOS' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -derivedDataPath build/dd build && open "build/dd/Build/Products/Debug/Page One.app"
```

Next (see the PRD):

- SQLite FTS5 index for large journals; calendar, map and media views.
- Location and weather capture for new entries; app lock (Face ID).
- Import preview (map/skip journals) in the UI; streamed JSON parsing for very large exports.
- Widgets, Control Center controls, templates and prompts, reminders, PDF export.
