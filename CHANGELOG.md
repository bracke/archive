# Changelog

## 0.1.0-dev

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
