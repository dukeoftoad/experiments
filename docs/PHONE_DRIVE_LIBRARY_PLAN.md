# Phone-authorized Google Drive library for Mornye Music

Status: Android phone browser, recursive Drive catalogue and local-helper streaming are under implementation on `feat/webos-google-drive-music-player`, PR #1. The Android folder flow uses Google's restricted read-only Drive scope; it does not use the mobile Drive Picker.

## Product model

The Android phone is the Google sign-in, folder-selection and Drive-access surface. The LG webOS TV is the remote-control and playback surface. Users sign in on the phone, browse Drive, add the music folders they want, start the private-LAN helper, and pair the TV with URL + PIN.

The phone fetches Drive metadata and audio. The TV receives only the selected track catalogue and audio from the paired phone helper. Google access tokens and refresh credentials are never sent to the TV, QR code, public URL or playback request.

## Repository discovery

### Mornye Music

The current branch contains:

- `mornye-phone/`: Android Kotlin/Jetpack Compose companion, Google Play services authorization, foreground helper service and LAN HTTP server.
- `webos/`: LG webOS app with Home, Search, Library, Favorites, Queue, Now Playing, Lyrics, Settings and the existing phone-helper client.
- Existing helper behavior: private-LAN filtering, eight-digit pairing code, lockout after repeated invalid attempts, separate setup/library bearer tokens, a selected-track catalogue endpoint and HTTP byte-range audio streaming.
- Existing individual Android document-picker selections remain a compatibility source. Public shared Drive links and the PC helper remain separate legacy sources.

The Android Google Photos companion in `dukeoftoad/LGPhotoAPP` is an MIT-licensed Kotlin/Compose app. It provides useful patterns for pairing, helper reliability, status UI, encrypted preferences, QR handling and diagnostics. Its Google Photos Picker session and photo-media APIs are not a Drive folder permission model. Retain its copyright/third-party notices if adapting any code.

## Google authorization decision

The Android/mobile Google Drive Picker supports folder selection, but that flow is constrained to the `drive.file` scope. That scope does not reliably authorize recursive listing and downloading of every child under a selected parent folder. A “pick one folder and assume every descendant is accessible” implementation is not a sound basis for a music library.

The implemented product direction is therefore:

1. The phone requests `https://www.googleapis.com/auth/drive.readonly` using Google Play services AuthorizationClient.
2. The phone displays a custom Drive browser with **My Drive** and **Shared with me**, folder navigation, multi-select and pagination.
3. The user explicitly adds selected folder roots to Mornye's local music library.
4. Drive API v3 lists children under those roots and recursively descends into nested folders, with page-token handling and duplicate protection.
5. The phone streams an audio file with the user's Google authorization. It checks the requested Drive file ID against the saved selected-track catalogue before serving it to the TV.

### Important scope disclosure

Google classifies `drive.readonly` as a **restricted scope**. It is read-only but is technically account-wide; Google does not provide a recursive folder-only OAuth scope for this phone-side Drive API flow. Mornye's folder-root selection restricts what the app indexes and exposes through its own catalogue, but it does not narrow the OAuth grant at Google's authorization layer.

The phone UI and documentation must state this clearly before the user proceeds. Users should grant it only if they accept whole-Drive read-only access. Public distribution requires Google's restricted-scope verification process and any security assessment that applies. A development/test configuration should add the user's Google account as a consent-screen test user. Do not silently downgrade to `drive.file` or imply that Google itself restricts the token to selected folders.

Official references:

