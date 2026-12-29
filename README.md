<p align="center">
  <img src="macos/Assets/AppIcon.iconset/icon_128x128@2x.png" width="112" height="112" alt="PocketSSH app icon" />
</p>

<h1 align="center">PocketSSH</h1>
<p align="center"><strong>A cross-platform SSH client that keeps connection data in sync.</strong></p>

PocketSSH brings SSH terminals, PostgreSQL connections and Markdown notes into one workspace. [Version 0.7.5](https://github.com/firzen/PocketSSH/releases/tag/v0.7.5) for Android and macOS uses incremental workspace V4. Upgrade both devices before resuming edits. The Windows client is discontinued and no longer receives updates.

## Highlights

- **Encrypted workspace sync.** Use S3, Cloudflare R2 or OneDrive to sync saved data between devices running the same workspace format. Running sessions remain on their original device.
- **A workspace for multiple servers.** Group and search saved hosts, open quick connections, and switch between session tabs. Disconnect or reconnect individual sessions without leaving the workspace.
- **Native interfaces on each platform.** SwiftUI on macOS and Kotlin on Android share a Rust core. Android uses a tab strip on phones and adds a workspace sidebar on wider screens.
- **A terminal built for daily work.** UTF-8, wide characters, colors, alternate screen, bracketed paste, resizing, and scrollback. macOS adds drag selection and familiar keyboard shortcuts; Android provides a shortcut row for control sequences and navigation.
- **File transfers alongside the shell.** Drag Finder files onto a macOS terminal for SFTP upload, or use remote `rz` / `sz` for ZMODEM transfers on macOS and Android, including nested SSH sessions.
- **Encrypted data, self-managed storage.** Cloud data uses Argon2id and XChaCha20-Poly1305. Confirm host fingerprints before connecting, and authenticate with passwords or private keys, including passphrase-protected keys.
- **An interface that fits the setup.** Light and dark appearance, English and Simplified Chinese, adjustable terminal text, and bundled Source Code Pro on macOS and Android.

On Android and macOS, automatic sync runs at launch, after edits and on normal quit.

## Downloads

Download the latest build from [GitHub Releases](https://github.com/firzen/PocketSSH/releases/latest).

- **macOS 14+:** separate Apple Silicon (ARM64) and Intel (x86_64) ZIPs containing `PocketSSH.app`; ad-hoc signed and not notarized.
- **Android 8+:** ARM64 APK using a debug signing certificate. Updates require the same package name and signing certificate; do not uninstall to work around a signature mismatch.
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

Android 0.7.5 fixes repeated text when Baidu Input confirms an English candidate with Space in an SSH terminal. The keyboard still supports switching between Chinese and English.

Android’s terminal shortcut row includes Esc, Tab, Ctrl-C, the Ctrl-A then D sequence, Enter, and arrow keys.

## From saved hosts to a terminal

1. **Save a connection.** Enter the host, port, and username, choose password or private-key authentication, and optionally save credentials and assign a group.
2. **Verify the fingerprint.** Confirm the server fingerprint on the first connection. Changes to a trusted fingerprint block subsequent connections.
3. **Switch sessions.** Connect from the host tree and move between tabs, each with its own connection state.

On macOS, the workspace sidebar defaults to a single line per item. Hover over an item for details or use the workspace ⋯ menu to switch to two-line rows. Hover over a group to add an item or manage the group.

Press Command-N or use + to add an item in the selected group. Arrow keys navigate groups and items. Return opens an item or toggles a group. Command-K focuses workspace search, including while editing Markdown. Shift-Command-K inserts a Markdown link. Groups follow natural name order with Ungrouped last. Items within each group appear in descending modification order, including in search results. Older connections with no recorded timestamp appear last, sorted by name. Search also includes empty groups. Escape clears a search. Use a group’s context menu to rename it, expand or collapse all groups, or move its contents before deleting it. Deleting an SSH host used by PostgreSQL requires reassigning its tunnels first.

## Android workspace

Tap **Workspace → +** to create a group, SSH host, PostgreSQL connection or Markdown note. Use the + beside a group to add an item there. Tap a row to open it and hold to edit its details. The ⋯ menu switches between directory and detailed rows. Ctrl-K on a hardware keyboard focuses workspace search. Search includes note bodies. Numbered groups sort naturally, Ungrouped comes last, and the most recently modified items come first.

### Switch between open items

On a phone, use **Workspace** to find a saved item and **Open** to return to the last active tab. Swipe the tab strip horizontally to reach more tabs. On a wide screen, the workspace stays visible beside the tabs.

- Tap an open item in the workspace to return to it. To open another terminal on the same host, choose **⋮ → New SSH session** on its row.
- Switching tabs keeps the SSH connection, PostgreSQL results and SQL draft, or note editor available while the app stays running. The **×** at the end of the strip closes the selected tab. Save important SQL before closing or exiting.
- PostgreSQL connections open read-only from the workspace. The connection form keeps **Test connection**, **Save** and **Connect** above the keyboard. Expand advanced settings for the port, TLS certificate and SSH tunnel.

### Edit a note

Use the mode menu above the note to choose **Live**, **Source** or **Read**. **Split** appears when the editor has at least 420 dp of width after accounting for the sidebar. Narrowing a split editor switches it to Source. Tap the search icon to find text. In editable modes you can also replace matches.

While typing, use the bottom toolbar for text styles, paragraphs, inserts, undo and redo. Task lists are in the paragraph panel. Choose **Insert → Insert image** to pick a local image. Hide the keyboard to see the character count and local save status.

Edits save locally after one second and when switching tabs. Automatic sync waits while a note is the active tab. Select another type of tab or close the note to resume pending sync. The editor keeps up to 32 MiB of removed encrypted images for undo. Unreferenced local images are cleaned up when the last note closes.

To upgrade from Android 0.3.9, install the signed update over the old app and use the same cloud target and encryption password as on macOS. V4 merges local items and imports an existing V3 cloud workspace on first use. Older cloud formats require an up-to-date local copy. Check the first sync before deleting any old data.

## Shared Markdown editor

Both platforms use Tiptap for all four modes. When a clipboard contains both a Markdown table and formatted HTML, the editor prefers the Markdown table. It also recognizes standalone pipe tables with blank lines between rows. The toolbar shows active formatting. On macOS, scroll horizontally to reach more tools in a narrow window. Open the table grid and point or drag to choose the number of columns × rows, up to 10 × 10. Press Escape to cancel. Live mode supports direct table editing. Select a cell and use the round handle to select the entire table or the edge handles to select a row or column. Column widths are temporary. Opening a note and switching modes preserve the original Markdown. Live edits can normalize Markdown formatting. Use Source for exact syntax and spacing.

## Markdown notes on macOS

Use **Workspace → + → Markdown Note**, or right-click a group to add a note beside SSH and PostgreSQL entries. Double-click or press Return to open a tab. Choose Live, Source, Split or Read. The search field matches titles, groups and note text. Code blocks offer Copy without running commands.

Edits save locally after one second and on tab changes. macOS 0.4.0 imports the local encrypted notes archive once into the encrypted vault. Markdown exports are plain text. All notes follow workspace sync.

On macOS 0.4.3, pasting HTML from the clipboard converts lists, inline code, headings, links, emphasis and tables to Markdown. Plain text stays unchanged.

On macOS 0.4.1, paste a screenshot, drop an image or use **Insert image**. PNG, JPEG, GIF and WebP files up to 16 MiB and 40 megapixels each are supported. Click a preview to enlarge it. HTTPS images load only on request.

Local images use `attachment://` references. Back up the encrypted vault together with the `notes-v4` and `attachments` directories. Open images while online before relying on an offline copy. A device only caches images it has loaded. Each attachment is encrypted separately and synced as binary before its workspace entry. After the last reference is saved away, macOS removes the local encrypted file and its key. Recent removals can be undone using a 64 MiB in-memory cache. Sync checks the current cloud workspace before removing unreferenced attachments and retries failed cleanup on the next sync. Markdown export writes unencrypted images beside the document in a new assets folder. Keep the two together.

The offline editor and dependency notices are bundled. To rebuild after editing its sources, run `cd editor && npm ci --ignore-scripts && npm run build` in a separate shell. Run `scripts/test-notes.sh` from the project root on macOS to test the editor and storage.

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

For R2, use the S3 API endpoint supplied by the console, region `auto`, and credentials restricted to the required bucket. Testing checks read access. A full sync verifies writes when there are changes.

### OneDrive

Choose OneDrive, configure a registered Microsoft personal-account application client ID, and sign in through the system browser. Data is stored in the application's dedicated folder. Authorization uses PKCE and does not require a client secret.

Custom builds must register the platform callback correctly, especially the Android package and signing certificate. See the [OneDrive implementation notes](docs/development/native-migration.md#onedrive-%E5%8A%A0%E5%AF%86%E5%90%8C%E6%AD%A5) for protocol and callback details. These development notes are currently in Chinese.

### How changes are merged

Version 0.6.0 stores groups, SSH hosts, PostgreSQL connections, note metadata and body keys in `workspace-v4.enc`. Each distinct Markdown body is a separate `v4-note-<id>.enc` object. The index and note bodies use DEFLATE compression before authenticated binary encryption. Images are stored separately as `v4-attachment-<id>.enc` and downloaded on first use. Back up the entire cloud prefix together.

Finish syncing V3 devices before upgrading. When V4 is absent, the first normal sync reads `workspace-v3.enc`, merges local changes, copies referenced images, stages encrypted bodies and verifies the new index. V3 objects stay intact and still consume space. Once V4 exists, later edits made with V3 clients are not imported from the V3 cloud. A device that previously synced V4 refuses to silently restore a missing index from V3. A confirmed rebuild replaces the cloud index with the local workspace.

On macOS, after a full sync sets the provider, automatic sync runs on launch, after edits (5 seconds for structural changes, 15 seconds for typing), on network recovery after a failed sync and on normal quit. Force quitting can skip exit sync.

Each target has its own local baseline. Unchanged items follow the cloud, simultaneous edits retain a conflict copy, and deletions propagate. When the cloud ETag matches the cached index, only metadata is requested for an unchanged workspace. A local text edit uploads the changed body and index. Conditional writes retry after concurrent changes. The client verifies the index by reading it back. It checks immutable uploads against a provider SHA-256 checksum when available and otherwise reads them back. The encrypted object limit is 32 MiB and Markdown text is limited to 2 MiB per note for sync.

Switching between S3 and OneDrive reuses existing conflict copies instead of creating another copy of the same version. Note modification times and revision identifiers alone do not create a conflict. Deleting an SSH host, PostgreSQL connection or note saves its ID and version digest in the device’s encrypted vault. The device uses this record across sync targets to suppress the exact deleted version. A device also remembers confirmed cloud deletions for previously synced versions. Missing projects alone do not imply a deletion on another target. A genuinely edited remote item is retained. Generated note copies whose full content matches their original are removed during sync; whitespace differences, edited copies and manually named notes are retained.

## Data protection and current limits

- **Local data:** macOS protects local records with a unified encryption password and optional automatic unlock. Android uses encrypted storage protected by Keystore.
- **Android app lock.** In **Settings → Security**, require the encryption password at launch and when returning from the background. Biometric unlock is optional. Ordinary screens allow screenshots even with app lock enabled. Hide sensitive data before sharing a screenshot. The unlock screen and master password prompts remain protected.
- **Cloud encryption:** Argon2id derives the encryption key; XChaCha20-Poly1305 encrypts and authenticates data. Saved connection credentials are included in encrypted sync. OneDrive authorization tokens are excluded from sync snapshots.
- **Passwords:** changing a local password does not re-encrypt an existing cloud workspace. On macOS, an explicitly confirmed rebuild can replace the encrypted cloud file with local data. It cannot recover records that exist only in the old cloud data.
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
localization/  Shared translation catalog
scripts/       Builds, relaunching, catalog generation, and local regressions
docs/          Design, migration, and validation notes
design/        Design assets and concept previews
```

- [Implementation and verification history](docs/development/native-migration.md): includes older designs; the final single-file sync section describes current behavior.
- [S3 configuration](docs/development/s3-sync.md): endpoints, permissions, and sync constraints.
- [Project conventions](AGENTS.md): platform scope and data protection rules.

Development documents are currently in Chinese. Files under `design/previews/` are design concepts, not screenshots proving implemented features. Legacy Flutter source is archived outside the repository; historical design documents do not define current functionality.
