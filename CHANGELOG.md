# Changelog

## Unreleased

- `Stream_Step_Result`, `Buffered_Source` and `Probe_Result` no longer give `Length` a default. With one the
  types were definite, and GNAT sized each returned result for the largest length there could be: every inflate
  step reserved a 2 GiB secondary-stack block. It was never touched, but it counted against any memory ceiling (a
  reader of many chapters held 4.5 GB of address space for 350 MB of data). Code that declared one of these
  without a value must now give the length or an initial value.

- The toolbar ends in a search field. Click it or press Ctrl+F and type to show only the
  entries whose names match; Escape clears the filter, and a second Escape leaves the field.

- The window is laid out as files' is. The toolbar is one row of picture buttons (back, forward, up, then open,
  new, reload, add, save, extract, verify, preview), each lit under the pointer and named by a tooltip once the
  pointer has rested. The path bar stands beside them, and a click on one of its folders shows that folder. The
  bottom bar starts with a view switcher of three pictures (rows, icons, details). Buttons that do not fit a
  narrow window fold into the menu button.
- An archive larger than one mebibyte did not open ("archive operation failed"): opening used the preview's input
  limit. Archives up to 256 MiB are opened, as the readers always allowed.
- A folder stored as its own entry (`Documents/`), as `zip` writes one, was listed as "unnamed"; it has its name.
- Entries show the icon of their kind, the ones files draws: a folder, or a page with an archive's zip, a note
  for sound, a table for a spreadsheet. They were plain coloured squares.
- The icon views no longer shade every other cell (a checkerboard); only the details view shades alternate rows.
- The view's name above the entries, the second "Preview" heading and the path bar's name in an empty window are
  gone, and the toolbar starts at the window's edge.

## 0.1.2 - 2026-12-14

- Screen-reader support (Orca, Narrator, VoiceOver): the toolbar, the file list, the status bar, menus and dialog
  fields are announced, and a screen reader can use them.
- On a Windows PC with an AMD Radeon graphics chip archive opened an empty window: guikit now asks for the Vulkan
  version it uses and orders drawing after the screen image is handed over.
- A start-up that draws its first frame late, or an empty first picture, is described in `archive.log`.

## 0.1.1 - 2026-12-14

- CI also builds, tests and packages archive on Intel Macs (`macos-x86_64`: an archive and a `.dmg`), so a
  release carries both Mac downloads. That runner has no Metal device, so the live window is drawn on Apple
  silicon only; the Intel `.dmg`'s app is checked to start.

## 0.1.0 - 2026-12-13

- Added the initial `archive` application crate and `archive_tests` tooling crate.
- Added format-neutral archive model, command model, settings facade, localization facade, and snapshot surfaces.
- Added TAR, TAR.GZ, gzip, ZIP stored, and ZIP DEFLATE read/write foundations.
- Added extraction, verification, preview, stale-event, queue, source-monitoring, and temporary-resource tests.
- Added Ada `check_all`, fixture manifest validation, release-report smoke tooling, and CI delegation.
- Added download packages and installers: CI packages the release build for Linux (archive, `.deb`, `.rpm`),
  Windows (zip, Inno Setup installer) and macOS on Apple silicon (archive, `.dmg`), and a `v*` tag publishes them
  as a GitHub release; `tests/bin/package_installers` builds the installers through `project_tools`.
- Added archive's icon (`share/icons/hicolor/scalable/apps/archive.svg`): the window shows it, `archive.exe`
  carries it, the `.app` and installers show the `.ico`/`.icns` made by `tests/bin/make_icons`, and `check_all`
  fails when those differ from the SVG.
- Added a Linux desktop entry offering archive for the archive types it opens.
- archive writes startup failures, a missing font and crashes to `archive/archive.log` in the system's log folder.
- On Windows archive is linked for the GUI subsystem, so no console window opens beside it; started from a shell,
  it writes to that shell's console.
- archive handles text as files does: its catalogue is translated into Danish, German, Dutch, Finnish, French,
  Italian, Norwegian Bokmål, Swedish, Spanish, Portuguese, Hebrew, Yiddish, Arabic, Persian and Urdu
  (`share/locales/archive-<locale>.catalog`, with CLDR's date names for 188 more locales), in the locale LC_ALL,
  LC_MESSAGES or LANG names, falling back from region to language to English; `--help` and the window included.
  Sizes and modified times are written in the locale's words and digits (humanize, i18n), a details view shows
  the modified time, names are filtered with full Unicode case folding over NFC, the path field edits at a caret,
  copies reach the system clipboard and Ctrl+V pastes, and an Arabic, Persian, Urdu, Hebrew or Yiddish interface
  is drawn mirrored. The translations are machine-made and unreviewed.
- The packages carry the three i18n data sets archive reads (formats, units, normalization: 64 MB of the 313 MB
  tree); `tools/i18n_bundle` bundles exactly those.
