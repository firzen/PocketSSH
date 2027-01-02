<p align="center">
  <img src="macos/Assets/AppIcon.iconset/icon_128x128@2x.png" width="112" height="112" alt="PocketSSH app icon" />
</p>

<h1 align="center">PocketSSH</h1>
<p align="center"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>
<p align="center"><strong>SSH terminals, PostgreSQL, MySQL, Markdown notes and TOTP codes in one encrypted workspace.</strong></p>
<p align="center">
  <a href="https://pocketssh.github.io/">Official website</a> ·
  <a href="https://github.com/firzen/PocketSSH/releases/latest">Download for macOS and Android</a> ·
  <a href="https://github.com/firzen/PocketSSH/releases/download/v0.9.3-windows-preview.1/PocketSSH-0.9.3-windows-x64-portable-preview.1.zip">Windows portable preview</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#encrypted-sync">Encrypted sync</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

![PocketSSH for macOS and Android — check uptime over SSH, query orders in PostgreSQL, follow a Markdown checklist and generate TOTP codes](docs/pocketssh-banner.png)

## Your data, your keys

PocketSSH puts you in control of your data. Our goal is to let you view every saved key whenever you have your workspace data and encryption password, so you can reuse your keys when switching devices or moving to another service.

Your data stays on your device by default. You decide whether to sync and where to store it. You can use your own S3 bucket, Cloudflare R2 bucket or OneDrive account.

