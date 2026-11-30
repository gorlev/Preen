# Accessibility

Preen is built from standard SwiftUI and AppKit parts (lists, forms, toolbars, menus,
sheets), so most of what macOS offers for accessibility works without extra code. This
page lists what Preen adds on top, how to check it, and what is still missing.

## What is supported

**VoiceOver**

- Every list row is one VoiceOver item with the facts you would read on screen:
  Library apps ("Pixel Arcade, 1.6.2 · 61,8 MB, Installed"), source apps, devices
  (name, system, connection, "Offline"), device apps (including "Installed with Preen"),
  certificates (name, "Default", status such as "3 days left"), install records and
  widget rows.
- Sidebar counts say what they count ("Devices, 2 devices connected") instead of a bare
  number.
- Icon-only buttons have a name and a tooltip; remove buttons in lists name the item they
  remove. Decorative symbols (device and account artwork, status symbols that repeat the
  text next to them) are hidden.
- Progress indicators have a name or are read together with the text beside them; the
  Activity toolbar button reports the overall progress as a percentage.
- Detail page titles, source titles, the Activity popover title and the signing guide's
  section titles are headings, so the VoiceOver rotor can jump between them.
- Screenshot thumbnails and the large screenshot viewer are labelled "Screenshot 1",
  "Screenshot 2" and so on; featured apps are buttons named after the app; news items
  that open a web page are links.

**Colour**

- No state is shown by colour alone. Expired and expiring certificates and installs,
  connection state, pairing state and job results all carry a word or a symbol, and an
  Info.plist key whose value does not fit its type shows a warning symbol.
- All text uses the system's semantic colours, so Increase Contrast, Reduce Transparency
  and Dark Mode apply everywhere. No text is smaller than 10 points.

**Keyboard**

- Every command is in the menu bar, most with a shortcut (see the File, View, Window and
  Help menus). Window > Show Activity opens the downloads popover.
- Every sheet has a default button (Return) and closes with Escape.
- Delete removes the selected Library app or certificate (after a confirmation) and the
  selected source in the sidebar (with Undo).
- The screenshot viewer steps through pictures with the left and right arrow keys.
- Option-Command-F focuses the search field of the current list.

**Motion**

- Preen has no custom animations; the system's own transitions follow Reduce Motion.

## How to test

**VoiceOver**

1. Turn VoiceOver on with Command-F5.
2. Move through the sidebar, the list and the detail pane with VO-Arrow keys (VO is
   Control-Option). Each row should be read once, with its status.
3. Open the rotor with VO-U and check the Headings and Buttons lists: every button
   should have a meaningful name.
4. Open each sheet (File menu) and check that Return and Escape do what the buttons say.

**Accessibility Inspector**

1. Open Xcode > Open Developer Tool > Accessibility Inspector.
2. Choose Preen as the target and use the pointer to inspect rows, toolbar items and
   badges. Look at Label, Value and Traits.
3. Run Audit to list elements without a label, low-contrast text and clipped text.

**Snapshot mode**

The screenshot mode in [DEVELOPMENT.md](DEVELOPMENT.md) opens any page with sample data,
which is a quick way to check a page with VoiceOver or Accessibility Inspector without
real devices or accounts.

## Known gaps

- Context-menu-only actions (Forget Record on an install, Copy Source Address) need
  VO-Shift-M or a right click; they have no menu bar command.
- The free and paid account table in the signing guide is read cell by cell.
- The device log is a long run of text lines; there is no rotor to jump between errors.
- Remove buttons in the Info.plist editor are all named "Remove"; the key field next to
  each one gives the context.
- So far the labels were checked by reading the accessibility tree, not in a long
  VoiceOver session; reports from VoiceOver users are welcome.
