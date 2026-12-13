# Installing archive

Each build offers installers as well as plain archives:

- **Linux:** `archive-VERSION-linux-x86_64.deb` (Debian, Ubuntu) or `.rpm`
  (Fedora, openSUSE). Install it with your package manager, e.g.
  `sudo apt install ./archive-VERSION-linux-x86_64.deb`; it pulls in GLFW and
  the Vulkan loader, puts the program in `/opt/archive` with `archive` on your
  PATH, and adds Archive to the applications menu with its icon, offered for
  the archive types it opens (ZIP, TAR, gzip, 7z, bzip2, XZ, Zstandard, CAB,
  CPIO, ISO images, AR and RAR).
- **Windows:** `archive-VERSION-windows-x86_64-setup.exe` installs it, for you
  alone or for everyone, with a Start menu entry and an uninstaller.
- **macOS:** `archive-VERSION-macos-arm64.dmg` (Apple silicon) or
  `macos-x86_64.dmg` (Intel). Drag Archive to Applications. It carries every library it needs, so Homebrew is not
  required.

None of them is signed by a paid certificate, so Windows and macOS ask once
before running a downloaded copy: on Windows choose "More info", then "Run
anyway"; on macOS open it, then choose "Open Anyway" under System Settings,
Privacy & Security.

The rest of this file is about the plain archive, which this file comes in:

- `bin/archive` (`bin\archive.exe` on Windows): the program.
- `share/`: the message catalogues, the locale data and the icon. Keep it next
  to `bin/`: the program looks for `share/` one level above its own folder.

Unpack it anywhere and start `bin/archive`, optionally with the archive to
open (`bin/archive ~/Downloads/sources.tar.gz`). Run `bin/archive --help`
for the options.

archive draws with Vulkan, so it needs a Vulkan driver for your graphics
card, and a font.

## Linux (x86_64)

Built on Ubuntu 24.04, so it needs glibc 2.39 or newer. Install GLFW, the
Vulkan loader and a font:

- Debian, Ubuntu: `sudo apt install libglfw3 libvulkan1 mesa-vulkan-drivers fonts-dejavu-core`
- Fedora: `sudo dnf install glfw vulkan-loader mesa-vulkan-drivers dejavu-sans-fonts`
- Arch: `sudo pacman -S glfw vulkan-icd-loader ttf-dejavu` plus your card's
  Vulkan driver

## Windows (x86_64)

GLFW and the other DLLs it needs are in `bin\`. The Vulkan loader
(`vulkan-1.dll`) comes with the graphics driver from AMD, Intel or NVIDIA;
update the driver if archive cannot open its window.

## macOS (Apple silicon or Intel)

Install the libraries from Homebrew: `brew install glfw vulkan-loader molten-vk`.
The program is not signed by an Apple developer ID, so macOS blocks a
downloaded copy. Clear the quarantine flag once, in the unpacked folder:

    xattr -dr com.apple.quarantine .

The Apple silicon build needs Homebrew in `/opt/homebrew`, the Intel build in
`/usr/local`: their default places.

## When something goes wrong

Started from a menu, archive has no terminal to report to. What goes wrong
-- no usable font, a window that could not be opened or kept, a crash -- is
written to a log file, made only when there is something in it:

- Linux: `~/.local/state/archive/archive.log` (under `$XDG_STATE_HOME` when
  that is set)
- macOS: `~/Library/Logs/archive/archive.log`, also listed in Console.app
- Windows: `%LOCALAPPDATA%\archive\archive.log`

Past 1 MiB it is moved aside to `archive.old.log`.
