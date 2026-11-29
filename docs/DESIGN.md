# Preen design plan

## Archetype

A single main window with a sidebar, a list column and a detail column
(`NavigationSplitView`, three columns), plus the standard Settings window and a
separate Signing Guide window that can stay open next to Xcode or Keychain
Access while the user follows it.

## Information architecture

Sidebar, two levels at most:

| Section | Rows | List column | Detail column |
|---|---|---|---|
| (none) | Library | Downloaded and imported apps | App info, Install…, Show in Finder |
| Sources | All Apps, then one row per source | Apps of the selection | App info, versions, Sign & Install…, Download |
| Signing | Certificates, Devices | Imported identities / visible devices | Identity or device details and actions |

Badges on sidebar rows: Certificates shows how many identities are expired or
expiring, Devices shows how many devices are connected.

Install, download and pairing progress lives in an Activity button at the
trailing edge of the toolbar (a popover, like Safari's downloads). It appears
only while there are jobs. The Dock icon shows the number of running jobs.

## Command map

| Command | Menu | Shortcut |
|---|---|---|
| Add Source… | File | ⌘N |
| Import IPA… | File | ⌘O |
| Import Certificate… | File | ⇧⌘O |
| Add Device… | File | ⇧⌘N |
| Library / All Apps / Certificates / Devices | View | ⌘1 – ⌘4 |
| Refresh (sources or devices) | View | ⌘R |
| Show/Hide Sidebar | View | ⌃⌘S |
| Remove selection | Edit › Delete | ⌫ |
| Signing Guide | Help | — |
| Settings… | Preen | ⌘, |

Every list row also has a context menu with the same actions.

## Empty states

- Library: "No apps yet", buttons Import IPA… and Browse Sources.
- Sources: "No sources", button Add Source….
- Certificates: "No certificates", buttons Import Certificate… and Signing Guide.
- Devices: "No devices", button Add Device….
- Detail column with nothing selected: a short hint naming what to select.

## Feeling

Confident: the user always sees which identity and which device an install will
use, every long task shows determinate progress where possible, and removals
that delete files ask first while removals that are cheap to redo offer Undo.
