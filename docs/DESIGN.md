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
| Tweaks | One row per tweak repository; hidden without one | Free tweaks of the repository | Tweak info, what comes with it, Add to App… |
| Signing | Certificates, Devices | Imported identities / visible devices | Identity or device details and actions |

Badges on sidebar rows: Certificates shows how many identities are expired or
expiring, Devices shows how many devices are connected.

Install, download and pairing progress lives in an Activity button at the
trailing edge of the toolbar (a popover, like Safari's downloads). It appears
only while there are jobs. The Dock icon shows the number of running jobs.

## Menu bar and Dock

Preen is useful while nobody looks at it (update checks, automatic refresh), so its home is
the menu bar. The icon shows the number of waiting updates; the panel lists running jobs,
updates and upcoming refreshes, and starts an update in one click. The Dock icon is there only
while a window is open (Settings can make it permanent or remove it), because an icon that
stays invites people to quit an app that should keep running. At login Preen opens no window.

## Command map

| Command | Menu | Shortcut |
|---|---|---|
| Add Source… | File | ⌘N |
| Import IPA… | File | ⌘O |
| Import Certificate… | File | ⇧⌘O |
| Add Device… | File | ⇧⌘N |
| Library / All Apps / Certificates / Devices | View | ⌘1 – ⌘4 |
| Refresh (sources or devices) | View | ⌘R |
| Update All Apps / Refresh All Signatures | View | — |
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

## Two ways to sign

Preen signs in one of two ways, and everything else follows from that choice:

| | Apple ID | Own certificate |
|---|---|---|
| For | Anyone with an Apple ID, no developer membership needed | Members of the Apple Developer Program |
| What the user provides | Apple ID, password once, a two-factor code | A .p12 and a .mobileprovision |
| What Preen does | Registers the device, creates the App ID, certificate and profile | Uses the files as they are |
| Lifetime | 7 days with a free account (renewed automatically), 1 year with a paid one | The profile's own expiry |

- The sidebar has one **Signing** page. It lists Apple accounts and imported
  certificates in two sections; its + menu offers "Sign In with Apple ID…" and
  "Import Certificate…". Its empty state explains the two paths in two lines,
  each with its button.
- The install sheet's Signature picker lists the signed-in Apple ID first, then
  certificates, then ad hoc and "keep signature". With nothing set up yet, it
  shows the same two buttons as the empty state instead of a picker.
- The password is sent to Apple only and kept in the Keychain, so Preen can sign
  in again by itself to renew apps; a code is needed only when Apple asks.
- Free-account limits (3 apps per device, 10 App IDs per 7 days) appear on the
  account page as plain counts, and errors about them say what to do.

## Installing and the Library

- The install sheet shows what changes from one install to the next: the app,
  its version, the device, and one line that says what will happen. Everything
  that usually stays the same is under Options, whose closed row names the
  signature in use.
- The button says what it does: Update, Install or Install Separately.
- Updating the copy on the device and keeping its data is the default. A second
  copy, or removing the first one, is a choice the user makes.
- An app's Library page starts with its installs, one row per device with the
  date its signature runs out. Orange means that nothing will renew it in time.
  Actions are in the row's menu, and facts about the file are under Details.