> **Before adding a TOTP account**, upgrade every syncing device to [0.8.0](https://github.com/firzen/PocketSSH/releases/tag/v0.8.0) or later. Older clients cannot open a workspace containing authenticator entries.

PocketSSH keeps the tools you use to run a service together. Group items by service, customer or environment, then open each in its own tab.

For example, a **Production** group might contain four items you use during an incident.

| Item | What you can do |
| --- | --- |
| **Markdown note** · Incident runbook | Find the health checks, copy a command and record what you find. |
| **Authenticator** · Admin console | Generate a time-based one-time password (TOTP) for sign-in, even offline. |
| **SSH host** · Bastion | Inspect logs in a terminal and transfer a diagnostic file. |
| **PostgreSQL connection** · Orders | Connect through the saved bastion, run a read-only query and export the displayed results as CSV. |

![Order service runbook open alongside tabs for the SSH bastion, PostgreSQL orders database and TOTP authenticator](docs/pocketssh-workspace.png)

*Workspace illustration · Copy commands and SQL from the runbook, switch tabs to check the service and orders, then use a TOTP code to sign in and verify the results.*

With sync enabled, you can write the runbook on your Mac and look it up on your phone. Open a new connection there when you need one. Live sessions, SQL drafts and query results stay on the device where you opened them.

| macOS · SSH connection | Encrypted sync |
| --- | --- |
| ![SSH connection setup](docs/screenshots/macos-connection.png) | ![Encrypted sync settings](docs/screenshots/macos-sync-settings.png) |

## Getting started

Choose a build from [GitHub Releases](https://github.com/firzen/PocketSSH/releases). Check the release notes for the features included in a particular build.

| Platform | Package |
| --- | --- |
| macOS 14 or later | Apple Silicon or Intel ZIP containing `PocketSSH.app`. Ad hoc signed and not notarized. |
| Android 8.0 or later | ARM64 APK signed with a debug certificate. Updates require the same package name and signing certificate. |
| Windows 11 x64 | [Portable preview ZIP](https://github.com/firzen/PocketSSH/releases/download/v0.9.3-windows-preview.1/PocketSSH-0.9.3-windows-x64-portable-preview.1.zip). Unsigned. Extract to a writable folder and keep the adjacent `Data` folder when updating. |

Check your download against the release’s `SHA256SUMS.txt`. On Android, keep the existing installation if an update reports a signature mismatch. Uninstalling can erase local data. The [Windows 11 x64 portable preview](https://github.com/firzen/PocketSSH/releases/tag/v0.9.3-windows-preview.1) is unsigned and still undergoing Windows validation.

1. Open **Workspace** and use **+** to create a group for a service you manage.
2. Add a **Markdown Note** with your usual checks. You can start here without a server or cloud account.
3. Add an **SSH host**. Verify its fingerprint against a trusted source on first connection.
4. If your database is private, add a **PostgreSQL** or **MySQL** connection and select the saved host under **SSH tunnel**.
5. Before adding an **Authenticator**, keep a separate way to sign in. If you sync, upgrade every device first. Older clients reject workspaces containing authenticator entries.

### Finding and switching items

Search matches group names, item names and note text. Groups sort naturally, with ungrouped items last. Each group lists recently modified items first.

- **macOS** — Press ⌘N to add an item, ⌘K to search and Return to open the selection. Use ⇧⌘K to insert a link while editing Markdown. Press ⌘W to close the active tab.
- **Android** — Tap an item to open it or hold to edit its details. On phones, switch between **Workspace** and **Open**. Swipe the tab strip to reach more tabs. Wider screens keep the sidebar visible. Use **⋮ → New SSH session** to open a second terminal on the same host.

Both apps offer English and Simplified Chinese, light and dark themes, adjustable terminal text and Source Code Pro.

## Working in tabs

### SSH and file transfers

Use a quick connection or save a host with password or private-key authentication. Passphrase-protected keys are supported. A change to a trusted host fingerprint blocks the connection.

The terminal supports UTF-8, wide characters, alternate screens, bracketed paste, resizing and up to 5,000 lines of scrollback. On macOS, drag to select text across lines and use ⌘V to paste. Android adds a shortcut row for Esc, Tab, Ctrl-C, Ctrl-A followed by D, Enter and the arrow keys.

| Transfer | How to start |
| --- | --- |
| SFTP upload · macOS | Drop files from Finder onto a connected terminal. Confirm the remote directory and resolve name conflicts. |
| ZMODEM upload · both platforms | Run `rz` in the remote shell, then choose local files. |
| ZMODEM download · both platforms | Run `sz file1 file2` remotely, then choose a local destination. |

ZMODEM uses the active terminal channel, so it also works inside nested SSH sessions. Install `lrzsz` on the remote host. Each file must be smaller than 4 GiB. Transfers support regular files only.

<details>
<summary>Transfer destinations and cancellation</summary>

For SFTP, Bash and Zsh can report the current directory through session-local hooks. Enter the directory manually if it is unavailable. Replacing an existing file requires server support for atomic replacement.

ZMODEM downloads add a numeric suffix to preserve existing files. Remote upload collisions follow the remote `rz` options. Cancel in the transfer UI or press Ctrl-C. Incomplete downloads are removed on cancellation or disconnection. Transfers cannot resume.

</details>

### PostgreSQL and MySQL

Update all devices before syncing a MySQL connection. Older versions cannot read workspaces containing MySQL connections.

Connect directly or route the connection through a saved SSH host. Configure TLS and the server certificate in the connection settings. Reassign dependent tunnels before deleting an SSH host.

Browse database objects and run the current statement, a selection or the entire SQL editor. Connections open read-only by default. Switch to read/write when you intend to change data. Cancelling a query does not undo changes already applied.

**Export CSV** saves the displayed page. Long values can be truncated and binary fields show byte counts. Save important SQL before closing a tab or quitting the app.

### Markdown notes

Keep runbooks, queries and troubleshooting notes beside the connections they describe. The bundled Tiptap editor works offline. Edits save locally after one second and when you switch tabs.

| Mode | Use it for |
| --- | --- |
| **Live** | Format text, edit tables, check off tasks and insert images. |
| **Source** | Control exact Markdown syntax and spacing. Live edits can normalize formatting. |

On macOS, paste a screenshot, drop an image or choose **Insert image**. On Android, use **Insert → Insert image**. Open synced images while online to cache them for offline use.

**macOS exports are unencrypted.** Keep the Markdown file and its exported assets folder together.

### Authenticator

Add an account with a Base32 secret, an `otpauth://totp/` link or a single-account QR code. Both apps decode images locally. On macOS, select an area of the screen or open an image file. On Android, scan with the camera or choose an image. Review the service and account before saving.

On Android, the camera opens inside the editor. Returning from the scanner keeps the workspace unlocked. Leaving the app still triggers the configured app lock. The service or account supplies the default project name. Expand **Advanced settings** to override it or change the algorithm, digits, or period.

To reveal or copy the masked secret, enter the unified encryption password. While the secret is visible, you can copy it without another prompt. It hides after 30 seconds or when the app loses focus. PocketSSH attempts to clear its own clipboard entry after 30 seconds.

Each tab shows the code and time remaining. Copying recalculates the code at that moment. PocketSSH tries to clear it after 30 seconds if the clipboard still contains that code. Keep the device clock accurate.

- Supported algorithms are SHA1, SHA256 and SHA512, with 6–8 digits and periods of 1–300 seconds. HOTP and vendor batch migration codes are unsupported.
- Secrets are excluded from search. Encrypted sync includes the secrets and propagates deletions. Keeping login credentials and TOTP secrets together gives anyone who unlocks the workspace access to both.

<details>
<summary>QR capture and permissions</summary>

Android requests camera access only for scanning. The scanner and edit dialog block screenshots. macOS uses the system screenshot selector without saving an image file and restores the previous clipboard contents afterward.

</details>

## Encrypted sync

Sync is optional. Local storage uses an encrypted vault on macOS and Keystore-protected storage on Android. Android also offers an app lock with optional biometric unlock under **Settings → Security**. Ordinary screens still allow screenshots when app lock is enabled.

1. Choose a provider in sync settings. Use the same destination and encryption password on each device.
2. Run a manual sync on the device with your current data. Check the result before connecting another device.
3. Sync the second device and confirm that the expected groups and items appear.

| Provider | Setup |
| --- | --- |
| [S3](docs/development/s3-sync.md) | Enter the HTTPS endpoint, region, bucket and credentials. A connection test checks read access. Sync a change to verify writes. |
| Cloudflare R2 | Use the bucket’s S3 API endpoint, region `auto` and credentials scoped to that bucket. |
| [OneDrive](docs/development/native-migration.md#onedrive-加密同步) | Configure a Microsoft personal-account application client ID and sign in through the system browser. Data goes into the app folder. Custom builds require a matching callback registration. |

After initial sync, both apps sync on launch, after edits and on normal quit. On Android, switch away from an active note or close it to let pending automatic sync run. Force quitting can skip the final sync.

Cloud encryption uses Argon2id for key derivation and XChaCha20-Poly1305 for authenticated encryption. Saved credentials sync with their entries. OneDrive authorization tokens stay local. Concurrent edits can create a conflict copy. **Deletions propagate across devices.**

<details>
<summary>Backups, password changes and workspace upgrades</summary>

- Back up the entire cloud folder or bucket prefix. The V4 index (`workspace-v4.enc`), note bodies (`v4-note-<id>.enc`) and images (`v4-attachment-<id>.enc`) are separate encrypted objects. A local macOS backup needs the vault, `notes-v4` and `attachments` together.
- Sync limits Markdown text to 2 MiB per note and encrypted objects to 32 MiB. Images download on first use.
- Changing a local password does not re-encrypt an existing cloud workspace. A confirmed macOS rebuild replaces the cloud index with local data. It cannot recover cloud-only items.
- Finish syncing V3 devices before upgrading. If no V4 index exists, the first sync imports the V3 workspace. Later changes made by V3 clients are not imported once V4 exists. Keep a backup until you have checked every device.

</details>

## Build from source

PocketSSH shares a Rust core across a SwiftUI/AppKit app on macOS and a Kotlin app on Android. Both apps bundle the same Markdown editor and use a shared translation catalog.

### macOS

Requires macOS 14 or later, Rust, and the Swift toolchain.

```sh
scripts/build-macos.sh
```

Output: `build/macos/PocketSSH.app`.

The script statically links the Rust core, signs the app ad hoc, and verifies bundle integrity. After a successful build, it quits the old app and opens the new bundle. **Quitting disconnects active SSH sessions.** The app is not notarized.

### Windows 11 x64 (preview)

Extract the portable ZIP to a writable folder. Keep Data beside PocketSSH.exe when updating. See the [backup and update guide](windows/PocketSSH/Portable.txt).

With .NET 10, Python 3 and Rust MSVC, run `scripts/build-windows.ps1` followed by `scripts/test-windows-package.ps1`. See the [Windows build and validation notes](docs/development/windows-relaunch-plan.md) in Chinese.

### Android

The build script targets a macOS host. It requires JDK 21, Android SDK 36, NDK `28.2.13676358`, and the Rust Android target:

```sh
rustup target add aarch64-linux-android
scripts/build-android.sh
```

Output: `build/PocketSSH-android-arm64-debug.apk`. The original APK is also available at `build/app/outputs/apk/debug/app-debug.apk`.

Currently built for ARM64 only, with Android 8.0 (API 26) as the minimum version and a debug signing certificate.

### Checks

```sh
cargo test --lib --features database
cargo clippy --all-targets -- -D warnings

# Locale selection, catalog coverage, and interpolation
python3 scripts/test-localization.py
sh scripts/test-localization.sh

# Android unit tests
(cd android && ./gradlew testDebugUnitTest)

# Native macOS regressions using test windows and temporary data
scripts/test-workspace-tree.sh
scripts/test-authenticator.sh
scripts/test-notes.sh
scripts/test-local-vault.sh
scripts/test-auto-sync.sh
scripts/test-terminal-focus.sh
sh scripts/test-terminal-selection.sh
scripts/test-window-behavior.sh
sh scripts/test-settings.sh
sh scripts/test-file-drop.sh
```

Tests cover local SSH, fingerprint confirmation, authentication, terminal responses, encrypted storage, sync merging and conditional writes, as well as native focus, window, and file-drop behavior. The selection regression checks macOS dragging, multiline copy, wide characters, and paste.

### Translations

`localization/en.json` is the shared translation catalog. Chinese source strings map to English presentation text; placeholders such as `{0}` keep host names, paths, and counts separate from translations. Internal state identifiers and persisted records remain unchanged across languages.

After editing the catalog, regenerate the platform catalogs:

```sh
python3 scripts/generate-localizations.py
```

### Markdown editor

After editing files in `editor/`, rebuild the bundled editor from the repository root.

```sh
(cd editor && npm ci --ignore-scripts && npm run build)
scripts/test-notes.sh
```

### Further checks and documentation

- With `lrzsz` on your `PATH`, run `cargo test -p pocketssh-core zmodem -- --include-ignored` for ZMODEM integration checks.
- Local tests do not establish compatibility with every cloud provider, Android input method or remote terminal application. Verify OneDrive authorization and conditional writes against a real account.
- [Implementation history](docs/development/native-migration.md) and [S3 configuration](docs/development/s3-sync.md) are in Chinese. Historical designs and concept previews can differ from the current apps.
- [Project conventions](AGENTS.md) cover platform scope, development and data protection.
