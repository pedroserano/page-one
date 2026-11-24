# Page One file format (v1)

A Page One journal is a folder. Everything needed to read it is in plain files; the app keeps nothing else that matters.

```
<Journal folder>/
  Journal/                          one folder per journal
    2024/03/
      2024-03-14 0812 Morning walk.md
      attachments/
        2024-03-14-0812-1.heic
    .trash/                         deleted entries and their media
  Travel/
  .pageone/                         reports and caches; safe to delete
```

## Entry files

UTF-8 Markdown with YAML front matter. File names are `YYYY-MM-DD HHmm <title>.md`; renaming a file never breaks anything because identity is the `id` field.

```markdown
---
id: 7F3C2A1E9B4D4C0F8E2A6B5D1C3E9F70
date: 2024-03-14T08:12:00-07:00
timezone: America/Los_Angeles
modified: 2024-03-14T16:01:22Z
tags: [walk, family]
starred: true
pinned: true
location:
  name: Golden Gate Park
  locality: San Francisco
  region: California
  country: United States
  lat: 37.7694
  lon: -122.4862
weather:
  temp_c: 14
  conditions: Partly Cloudy
  code: partly-cloudy-day
  humidity: 0.81
  wind_kph: 9
source:
  app: Day One
  imported: 2026-11-23
dayone:
  device: iPhone
---

# Morning walk

Fog lifted just as we reached the bison paddock.

![](attachments/2024-03-14-0812-1.heic)
```

| Field | Required | Notes |
| --- | --- | --- |
| `id` | yes | Day One `uuid` is kept on import. Files without one get a stable id from their path until first saved. |
| `date` | yes | ISO 8601 with the entry's own UTC offset. |
| `timezone` | yes | IANA name; the date is shown in this zone. |
| `modified` | yes | ISO 8601 UTC. |
| `tags`, `starred`, `pinned` | no | `starred`/`pinned` written only when true. |
| `location`, `weather`, `source` | no | One-level maps. |
| anything else | no | Kept exactly as written (Obsidian `aliases`, `cssclass`, `dayone`, …). |

The journal is the top-level folder an entry lives in. Media sits in `attachments/` next to the entry and is linked with relative Markdown links: images and videos as `![](…)`, audio and PDFs as `[label](…)`.
