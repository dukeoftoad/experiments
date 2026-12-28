# Porting Google Drive into a newer Mornye base

This branch is a feature-only extraction of the Google Drive Cloud Storage
integration. Its parent is the commit immediately before the original Drive
integration was introduced. It deliberately excludes unrelated Lite release,
Discord-secret, CI, and Link test changes from the surrounding development
history.

## How to bring it forward

1. Start from the upstream Mornye revision you want to update to.
2. Fetch this branch and cherry-pick its single feature commit:
   `git fetch origin feature/google-drive-extension`
   `git cherry-pick feature/google-drive-extension`
3. Resolve conflicts by feature boundary rather than replacing whole files.
   Most conflicts are in the download queue, network-storage router, library
   database/schema, and Settings/queue UI.
4. Keep the Drive schema contract aligned in all four places:
   - `lib/services/history_schema.dart`
   - `lib/services/history_database.dart`
   - `android/app/src/main/kotlin/com/zarz/mornye/NativeHistoryStore.kt`
   - `rust_backend/crates/mobile/src/native_backup.rs`
5. Run the Drive stream journal, upload protocol, download stream, wiring,
   network storage and history/library tests, then run formatting, analysis,
   Rust/native checks and the full CI workflow.

## Feature boundaries

**Drive-owned implementation**
- OAuth with PKCE, token refresh, folder and file API: `lib/services/drive/`
- Auto-push and direct-stream upload queues: `lib/providers/drive_*`
- Durable upload state and staged transfer recovery:
  `lib/services/drive_stream_*`
- Cloud Storage screen and setup guide:
  `lib/screens/drive/`, `docs/GOOGLE_DRIVE.md`

**Required app integration**
- Network protocol and authenticated byte-range streaming:
  `lib/services/network_storage_service.dart`,
  `lib/services/network_storage_drive.dart`,
  `lib/services/network_storage_download.dart`
- Download destination, queue handoff and progress:
  `lib/models/download_destination.dart`,
  `lib/models/download_item.dart`,
  `lib/providers/download_queue_provider*.dart`
- History mapping and Cloud library filter:
  `lib/services/history_schema.dart`,
  `lib/services/history_database.dart`,
  `lib/services/library_queue_store.dart`
- Settings, network browser, upload picker and queue UI:
  `lib/screens/settings/`, `lib/screens/network_storage_screen.dart`,
  `lib/screens/queue_tab_*.dart`, `lib/widgets/network_upload_actions.dart`

## Configuration and safety

The branch contains no OAuth credentials. Configure a Google OAuth client in
the app's Cloud Storage settings or through the documented Dart defines.
Do not commit client secrets, access tokens, or refresh tokens.

Drive account files are read-only except for files the app creates in its
Mornye folder. Do not widen that access or replace another network source's
history origin when resolving conflicts.

The branch is intentionally a native Mornye feature, not a standalone
third-party extension package; future ports must bring the app integration
files above alongside the Drive-specific services.
