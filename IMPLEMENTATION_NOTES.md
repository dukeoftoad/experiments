# Mornye × Google Drive — Implementation Notes

Google Drive added to Mornye 5.5.0 (main @ 4907776) as **Cloud Storage**:
auto-push of finished downloads to Drive, stream-back playback of tracks
whose local copy is gone, a Cloud filter in the Library, and a Settings →
Cloud Storage page. User-facing documentation: `docs/GOOGLE_DRIVE.md`.

This file records the architecture and the deliberate deviations from the
original integration draft, for review.

## The headline deviation: no custom player DataSource

The draft's Phase 4 proposed a `DriveAuthDataSourceFactory` that attaches
an `Authorization` header to the player's reads. That cannot work in
Mornye: none of its platform players accepts auth headers — the Android
and Darwin `audioplayers` forks call `setDataSource(url)` /
`AVURLAsset(url:)` with no header parameter, the media3 method channel
sends only `uri`/`isLocal`, and media_kit's `Media(httpHeaders:)` is
unused. Mornye already solved authenticated streaming for SMB, WebDAV,
HTTP and Subsonic with a **random-token loopback HTTP proxy**
(`NetworkStorageService.resolve()` → `http://127.0.0.1:{port}/{token}`):
the Dart side of the app does the authenticated read, re-serves the bytes
to the player on loopback, and forwards `Range` requests so seeking works.

So Google Drive became a first-class protocol in that same layer
(`NetworkProtocol.googleDrive`), and **the player was not touched at
all**. Drive media URLs (`/drive/v3/files/{id}?alt=media`, which honor
byte ranges) are opened by `_openRead` with a Bearer token supplied by the
Drive service through an injectable hook (`driveAccessToken`), exactly the
seam the Subsonic path uses. Everything downstream — AVPlayer file-type
hints, 200→206 range re-cutting, the 1 GB/32-file playback cache,
gapless prefetch, offline saving — works for Drive because it works for
every `network://` source.

## The second deviation: no google_sign_in / googleapis packages

The draft's Phase 1 added `google_sign_in` + `googleapis`. Decided
against:

- `google_sign_in` has no Linux client; Mornye ships Linux.
- It requires per-platform OAuth clients (Android SHA-1, iOS URL scheme,
  `google-services.json`) — heavy setup for one feature.
- `googleapis` is a huge generated package for what amounts to six REST
  calls.

Instead, sign-in uses the **loopback OAuth 2.0 flow with PKCE (S256)**
against one Google Cloud **"Desktop app"** client — the one client type
whose registered redirect (`http://127.0.0.1:<ephemeral port>`) works on
every platform, because the system browser and the app share the device.
A throwaway `HttpServer` on 127.0.0.1 catches the redirect; the code is
exchanged by a plain HTTPS POST; the refresh token goes to
`flutter_secure_storage` (key `drive_session_v1`, same options as the
scrobbling stores). This mirrors Mornye's existing browser-based OAuth
services (Last.fm / Libre.fm / ListenBrainz) instead of introducing a new
sign-in pattern. **Zero new pubspec dependencies** — `http`, `crypto`
(PKCE + code challenge), `url_launcher`, `flutter_secure_storage`,
`shared_preferences` were all already in the tree.

The client ID is public by design (Google desktop clients are public
clients; PKCE is the proof, not a secret). It comes from a Settings field
(`drive_settings_v1` in SharedPreferences) or
`--dart-define=DRIVE_CLIENT_ID=`.

## Draft-bug fixes carried in

- The draft's `ensureFolder()` searched `spaces: 'appDataFolder'` but
  created the folder without parents (root), so the second run would never
  find it. Decision: a visible **"Mornye" folder at the Drive root**, found
  by the `createdBy = mornye` app marker first, then by name as the
  pre-marker fallback, created once, its id cached on the `network://drive`
  connection. Visible beats appDataFolder here: users can see, share and
  manage their music, and the Settings page shows storage use.
- The scope fix the v1.0.0-v1.0.3 builds shipped without: `drive.file`
  alone sees only app-created files, so the connection root listed
  nothing of the account ("connected but everything is empty"). Now
  sign-in requests `drive.readonly` + `drive.file`; the granted scope is
  persisted with the session, restored sessions learn it through one
  refresh, and a narrow grant fails listings with a reconnect message
  instead of a silent empty Drive.
- The draft's `clientViaToken(account.authHeaders)` does not exist in
  `googleapis_auth`. Replaced with explicit refresh-token handling: access
  tokens are cached in memory with their expiry, refreshed one minute
  ahead through a shared in-flight future (no thundering herd when the
  proxy, an upload and the quota read all need a token at once).

## Where each phase landed

