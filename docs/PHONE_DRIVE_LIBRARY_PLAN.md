# Phone-authorized Google Drive folders for Mornye Music

Status: discovery complete; implementation plan recorded. Build work remains on
`feat/webos-google-drive-music-player` and PR #1.

## Product decision

The Android companion is the Google sign-in and folder-permission surface. The
LG webOS TV is the remote-control and playback surface. A user signs in on the
phone, selects one or more Google Drive music folders, pairs the TV on the home
LAN, and browses/plays that selected library on the TV.

The TV must not receive the Google access token, refresh token, password,
Android document URI, or OAuth client secret. It receives only a short-lived
per-TV capability for the paired phone's music API.

## Repository discovery

### Mornye Music

The current Mornye branch already contains:

- `mornye-phone/`: Android companion, Compose screen, Google permission button,
  helper foreground service, and LAN HTTP server.
- `webos/`: the LG webOS app with library, queue, Now Playing, Lyrics, Settings,
  remote-key handling and the current phone-helper client.
- The current phone flow grants `drive.file` but then uses Android's
  multi-document picker to select individual files. It stores persisted
  document URIs and exposes a list of selected tracks from the phone helper.
- The helper already has private-LAN filtering, an eight-digit pairing code,
  lockout after bad attempts, separate setup/library tokens and HTTP byte-range
  streaming for audio.

The gap is folder roots and recursive Drive browsing. The current file-URI list
does not represent a folder-authorized cloud library.

### LG GPhotos Android companion

The private `dukeoftoad/LGPhotoAPP` repository is accessible through the
**toad** GitHub connection. Its current `main` source is Kotlin/Jetpack Compose
and its README identifies it as the Android phone-hosted helper for the
separate LG webOS Google Photos app.

Reusable engineering patterns:

- Google account flow with PKCE/AppAuth, token refresh and sign-out state.
- Encrypted token storage using Android Keystore-backed encryption.
- Pairing manager with code rotation, rate limiting, revoke/unpair controls.
- LAN helper service and HTTP server, endpoint rate limiting and diagnostics.
- Foreground service, keep-awake/Wi-Fi reliability controls.
- QR pairing, status dashboard, polished Material 3 theme and settings patterns.
- Bounded on-device LRU media cache with persisted index/playlist.

The repository is MIT licensed. Any copied or adapted portions must retain its
copyright and MIT permission notice. Third-party notices must be reviewed when
reusing dependencies.

Do not copy its Google Photos API code as the Drive integration. That app uses
the Google Photos Picker API and the `photospicker.mediaitems.readonly` scope;
it selects photo/video media items, not Google Drive music folders. Its picker
session, expiring photo base URLs and photo cache are not the Drive folder
permission model.

The corresponding webOS photo app is referenced as
`Ravi-katta-dev/lg-Gphotos` in the Android companion README. That repository
returned 404 using the authorised **toad** GitHub connection, so its IPK source
and exact TV-side HTTP contract have not yet been inspected. Do not silently
switch GitHub identities. Mornye's existing webOS client remains the source of
truth unless that TV repository is made readable to the toad account.

## Google Drive authorization design

Use the Android Google Picker integration, not the Google Photos Picker.

1. Sign in from Android using the app's Android OAuth client and Google Identity
   authorization result handling.
2. Request only
   `https://www.googleapis.com/auth/drive.file`.
3. Configure the Android `AuthorizationRequest` with Google's
   `PICKER_OAUTH_TRIGGER` resource parameter and
   `PICKER_ALLOW_FOLDER_SELECTION`; offer multiple folder selection.
4. Read `picked_file_ids` from the authorization result. Treat these as the
   user-approved root folder IDs; persist folder identity and display metadata,
   not a broad Drive listing.
5. Use Drive API v3 `files.list` with a parent query for each approved folder,
   `trashed = false`, selected metadata fields and `nextPageToken`
   pagination. Recurse into subfolders while retaining the selected roots as
   the authorization boundary.
6. Verify in an instrumented integration test that listing and downloading
   descendants succeeds with the picker-granted `drive.file` token, including
   a nested folder. If Google does not expose descendants for a supported
   folder/shared-drive arrangement, show a precise permission limitation and
   do not silently fall back to a full-drive scan.
7. Download/stream audio through the phone's authenticated Drive client using
   `files.get?alt=media`. Implement correct upstream range handling so the TV
   can seek without downloading the whole track first.

Google's current documentation says the Android/mobile Picker supports folder
selection with `PICKER_ALLOW_FOLDER_SELECTION`, returns `picked_file_ids`,
and permits only `drive.file` for that flow. Google's Drive scope guidance
classifies `drive.file` as non-sensitive and `drive.readonly` as restricted.
Therefore, do not request `drive.readonly` by default. It would grant access to
all Drive files, not just the music folders chosen by the user.

Official references:
- https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker
- https://developers.google.com/workspace/drive/api/guides/api-specific-auth
- https://developers.google.com/workspace/drive/api/guides/search-files

## Phone-to-TV architecture

### Phone (Android APK)

- Replace individual-file-only selection with a dedicated **Drive Library**
  screen: account status, folder picker, selected-folder list, rescan, remove,
  reconnect/reauthorize and disconnect.
- Store OAuth access/refresh tokens only in the encrypted Android token store.
  Do not serialize tokens into preferences, pairing QR codes, logs or TV
  responses.
