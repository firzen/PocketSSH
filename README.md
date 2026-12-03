<p align="center">
  <img src="macos/Assets/AppIcon.iconset/icon_128x128@2x.png" width="112" height="112" alt="PocketSSH app icon" />
</p>

<h1 align="center">PocketSSH</h1>
<p align="center"><strong>A cross-platform SSH client that keeps connection data in sync.</strong></p>

PocketSSH brings saved hosts, tabbed terminals, and encrypted connection sync to native desktop and mobile interfaces. Organize connections once and carry them between Mac and Android using cloud storage under your control. An initial Windows client is also available; Windows cloud sync is still in development.

## Highlights

- **Connections that travel across devices.** Sync hosts, groups, and saved SSH credentials between macOS and Android through S3 / Cloudflare R2 or OneDrive. After the first successful manual sync, automatic sync runs on launch and normal quit. Sync covers connection data; running SSH sessions stay on their original device.
- **A workspace for multiple servers.** Group and search saved hosts, open quick connections, and switch between session tabs. Disconnect or reconnect individual sessions without leaving the workspace.
- **Native interfaces on each platform.** SwiftUI on macOS, Kotlin on Android, and an initial WPF client on Windows share a Rust core. Android adapts from phone navigation to a side-by-side host list and terminal on wider screens.
- **A terminal built for daily work.** UTF-8, wide characters, colors, alternate screen, bracketed paste, resizing, and scrollback. macOS adds drag selection and familiar keyboard shortcuts; Android provides a shortcut row for control sequences and navigation.
- **File transfers alongside the shell.** Drag Finder files onto a macOS terminal for SFTP upload, or use remote `rz` / `sz` for ZMODEM transfers on macOS and Android, including nested SSH sessions.
- **Encrypted data, self-managed storage.** Cloud data uses Argon2id and XChaCha20-Poly1305. Confirm host fingerprints before connecting, and authenticate with passwords or private keys, including passphrase-protected keys.
- **An interface that fits the setup.** Light and dark appearance, English and Simplified Chinese, adjustable terminal text, and bundled Source Code Pro on macOS and Android.

Automatic sync runs at launch and normal quit, rather than continuously in the background. Platform-specific capabilities and current limits are detailed below.

## Downloads