- [Google Drive API scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)
- [Google Drive search and listing](https://developers.google.com/workspace/drive/api/guides/search-files)
- [Google Drive Picker in desktop/mobile apps](https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker)

## Current phone implementation

### Android folder browser

- Google authorization is initiated on the phone.
- The current access token is held in process memory, not written to SharedPreferences or returned to the TV.
- Folder browsing supports My Drive and Shared with me roots, opening nested folders, multi-select, back navigation and `nextPageToken` pagination.
- The selected root folder IDs/names and discovered track metadata are saved locally.
- The scan descends into nested folders and handles pagination, repeated tokens, duplicate files, common audio MIME types/extensions and bounded depth/item/track counts.
- The user can change selected roots, rescan or clear the local library.
- Existing individual document selection remains separate and can be combined with the Drive folder catalogue.

### Phone helper integration

The Drive catalogue is merged into the helper's existing `GET /api/library` response. Existing selected-file streams remain supported. Drive audio goes through the same `GET /api/audio/{id}` endpoint; the phone checks the requested ID against the selected catalogue, fetches the file from Drive, forwards Range requests and returns partial-content headers to the TV.

The phone does not provide Drive share URLs, access tokens or refresh credentials to the TV. The local helper continues to require pairing and private-LAN access. No cloud relay or router port forwarding is introduced.

## LG webOS TV experience

Maintain the TV's ES5-compatible JavaScript and existing pairing protocol. The TV should not need a Google sign-in for the phone-authorized library.

The desired library experience is:

- Home: continue listening, recently played, recently added and selected folder shelves.
- Library: folder/root navigation, albums, artists and all tracks with breadcrumbs, counts and sorting.
- Search: fast local catalogue search and helpful empty states.
- Now Playing: artwork, track/album/artist, progress, format/stream state, queue preview and explicit playback controls.
- Queue: reorder, remove, play next and clear.
- Lyrics: timed LRC highlighting and readable fallback.
- Settings / Connect phone: URL + PIN pairing, connected phone state, selected folder names, track count, rescan, disconnect and diagnostics.

Across the app: deliberate focus order, a clear high-contrast focus ring, Magic Remote navigation and Back behavior, media-key support, no focus traps, and explicit Loading, Empty, Offline, Revoked and Error states. Design at TV viewing distance for the target resolution; do not stretch a mobile layout across the screen.

## Security and privacy requirements

- Never transfer the phone's Google token to the TV.
- Keep the Google token in phone memory; do not put it in logs, QR codes, preferences or playback URLs.
- Store only selected roots and catalogue metadata locally.
- Enforce selected-track membership before every Drive stream.
- Require the paired TV's library capability for catalogue/audio routes; retain private-network restrictions and pairing lockout.
- Preserve the existing Range/206/Content-Range behavior for TV seeking.
- Clear the selected roots and metadata when the user disconnects/clears the library. The user can separately revoke Google's grant in their Google Account.
- Do not add cloud relay, public access or router port forwarding.

## Delivery stages and acceptance

### Stage 1 — Phone folder access
- Read-only scope disclosure is visible before consent.
- Test account can authorize successfully.
- My Drive and Shared with me folder roots display; navigation and pagination work.
- Multiple chosen roots are saved and restored.
- A nested folder test confirms listing and download with the read-only grant.

### Stage 2 — Catalogue and streaming
- Recursive scan handles paging, duplicates, deleted/moved items, throttling and reasonable size limits.
- Library listing includes folder path/metadata for each selected track.
- Range requests and seeking work through the paired helper.
- No Google credential appears in TV traffic or logs.
- Token expiry/re-authorization produces a clear phone-side recovery action.

### Stage 3 — TV library integration
- TV pairs over the existing URL + PIN flow.
- TV displays phone catalogue entries and folder context.
- Phone-selected Drive tracks play and seek without direct TV OAuth.
- Public shared sources and individual selected-file sources remain intact.

### Stage 4 — TV UI/UX finish
- Hand-crafted Home, Library, Search, Queue, Now Playing, Lyrics and Settings.
- Focus traversal and Magic Remote behavior verified.
- Every loading, empty, offline, denied, revoked and error state includes a useful recovery action.

### Stage 5 — Build and device validation
- Android APK compiles and lint runs.
- webOS static/ES5 checks and IPK build pass.
- Install APK on a physical Android device; complete OAuth, folder browsing, selected-root scan and playback tests.
- Install IPK on the target LG TV; verify browse, play, pause, seek, queue, Back and reconnection.
- Do not claim physical-device compatibility until these tests are completed.

## Migration and compatibility

Keep the existing selected-file URI source, public shared Drive URLs and PC helper working. Do not break the existing `/api/library` and `/api/audio/{id}` phone protocol. Make any future TV folder-tree endpoints versioned and additive. All implementation work remains on `feat/webos-google-drive-music-player` so PR #1 remains the review target.