- Build a Drive repository layer for folder listing, recursion, pagination,
  track metadata and media downloads.
- Persist a local catalogue keyed by Drive file ID and selected root ID. Store
  names, MIME type, size, modified time, parent IDs and resource key where
  present. Handle duplicate file IDs across roots.
- Run scanning in bounded background work with visible progress, retry and
  cancellation. Add incremental Drive Changes API sync only after the initial
  full scan is reliable.
- Keep the existing foreground helper service and network reliability controls.
  Cache metadata and artwork with an explicit size limit. Stream audio on demand;
  do not cache entire large albums by default.
- Pair each TV with a separate expiring token/session. Provide rotate/revoke and
  clear connected-device state on unpair.

### Local helper API

Keep this LAN-only: no cloud relay and no router port forwarding. Preserve the
existing pairing-code rate limit and constant-time comparison. QR contains the
helper address only; the pairing PIN remains separate.

Add versioned endpoints for:
- TV pairing and capability issuance.
- Library roots and folder contents, with pagination.
- Track metadata, embedded artwork and embedded/external lyrics where
  available.
- Audio stream with HTTP Range / 206 / Content-Range support.
- Library scan status, rescan and session health.

Every media and catalogue endpoint must validate the current TV capability,
enforce expiry and reject IDs outside the user's selected folder roots.
The phone fetches Google data; the TV never calls Google with the phone's token.

### LG webOS IPK

Keep the TV as an ES5-compatible web app for the target legacy webOS firmware.

- Make **Connect phone** the primary account/library setup action.
- Show pairing QR, separate PIN, connected phone, authorised folder names,
  track count and sync status.
- Replace the current individual-phone-track assumption with a browsable
  library model: roots → folders → albums/artists/tracks.
- Preserve public shared Drive sources as a separate source type.
- Keep direct TV Google OAuth only as an advanced/legacy fallback; it must not
  be required for the phone-authorised flow.
- Maintain existing Now Playing, queue, Lyrics and Magic Remote behavior.

## Hand-crafted TV experience

Design for 1920×1080 viewing distance and Magic Remote, not a mobile layout
stretched to television size.

- **Home:** featured listening shelf, recently played, recently added, pinned
  folders and a single resume-listening action.
- **Library:** source/folder browser, albums, artists and an all-tracks view;
  clear breadcrumbs, counts, sorting and empty states.
- **Search:** fast local catalogue search, keyboard-friendly input and clear
  no-results state.
- **Now Playing:** large artwork, track/album/artist, playback position,
  format/stream state, queue preview and explicit play/pause/previous/next.
- **Lyrics:** timed LRC highlighting, readable line spacing and fallback text
  when no lyrics exist.
- **Queue:** reorder, remove, play next, clear and persistent queue state.
- **Settings / Connect phone:** QR pairing, account/folder status, rescan,
  reconnect, revoke and diagnostics.
- Across all screens: deliberate focus order, visible high-contrast focus ring,
  remote Back behavior, no focus traps, remote media keys, clear Loading /
  Loaded / Buffering / Offline / Error states, and no tiny touch-only controls.

## Delivery phases and acceptance criteria

### Phase 1 — Drive folder authorization
- Phone sign-in works through Android's system authorization experience.
- User can select multiple Drive folders and see them in a persistent list.
- A nested-folder test proves listing and audio download using only the Picker
  grant. Revoking access removes the catalogue/session and produces an
  actionable reconnect state.

### Phase 2 — Catalogue and secure streaming
- Recursive scan handles pagination, duplicates, large folders, shared drives
  where supported, deleted/moved files and API throttling.
- TV sessions are independent, expiring and revocable.
- Range requests support seeking; expired Google tokens refresh on the phone;
  no Google token appears in TV traffic or logs.

### Phase 3 — TV library integration
- TV pairs using QR + PIN, lists phone-approved roots and browses folders.
- Track playback, seeking, reconnect and rescan work without direct TV OAuth.
- Public shared folders remain separate and continue to work.

### Phase 4 — TV UI/UX finish
- Hand-crafted Home, Library, Search, Queue, Now Playing, Lyrics and Settings.
- Remote focus and media-key tests cover all main paths.
- Every loading, empty, offline, denied, revoked and error state has a useful
  explanation and recovery action.

### Phase 5 — Package and device validation
- Run Android unit/instrumentation tests, lint and APK build.
- Run webOS ES5/DOM/focus/CSS checks and produce the installable IPK.
- Verify artifacts, hashes and install metadata.
- Complete physical TV and Android device testing before claiming hardware
  compatibility.

## Migration and compatibility

- Preserve existing selected-file URI playback as a temporary compatibility
  source until the Drive folder path passes end-to-end tests.
- Preserve public Drive links and the PC helper as separate legacy sources.
- Do not make a schema migration that destroys existing saved tracks or source
  definitions; add versioned catalogue/session structures.
- Do not move this work to a new branch. Commit implementation increments to
  `feat/webos-google-drive-music-player` so PR #1 remains the review target.

## Immediate implementation order

1. Implement the Android Picker folder-selection result and encrypted token
   lifecycle.
2. Implement one-root, one-level Drive listing and file download test.
3. Add recursive scanning, pagination and local catalogue persistence.
4. Extend the helper API with folder/tree and authenticated Range-stream routes.
5. Replace the TV's phone-selected-track import with the phone library browser.
6. Polish the phone and TV screens, then build both APK and IPK in CI.