Download the latest build from [GitHub Releases](https://github.com/firzen/PocketSSH/releases/latest).

- **macOS 14+:** separate Apple Silicon (ARM64) and Intel (x86_64) ZIPs containing `PocketSSH.app`; ad-hoc signed and not notarized.
- **Android 8+:** ARM64 APK using a debug signing certificate. Updates require the same package name and signing certificate; do not uninstall to work around a signature mismatch.
- **Windows x64:** initial unsigned WPF client with a self-contained .NET runtime. Extract the entire ZIP and run `PocketSSH.exe`. Feature limitations are listed below.
- Verify downloads against the release's `SHA256SUMS.txt`.

## Screenshots

Actual macOS connection and sync settings screens with English interface text. Connection and credential fields are empty; no SSH session or cloud operation is started for these screenshots.

| SSH connection | Encrypted sync |
| --- | --- |
| ![SSH connection setup](docs/screenshots/macos-connection.png) | ![Encrypted sync settings](docs/screenshots/macos-sync-settings.png) |

## Features

| Hosts and sessions | Native terminal | Encrypted sync |
| --- | --- | --- |
| Groups, search, quick connections, tabs, disconnect, and reconnect. | Colors, wide characters, cursor, input methods, scrollback, copy, and paste. | S3 / Cloudflare R2 or OneDrive, with one encrypted cloud workspace. |

- **Authentication:** passwords, private keys, and passphrase-protected keys. Supported key formats and algorithms depend on the underlying SSH library.
- **Terminal interaction:** arrow and control keys, alternate screen, bracketed paste, PTY resizing, and up to 5,000 lines of scrollback.
- **macOS selection:** drag to select text and copy across lines, including wide characters; use ⌘V to paste.
- **macOS keyboard behavior:** the terminal gains focus after connecting. ⌘W closes the current session, with confirmation for active connections. Reopen a closed window from the Dock. Press Esc to close Settings.
- **Appearance:** choose Light or Dark on macOS and Android; the choice is saved locally and also applies to the terminal. Adjust interface and terminal text sizes on macOS, and choose a terminal font. Source Code Pro is bundled and selected by default on both platforms. Android also offers Noto Sans Mono CJK SC, system monospace, and adjustable terminal text size.
- **Languages:** English and Simplified Chinese. The default language follows the system automatically on first launch. Choose System default, English, or Simplified Chinese in macOS Settings → Appearance or Android Settings → Language; the choice is saved locally and takes effect immediately without disconnecting SSH sessions. Chinese language preferences use Chinese; other languages fall back to English. Host names, custom groups, credentials, and server output are never translated.

Android’s terminal shortcut row includes Esc, Tab, Ctrl-C, the Ctrl-A then D sequence, Enter, and arrow keys.

## From saved hosts to a terminal

1. **Save a connection.** Enter the host, port, and username, choose password or private-key authentication, and optionally save credentials and assign a group.
2. **Verify the fingerprint.** Confirm the server fingerprint on the first connection. Changes to a trusted fingerprint block subsequent connections.
3. **Switch sessions.** Connect from the host tree and move between tabs, each with its own connection state.

On macOS, resize the sidebar, expand groups, search hosts, double-click to connect, or right-click to edit. Android phones switch between hosts and sessions through bottom navigation; wider screens display hosts beside the terminal. Hold a host to edit it.

## Drag-and-drop uploads on macOS

Drop one or more regular files from Finder onto a connected terminal to upload them through SFTP.

- The destination defaults to the current session directory. Bash and Zsh report it through session-local hooks without changing remote configuration files.
- Enter a remote directory manually if the session directory is unavailable.
- Resolve duplicate names before uploading, then monitor progress or cancel.
- Folders are not supported. Replacing an existing file requires server support for atomic replacement.

## ZMODEM transfers on macOS and Android

Run `rz` in the remote shell to choose local files for upload, or `sz file1 file2` to download into a chosen local folder. The remote host needs lrzsz; PocketSSH handles ZMODEM internally without a local helper. Transfers use the active terminal channel, including nested SSH sessions.

- Supports multiple regular files, binary content, UTF-8 file names, progress, and cancellation. Each file must be smaller than 4 GiB.
- Downloads preserve existing files by adding a numeric suffix. Incomplete downloads are removed on cancellation or disconnection. Remote upload collisions follow the remote `rz` options.
- Android uses the system document picker and private cache files, then exports completed downloads to the selected folder. Saving failures offer another destination.
- Cancel through the transfer UI or Ctrl-C. Terminal input resumes after the transfer. Resume and directory transfers are not supported.

Protocol and SSH integration checks (requires lrzsz on `PATH`):

```sh
cargo test -p pocketssh-core zmodem -- --include-ignored
```

## Sync with your own cloud storage

Connection data is stored locally first. To use it across devices, choose **S3 / R2** or **OneDrive** in sync settings. Use the same cloud destination and encryption password on each device.

### S3 / Cloudflare R2

Enter the HTTPS endpoint, region, bucket, and access credentials, test the connection, and complete a full sync. Full endpoints, path-style access, and Qiniu S3 endpoints are supported. See the [S3 configuration notes](docs/development/s3-sync.md) for details.

For R2, use the S3 API endpoint supplied by the console, region `auto`, and credentials restricted to the required bucket. Testing checks listing permissions; a full sync verifies uploading and read-back.

### OneDrive

Choose OneDrive, configure a registered Microsoft personal-account application client ID, and sign in through the system browser. Data is stored in the application's dedicated folder. Authorization uses PKCE and does not require a client secret.

Custom builds must register the platform callback correctly, especially the Android package and signing certificate. See the [OneDrive implementation notes](docs/development/native-migration.md#onedrive-%E5%8A%A0%E5%AF%86%E5%90%8C%E6%AD%A5) for protocol and callback details. These development notes are currently in Chinese.

### How changes are merged

Normal sync maintains a single `workspace.enc` file. A three-way merge compares current local data, the last successful baseline, and cloud data to propagate additions, edits, and deletions. Local changes take precedence; unchanged local records follow the cloud. The first sync combines both sides and favors the local record for the same host.

Unchanged data is not uploaded. ETag-based conditional writes detect concurrent changes and retry within a fixed limit. Uploads are read back and verified. After the first successful full manual sync has been saved locally, automatic sync runs on launch and normal quit. Forced process termination does not guarantee exit sync.

Legacy snapshots are read only during initial migration. After migration, the app stops scanning or appending history; old cloud files remain. Upgrade all devices to the single-file sync version. See the [current sync format](docs/development/native-migration.md#%E5%BD%93%E5%89%8D%E5%90%8C%E6%AD%A5%E6%96%B9%E5%BC%8F%E5%8D%95%E4%BB%BD%E4%BA%91%E7%AB%AF%E8%B5%84%E6%96%99).

## Data protection and current limits

- **Local data:** macOS protects local records with a unified encryption password and optional automatic unlock. Android uses encrypted storage protected by Keystore.
- **Cloud encryption:** Argon2id derives the encryption key; XChaCha20-Poly1305 encrypts and authenticates data. Saved connection credentials are included in encrypted sync. OneDrive authorization tokens are excluded from sync snapshots.
- **Passwords:** changing the encryption password in place is not currently supported. On macOS, an explicitly confirmed rebuild can replace the encrypted cloud file with local data. It cannot recover records that exist only in the old cloud data.
- **Missing features:** WebDAV, scheduled sync, terminal search, Android terminal text selection, and a persistent Android background service are not currently available. SSH connections are not guaranteed to survive process termination.
- **Verification limits:** local protocol tests and native UI regressions do not replace real cloud, Android device/input-method, or full remote vim/tmux testing. Real OneDrive account authorization and cloud conditional-write compatibility still require integration testing.

## Build locally

### macOS

Requires macOS 14 or later, Rust, and the Swift toolchain.

```sh
scripts/build-macos.sh
```

Output: `build/macos/PocketSSH.app`.

The script statically links the Rust core, signs the app ad hoc, and verifies bundle integrity. After a successful build, it quits the old app and opens the new bundle. Quitting disconnects active SSH sessions. The app is not notarized.

### Android

Requires JDK 21, Android SDK 36, NDK `28.2.13676358`, and the Rust Android target:

```sh
rustup target add aarch64-linux-android
scripts/build-android.sh
```

Output: `build/PocketSSH-android-arm64-debug.apk`. The original APK is also available at `build/app/outputs/apk/debug/app-debug.apk`.

Currently built for ARM64 only, with Android 8.0 (API 26) as the minimum version and a debug signing certificate.

### Windows (in development)

The initial WPF / C# Windows client reuses the Rust core through its C ABI. It includes saved hosts, groups and search, session tabs, password/private-key authentication, host fingerprint verification, and terminal rendering/input. Local workspace data is encrypted with Windows DPAPI for the current user.

On Windows x64, install the .NET 10 SDK, Rust MSVC toolchain, and Visual Studio C++ Build Tools, then run:

```powershell
./scripts/build-windows.ps1
```

Output: `build/PocketSSH-windows-x64.zip`, containing a self-contained app and the Rust DLL. The Windows workflow builds the package and runs core tests. Windows CI checks the packaged Rust core and WPF startup; interactive Windows UI/SSH verification is still pending. Cloud sync, transfer UI, terminal selection, appearance settings, and localization are not yet integrated in this client. See [Windows development notes](docs/development/windows.md).

### Checks

```sh
cargo test --lib
cargo clippy --all-targets -- -D warnings

# Locale selection, catalog coverage, and interpolation
python3 scripts/test-localization.py
sh scripts/test-localization.sh

# Android localization unit tests
(cd android && ./gradlew testDebugUnitTest)

# Native macOS regressions using test windows and temporary data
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

## Project layout and documentation

```text
core/          Rust SSH, terminal parsing, encryption, sync, and platform interfaces
macos/         Native SwiftUI / AppKit interface
android/       Native Kotlin interface
windows/       Native WPF / C# Windows interface (in development)
localization/  Shared translation catalog
scripts/       Builds, relaunching, catalog generation, and local regressions
docs/          Design, migration, and validation notes
design/        Design assets and concept previews
```

- [Implementation and verification history](docs/development/native-migration.md): includes older designs; the final single-file sync section describes current behavior.
- [S3 configuration](docs/development/s3-sync.md): endpoints, permissions, and sync constraints.
- [Project conventions](AGENTS.md): platform scope and data protection rules.

Development documents are currently in Chinese. Files under `design/previews/` are design concepts, not screenshots proving implemented features. Legacy Flutter source is archived outside the repository; historical design documents do not define current functionality.
