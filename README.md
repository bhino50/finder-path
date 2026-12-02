# FinderPath

**See and copy your current Finder folder path from the macOS menu bar. A separate Linux sibling is available at [finderpath-linux](https://github.com/bhino50/finderpath-linux).**

[![CI](https://github.com/bhino50/finder-path/actions/workflows/ci.yml/badge.svg)](https://github.com/bhino50/finder-path/actions/workflows/ci.yml)
[![CodeQL](https://github.com/bhino50/finder-path/actions/workflows/codeql.yml/badge.svg)](https://github.com/bhino50/finder-path/actions/workflows/codeql.yml)
[![Latest release](https://img.shields.io/github/v/release/bhino50/finder-path?display_name=tag&sort=semver)](https://github.com/bhino50/finder-path/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/bhino50/finder-path/total?logo=github)](https://github.com/bhino50/finder-path/releases)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6.2%2B-orange?logo=swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)

---

## What it does

FinderPath sits in your menu bar and shows the POSIX path of the frontmost Finder window. Click the icon to copy the path, open the folder in cmux, Ghostty, or Terminal, launch a CLI agent (Codex, Claude, Hermes) right there, or pop open a clean **Connect to Server** window to SSH into your machines — including your Tailscale devices — no more hunting through Finder or typing paths by hand.

For Linux desktops, use the separate [finderpath-linux](https://github.com/bhino50/finderpath-linux) sibling. Its one-file installer provides copy path, copy `cd`, terminal/Ghostty/cmux launchers, Codex/Claude/Hermes launchers, SSH, Tailscale parsing, file-manager hooks, dependency bootstrap, and an optional tray app.

---

## Features

- **Menu bar path display** — path header at the top of the menu (on by default; can be hidden in Settings)
- **Copy Path** — copies the full POSIX path to the clipboard
- **Copy cd Command** — copies a shell-safe `cd '/path/to/folder/'` command, ready to paste (single quotes by default; choose double quotes under Settings > Terminals)
- **Recent Paths** — the last 10 folders FinderPath saw, each with the full action set: copy the path or `cd` command, open it in cmux, Ghostty, or Terminal, launch Codex, Claude, or Hermes there, start a built-in terminal, or reveal it in Finder. The submenu honors your copy and launcher visibility settings. Only folders you actually had open in a Finder window are remembered, the list survives a restart, and **Clear Recent Paths** wipes it.
- **Open in cmux / Ghostty** — your primary launchers, listed first among the open actions (just below Copy Path and Copy cd Command); open the current Finder folder in cmux or a new Ghostty window
- **Open in Terminal** — opens Terminal.app in the current Finder folder
- **Open with Codex / Claude / Hermes** — launches optional CLI agents in a new Terminal session at the current folder
- **Mini terminals** — cmux-style terminal sessions built into the menu bar. A homegrown terminal emulator (no third-party dependencies) runs real shells, so you can use `git`, `ssh`, `vim`, `htop`, or CLI agents in FinderPath. Sessions keep running in the background while the app is open and restore their name and last known local shell directory after a normal quit. Use ⌘A and ⌘C to copy the active terminal’s retained output. Left-click shows them in a **Terminals** menu section with **New Terminal Here**; right-click opens the movable, edge-resizable terminal window directly. Switch sessions with the tab strip, or unpin the window to return it to a menu-bar popover. Hold Option before opening the path menu to launch Codex, Claude, or Hermes inside FinderPath Terminal instead of an external terminal.
- **Connect to Server** — a clean window (modeled on macOS Terminal's New Remote Connection) for SSH-ing to your machines. Lists all of your **Tailscale** devices live by default, with a "Show all" toggle when you want a Linux-only view, shows VPN status with a Connect/Disconnect button, and keeps a curated list of your own servers you manage with +/−. Runs the session in Ghostty or Terminal.
- **Shortcut action URLs** — `finderpath://connect` opens FinderPath's connection window. Trusted keyboard tools like Karabiner can also use `finderpath://open-ghostty` and `finderpath://open-cmux` after you opt in to terminal-app launch URLs in Settings
- **Check for Updates** — pulls the latest GitHub Release and, when it includes a direct `.zip` or `.dmg`, verifies, installs, and relaunches the new version in place
- **Configurable Settings** — toggle menu items (including Recent Paths); choose path display style (full, `~`-abbreviated, compact); adjust header width, font size, and truncation mode; pick menu bar icon and optional short title; set `cd` quoting style; choose the SSH terminal; configure agent executable paths, the update source URL, and trusted shortcut URL launches; toggle the Terminals section and right-click behavior, and set the mini-terminal font size, scrollback limit, and shell override

---

## Screenshots

| Menu bar actions | Remote connections |
| --- | --- |
| <img src="docs/screenshots/finderpath-menu.png" alt="FinderPath menu showing the current Finder path and quick actions" width="380"> | <img src="docs/screenshots/connect-to-server.png" alt="FinderPath Connect to Server window showing Tailscale devices and saved servers" width="460"> |
| Copy a path or `cd` command, launch tools and agents, or open a built-in terminal without leaving Finder. | Browse Tailscale devices and saved SSH servers, then choose Ghostty or macOS Terminal for the connection. |

The screenshots use fictional example paths, device names, usernames, and IP addresses.

---

## Quick Start

### Get the latest source

Download the source ZIP, unpack it, and follow **Build from Source** below. FinderPath runs in the macOS menu bar. [Download the source ZIP](https://github.com/bhino50/finder-path/archive/refs/heads/main.zip)

Prebuilt macOS releases have their own version numbers. To install a prebuilt release, open its DMG, drag FinderPath to Applications, and launch it. [Prebuilt releases](https://github.com/bhino50/finder-path/releases)

### First launch (Gatekeeper)

The current GitHub release is Developer ID signed and Apple-notarized, so it should open normally after you drag it to Applications. If macOS still blocks launch, delete the app and download the latest release again.

Older downloads and local source builds may be ad-hoc signed. If macOS blocks one of those copies, you can allow it once:

- **macOS 13–14 (Ventura / Sonoma):** right-click (or Control-click) `FinderPath.app` → **Open**, then click **Open** in the dialog.
- **macOS 15+ (Sequoia):** double-click `FinderPath.app` once (it gets blocked), then open **System Settings → Privacy & Security**, scroll to the *"FinderPath was blocked…"* message, click **Open Anyway**, and confirm with **Open**.

Prefer not to bypass Gatekeeper for a local build? Review the native Swift source, then sign it with your own Apple Developer identity.

### Build from Source

Requirements: macOS 13+ and Xcode 26 or later (Swift 6.2+). The no-Xcode script below needs only the Command Line Tools, also with Swift 6.2 or later.

**From a source ZIP.** Unpack the archive and locate the folder containing `FinderPath.xcodeproj` and `script/`. Replace the example folder name below with its actual name. Keep the double quotes if the path contains spaces. The Command Line Tools build uses ad-hoc signing and runs without a Git checkout, Apple Developer account, or publisher credentials.

```bash
cd "$HOME/Downloads/FinderPath Source"
./script/run_no_xcode.sh build
./script/run_no_xcode.sh
```

The first command after `cd` verifies the build. The second launches it. If another copy of FinderPath is running, finish any active terminal work and quit that copy before launching the development build.

**From Git.** Clone the repository and open the Xcode project.

```bash
git clone https://github.com/bhino50/finder-path.git
cd finder-path
open FinderPath.xcodeproj   # then press Run in Xcode
```

Or build and launch from the terminal:

```bash
./script/build_and_run.sh
```

Use `./script/build_and_run.sh build` to compile and verify the development
bundle without launching it. Both build scripts accept `--help` and reject
unknown arguments before stopping a running development app.

No Xcode IDE? Build and run with only the Command Line Tools (`xcode-select --install`) — no `.xcodeproj`, no `xcodebuild`. This compiles the Swift sources with `swiftc` and assembles the `.app` by hand:

```bash
./script/run_no_xcode.sh          # build + launch
./script/run_no_xcode.sh build    # build only
```

### Linux sibling

Download and run the one-file Linux installer:

```bash
curl -fL -o finderpath-linux-installer.sh \
  https://github.com/bhino50/finderpath-linux/releases/latest/download/finderpath-linux-installer.sh
chmod +x finderpath-linux-installer.sh
./finderpath-linux-installer.sh --yes
```

See [bhino50/finderpath-linux](https://github.com/bhino50/finderpath-linux) for Linux-specific source install notes, file-manager integrations, and validation commands.

---

## Settings

Open Settings from the menu (or press `⌘,` while the menu is open) to configure:

| Section | Options |
|---------|---------|
| General | Launch at login; allow `finderpath://open-ghostty` and `finderpath://open-cmux` shortcut URLs |
| Menu Items | Toggle visibility of each menu action |
| Appearance | Path header title, style, truncation, width and font size, menu bar symbol and optional short title |
| Terminals | `cd` quoting style, show/hide the session section, right-click behavior, hover quick-pick, font size, scrollback limit, shell override, and optional Option-as-Meta input |
| Connections | SSH terminal choice and a button to open Connect to Server |
| Agents | Codex, Claude, and Hermes executable paths, availability checks and the option to hide unavailable agents |
| Updates | Installed version, update manifest URL (GitHub Releases by default), manual Check Now |

### Local data

The release app saves recent folders in `~/Library/Application Support/FinderPath/recent-paths.json` and terminal names and working directories in `terminal-sessions.json` in the same folder. Development builds use `~/Library/Application Support/FinderPathDev/`. The release and development apps keep settings, configured executable paths and manually saved SSH targets in separate macOS preferences domains. Their files are `~/Library/Preferences/io.github.bhino50.FinderPath.plist` and `~/Library/Preferences/io.github.bhino50.FinderPathDev.plist`, respectively. Built-in terminal scrollback lives in memory. A shell running inside FinderPath can write its own history according to that shell’s configuration.

---

## Permissions

FinderPath uses Apple Events only for these integrations, with macOS prompting when each one is first used:

- **Finder** — reads the path of the frontmost Finder window via AppleScript
- **Terminal** — runs Codex, Claude, and Hermes launches, and SSH connections when Settings > Connections is set to macOS Terminal, through Terminal's AppleScript `do script`

**Open in Terminal** and Ghostty are opened through Launch Services, cmux is launched as a direct process, and Option-held agent launches run in FinderPath's built-in terminal. None of these use Apple Events from FinderPath.

To review or re-grant permissions: System Settings > Privacy & Security > Automation > FinderPath.

If Finder access is denied, the path header reads **Finder access needed** and the menu adds **Allow Finder Access in System Settings…**, which opens the Automation pane. Other Finder failures, such as a stalled Finder, appear in the path header as `Finder AppleScript error: …`.

---

## Updates

`Check for Updates...` reads the latest GitHub Release from `https://api.github.com/repos/bhino50/finder-path/releases/latest`, strips the leading `v` from the tag (`v1.2` → `1.2`), and compares it to the installed `CFBundleShortVersionString`. If a newer release includes a direct `.zip` or `.dmg`, FinderPath offers **Install and Relaunch**. It downloads the archive to a temporary directory, extracts `FinderPath.app`, verifies the bundle identifier, version, pinned Developer ID team, and Gatekeeper assessment, then replaces the running copy and relaunches it. If no direct archive is available, **Download** opens the manifest's download or release URL in your browser. After an install attempt, browser recovery is available only for an operational download failure; rejected or unverified packages fail closed. The source URL is editable under Settings > Updates.

The parser also accepts a plain JSON manifest if you point the URL elsewhere:

```json
{
  "version": "1.4",
  "downloadURL": "https://example.com/FinderPath-1.4.dmg",
  "notes": "Release notes."
}
```

To ship a new version:

1. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the Xcode project. The package script reads `MARKETING_VERSION` from the project file.
2. Run `./script/package_release.sh` with `DEVELOPER_ID` and notarization
   credentials (`NOTARY_PROFILE`, or `NOTARY_KEY` + `NOTARY_KEY_ID` as shown
   below). Only a notarized run emits `dist/FinderPath-$VERSION.dmg` and
   `dist/FinderPath-$VERSION-macOS13-notarized.zip` and updates
   `download-site/version.json`, after both pass notarization, stapling,
   signature validation, and Gatekeeper. Other modes emit an unmistakably
   named `NOT-FOR-PUBLIC-RELEASE` artifact and leave the public manifest
   untouched.
3. Tag the commit and publish a GitHub Release with both artifacts attached:

   ```bash
   gh release create v1.4 \
     dist/FinderPath-1.4.dmg dist/FinderPath-1.4-macOS13-notarized.zip \
     --title "FinderPath 1.4" --notes "Release notes for this version."
   ```

   Existing installs hit `Check for Updates...` and install the new version,
   preferring the notarized ZIP.

---

## Building and Packaging

Any developer can sign a local build with their own signing identity in Xcode. Official public packages use the upstream project's Developer ID Application certificate and Apple notarization. Apple’s certificate identifies the publisher and its team, and that identity is visible in a distributed signature. FinderPath verifies the upstream team when installing an in-app update.

```bash
# Debug build + run
./script/build_and_run.sh

# Fast dependency-free logic tests
./script/test_logic.sh

# Local-test DMG (ad-hoc signed, for personal use)
./script/package_release.sh

# Signed + notarized release (requires Apple Developer account)
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="YOUR_NOTARY_PROFILE" \
./script/package_release.sh
```

You can also authenticate notarization with an existing App Store Connect API
key instead of a Keychain profile:

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" \
NOTARY_KEY="$HOME/.appstoreconnect/private_keys/AuthKey_KEYID.p8" \
NOTARY_KEY_ID="KEYID" \
NOTARY_ISSUER="00000000-0000-0000-0000-000000000000" \
./script/package_release.sh
```

Omit `NOTARY_ISSUER` only for an individual API key. Never commit the `.p8`
private key.

See the `script/` folder for full details. For Developer ID signing and notarization setup, store your credentials once with `xcrun notarytool store-credentials` before running the release script.

---

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Bug reports and pull requests are welcome.

---

## License

MIT — see [LICENSE](LICENSE).