| Draft phase | Where it lives |
| --- | --- |
| 1 OAuth setup | `lib/services/drive/drive_api.dart` (loopback + PKCE + token endpoints); client-ID entry in the settings page; setup guide in `docs/GOOGLE_DRIVE.md` |
| 2 Cloud service layer | `lib/services/drive/drive_api.dart` (REST: about/quota, folder find/create, file find, resumable upload) + `lib/services/drive/drive_service.dart` (session lifecycle, token hook, connection registration, folder, upload with reconciliation) |
| 3 Download hook + DB | `cloud_tracks` + `cloud_uploads` tables in **history.db v20** (`history_schema.dart`, DAO in `history_database.dart`), `lib/providers/drive_upload_provider.dart` (serial journal-durable queue), hook in `download_queue_provider.dart`'s completed transition |
| 4 Stream back | `NetworkProtocol.googleDrive` in `network_storage_service.dart` + `network_storage_drive.dart` (part file: media target, listing) — **zero player changes**; fallback wired through the existing `origin_file_path` → `originSource` mechanism |
| 5 UI | `lib/screens/drive/cloud_storage_screen.dart`, destination in `settings_tab.dart` (sources group), Cloud chip in `queue_tab_filter_sheet.dart`, label + form guards in `network_storage_screen.dart` |

## Design decisions worth reviewing

- **The upload hook sits at the completed-status transition**
  (`updateItemStatus`, next to `_translateLyricsOf`), the codebase's
  canonical post-download hook: it covers both download pipelines (Dart
  inline queue and the Android native worker's reconciled completions)
  with one line, instead of mirroring a blocking step inside both
  finalization paths. The queue captures `filePath`/`historyId` at
  enqueue time because the item leaves the queue right after.
- **Journal-then-discard, modeled on `NetworkDownloadStaging`**: every
  push is written to `cloud_uploads` before it starts and deleted when it
  lands, so restarts, kills and lost responses reconcile. A same-name +
  same-size file already in the folder is the finished upload of a retry
  (no duplicate); a same-name file of a different size gets a numbered
  suffix — nothing on Drive is ever overwritten, matching network
  uploads' philosophy.
- **`cloud_tracks` lives in history.db, not a new database**: the Library
  queue store already joins history through the `history_db` ATTACH, so
  the Cloud filter is a plain `EXISTS` subquery with no cross-database
  plumbing; and cloud mappings are as much a fact of a download's history
  as its quality. Schema v19 → v20 is purely additive (two new tables).
- **Schema v20 bumps the native writer contracts with it** (this repo
  cross-checks them with `test/native_library_contract_test.dart` and
  `test/source_contracts_test.dart`):
  - `NativeHistoryStore.kt` — `HISTORY_SCHEMA_VERSION` 19 → 20. Without
    it the Android native finalizer would throw
    `IllegalStateException` ("history schema v20 is newer than native
    finalizer contract v19") on every download completion.
  - `rust_backend/crates/mobile/src/native_backup.rs` — the history
    backup writer accepts `20 | 16..=19`; it never touches the new
    tables. Without it the backup would reject a v20 history.db.
- **Drive claims the `origin_file_path` only when it is empty**: that
  column is also how offline-saved network library songs remember their
  NAS origin; overwriting it would break them. First network origin wins;
  the cloud mapping still records the Drive file either way.
- **Auto-push defaults to off** — nothing leaves the device unasked.
  Disconnect keeps the files and mappings (sign-in restores the cloud
  library); the user deletes from Drive in Drive's own UI.
- **Uploads run while the app is alive** (same caveat as the Dart-side
  network upload path documented in `NETWORK_STORAGE.md`), one at a time
  over a resumable session with a byte-counting progress stream; the
  journal makes the next app start retry. No new background service.
- **401 handling**: one forced-refresh retry per upload; a revoked grant
  signs the service out with a message rather than looping failures.
- **SAF downloads** upload via `PlatformBridge.copyContentUriToTemp` and
  the temp file is removed afterwards; `network://` file paths are skipped
  at enqueue.
- **l10n**: new UI strings are English literals (the settings destination
  subtitle already follows this precedent for protocol names). ARB keys
  for the follow-up are listed below.
- **The `drive` network connection is service-managed**: the Cloud Storage
  sign-in saves/removes it; the Network storage form hides its protocol
  picker and address field and carries `driveFolderId` through a save, so
  browsing works but manual edits cannot corrupt it.

## Files

Created:

- `lib/services/drive/drive_api.dart` — OAuth loopback (PKCE) + Drive REST
  transport; no Flutter plugins, no Mornye service imports.
- `lib/services/drive/drive_service.dart` — session lifecycle (secure
  store), token refresh, folder, quota, connection registration, the
  reconciling upload entry point.
- `lib/services/network_storage_drive.dart` — part of
  `network_storage_service.dart`: Drive media target and listing parser.
- `lib/providers/drive_upload_provider.dart` — serial, journal-durable
  upload queue; refreshes the download history/library after each push.
- `lib/screens/drive/cloud_storage_screen.dart` — Settings → Cloud
  Storage.
- `docs/GOOGLE_DRIVE.md` — user guide + Google Cloud Console setup.

Modified:

- `lib/services/network_storage_service.dart` — `googleDrive` protocol,
  `driveFolderId` on `NetworkConnection`, `driveAccessToken` hook, Bearer
  in `_request`, Drive branch in `list()`/`_openRead()`, `_listDrive()`.
- `android/app/src/main/kotlin/com/zarz/mornye/NativeHistoryStore.kt` —
  `HISTORY_SCHEMA_VERSION = 20`, keeping the native finalizer contract
  in lockstep with the Dart schema.
- `rust_backend/crates/mobile/src/native_backup.rs` — accepts history
  schema v20 (and pre-migration 16..=19).
- `lib/services/history_schema.dart` — v20 `cloud_tracks`/`cloud_uploads`.
- `lib/services/history_database.dart` — `schemaVersion = 20`, cloud DAO.
- `lib/providers/download_queue_provider.dart` — completed-transition hook.
- `lib/screens/queue_tab_filter_sheet.dart` — Cloud chip.
- `lib/screens/queue_tab_helpers.dart`, `lib/providers/library_counts_provider.dart`
  — in-memory fallback excludes the cloud filter.
- `lib/services/library_queue_store.dart` — `EXISTS (cloud_tracks)` filter;
  local-branch gates treat `cloud` like `downloaded`.
- `lib/screens/settings/settings_tab.dart` — Cloud Storage destination.
- `lib/screens/network_storage_screen.dart` — protocol label, picker
  exclusion, drive-managed form guards.

## Suggested follow-ups

- ARB strings (en template + Crowdin): `cloudStorage`,
  `cloudStorageSubtitle`, `cloudDriveConnect`, `cloudDriveConnected`,
  `cloudDriveClientId`, `cloudDriveAutoPush`,
  `cloudDriveAutoPushSubtitle`, `cloudDriveFolder`,
  `cloudDriveStorageUsed`, `cloudDriveUploadQueue`,
  `cloudDriveRetryUploads`, `cloudDriveDisconnect`,
  `libraryFilterCloud`; then swap the literals in
  `cloud_storage_screen.dart`, `settings_tab.dart` and the filter chip and
  run `dart scripts/gen_l10n.dart`.
- Tests: `drive_api_test.dart` (token exchange/refresh shapes, upload
  error mapping — the client is injectable), `drive_upload_queue_test.dart`
  (journal round-trip, reconciliation, origin guard),
  `library_queue_store` cloud-filter queries, settings-page smoke tests,
  following `test/lastfm_*` and `test/radio_database_test.dart`.
- Uploads of tracks whose `origin_file_path` is a NAS source could gain a
  second-level fallback (Drive) via the `cloud_tracks` mapping at resolve
  time.
- Android: hold a foreground-service lease for long upload batches
  (`acquireNetworkEditWork`-style) if users report background kills.

---

# True Direct Streaming to Google Drive — Implementation Notes (v1.0.8)

The direct-streaming proposal (provider bytes → Drive resumable upload
session, never a complete local audio file) was implemented with the same
"audit first" discipline as the 5.5.0 integration. The audit's decisive
finding: **Mornye's provider bytes exist only inside the native Rust
download engine** — the extension provider contract (`file.download(url,
path)`) writes the staged, resumable, verified file, and every
post-download step (decryption, FFmpeg conversion, tag embedding,
ReplayGain) is file-based. A byte-for-byte provider→Drive pipe would need
a new cross-boundary chunk channel (Rust → JNI → Kotlin → Dart), a new
provider SDK surface, and would bypass every file-based guarantee.

So the shipped architecture lands the user-visible contract through the
proven `network://` destination machinery, with the **Drive side
implemented as a true chunked resumable streaming upload**:

- The download runs unchanged into an **app-private staging workdir**
  (`<app support>/drive_stream/<sha256(id)>/`, the NetworkDownloadStaging
  pattern) — never user-visible storage, deleted on confirmation.
- The finalized audio streams into a Drive resumable session through
  `DriveStreamUploader`: 8 MiB chunks (256 KiB multiples; final chunk the
  remainder), one chunk in flight (pull-based source = backpressure =
  bounded memory), per-chunk journal updates, per-chunk token freshness,
  one forced refresh on 401, exponential backoff on 5xx/429, 404/410
  answered by a fresh session.
- Durability: `DriveStreamUploadJournal` — plain-JSON metadata under the
  staging root, **session URIs in the platform secure store** (a session
  URI is a live credential). The queue item persists across restarts,
  short-circuits into staging, and the uploader resumes from **Drive's
  own confirmed offset** (empty `Content-Range: bytes */total` probe,
  `Range` answer). An expired session restarts the transfer; the
  same-name/same-size reconciliation keeps retries from duplicating.
- History: the row is written with `filePath = network://drive/...` and
  `storageMode 'network'` (the NAS destination contract — zero player
  changes), plus a `cloud_tracks` mapping so the Cloud filter lists it.
- Recovery: the queue is the primary engine (its persisted item resumes);
  `DriveStreamRecovery` sweeps orphaned staging dirs and marks
  gone-staged-file journal entries as failures with their own reason.

## Files

Created:

- `lib/models/download_destination.dart` — destination model + resolution
  (direct streaming wins while connected; falls back on sign-out).
- `lib/services/download_stream_service.dart` — `DownloadStreamSource`
  abstraction (stream/length/name/mime/cancel), `FileDownloadStreamSource`
  (resume-offset capable), audio MIME map.
- `lib/services/drive/drive_upload_session.dart` — one session's state
  machine: append with retries, 401 refresh, expiry detection.
- `lib/services/drive/drive_stream_upload.dart` — `DriveStreamUploader`:
  source factory → session → journal → progress; reconciliation.
- `lib/services/drive_stream_upload_journal.dart` — durable journal +
  secure-store session URIs + staging workdir helper.
- `lib/services/drive_stream_staging.dart` — the queue-side handoff
  (NetworkDownloadStaging's Drive sibling): prepare/read/publish/discard.
- `lib/services/drive/drive_stream_recovery.dart` — startup sweep.
- `lib/providers/drive_stream_download_provider.dart` — live transfer
  state for the Cloud Storage page.
- Tests: `test/drive_stream_upload_protocol_test.dart` (a loopback
  stand-in for Google's resumable protocol: 308/Range handshake,
  Content-Range arithmetic, 401 refresh, expiry restart, resume-from-
  confirmed-offset, reconciliation), `test/drive_stream_upload_journal_test.dart`,
  `test/download_stream_service_test.dart`.

Modified:

- `lib/services/drive/drive_api.dart` — resumable session transport:
  `initiateResumableSession` (X-Upload-Content-Length/Type hints),
  `putSessionChunk` (Content-Range, per-chunk timeout), `querySessionStatus`
  (`bytes */total`), 308 `Range` parsing, `DriveSessionStep`.
- `lib/services/drive/drive_service.dart` — `directStreamingDownloads`
  setting (drive_settings_v1, turns Auto-push off), `uploadStream` facade
  (folder ensure + one 404 self-heal round).
- `lib/models/download_item.dart` (+ `.g.dart`, hand-matched to the
  generator's shape) — `driveStream` flag, captured at enqueue.
- `lib/providers/download_queue_provider.dart` — enqueue-time destination
  resolution; imports.
- `lib/providers/download_queue_provider_single_item.dart` — staging
  output target, restart short-circuit, completion branch
  (prepare → publish with checkpoint/progress → history), replay-gain and
  discard parity with network downloads.
- `lib/screens/drive/cloud_storage_screen.dart` — Direct streaming
  switch (with confirmation), live transfers, interrupted transfers.
- `lib/screens/settings/files_settings_page.dart` — destination row.
- `lib/screens/queue_tab_item_widgets.dart` — "Uploading to Google Drive"
  progress line.
- `lib/main.dart` — `DriveStreamRecovery` after the Drive session restore.

## Design decisions worth reviewing

- **Staged streaming, not byte-piping.** The staged file is the provider
  contract's own output; deleting it on confirmation delivers the "no
  local audio kept" contract without breaking extensions, decryption,
  conversion or verification. A future native chunk channel can replace
  the source half of `DownloadStreamSource` without touching the uploader.
- **The queue is the recovery engine** (as for NAS destinations): its
  persisted item re-runs, staging short-circuits, the uploader resumes
  from Drive's confirmed offset. Journal-level re-publish was rejected:
  history building is queue-internal (`_historyItemFromResult`).
- **`driveStream` is captured at enqueue** so a mid-queue settings change
  never reroutes an item already in flight toward Drive.
- **Auto-push turns off when direct streaming turns on** — one
  destination, one switch racing the files.
- **No schema v21**: `cloud_tracks.local_path` keys the `network://drive/`
  source itself; the v20 contract stays untouched.

## Suggested follow-ups (streaming)

- Native provider chunk channel (`file.stream(url)` or a sink mode in
  `crates/extensions/src/download.rs`) for true no-staging streaming;
  `DownloadStreamSource` is ready for it.
- Re-download recovery: journal records carry `trackId`/`service`; a
  "re-fetch" strategy could re-enqueue the download instead of failing
  when the staged file is gone.
- ARB strings for the direct-streaming rows.
- `.lrc` sidecar uploads (a second small resumable session per track).
