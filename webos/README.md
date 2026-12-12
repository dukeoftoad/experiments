# Mornye Music for LG webOS TV

Mornye Music is a music player for LG webOS TVs, designed for the big screen and Magic Remote. Version **2.1.0** makes playback look and feel like the streaming giants: Now Playing sits on a **Spotify-style ambient scene** — blurred cover art when the file has it, otherwise one of five cinematic per-song gradient night scenes — and the persistent mini player carries the **full control set** (favorite, lyrics, shuffle, repeat, sleep timer, volume) on every page. Home is a live dashboard with a clock, resume action, shuffle-everything and favorites-radio quick actions and collection stats. Lyrics now handle **enhanced word-timed LRC** (`v1: <00:14.301>word…` files render as clean, synced, seekable lines), and rendering is dramatically faster: unchanged lists are skipped and playback changes surgically update rows instead of rebuilding them. Saved public Drive sources stay managed and auto-rescanned, covers resolve embedded → `thumbnailLink` → folder art, and the app ships a neon **HD icon** and a cinematic **boot splash**. Google's TV device sign-in still runs directly from the TV and the phone / PC companion is optional, collapsed and marked legacy. Everything stays ES5 for legacy webOS 4.x / 5.x (05.xx) TVs, and metadata reads never interrupt playback.

## Features

- **Ambient Now Playing scene**: per-song backdrop — blurred cover art behind a shade layer when available, otherwise a cinematic crimson/violet/teal/amber/magenta night scene seeded from the track, themed for each TV skin.
- **Full mini player controls** on every page: favorite, lyrics, shuffle, repeat, sleep timer and the volume shortcut beside transport and seek.
- **Live Home dashboard**: clock with weekday and date, Resume playback, Shuffle everything, Favorites radio, favorites / sources / in-queue stats, deeper recently-in-rotation shelf with a clear action.
- Built-in Google Drive connection using Google's **TVs and Limited Input devices** OAuth device flow.
- **Managed public library**: saved public folders and files with per-source Rescan / Rename / Remove in Settings, automatic staggered rescans on every start, per-source error status, and a Library sources shelf with track counts.
- Public Google Drive files and nested shared-folder scanning directly from the IPK, including Drive resource keys from `resourcekey=` shared links. The phone/PC helper is not needed for public browsing or playback.
- Optional Android 8.0+ companion (collapsed under **Settings → Optional legacy companion**) for transferring phone-selected music or bulk public links over the home LAN.
- Play next on every track row and on Now Playing; Move up / Move down queue reordering on the Play Queue and the Up Next panel, with Magic Remote focus staying on the moved row; Jump to playing on the queue.
- Sleep timer on Now Playing: 15 / 30 / 60 minutes with a live countdown chip, gentle volume fade-out and a clean pause; cancel anytime.
- Full-page Lyrics view with big S/M/L serif text (remembered per TV), bold centered active line, edge fade masks, OK-on-a-line seeking, and a robust LRC parser (multi-format timestamps, multiple stamps per line, `[offset:]`, metadata and word-timing tags stripped, clean plain-text fallback).
- Integrated mini-lyrics panel on Now Playing showing the active line plus the next two, expanding into the full view, with a spinning vinyl beside the sleeve while playing.
- The side rail auto-collapses to a 72-px icon strip after six idle seconds (staying open while the remote focus or pointer is inside it) and can be pinned via **Settings → Appearance → Side rail**.
- Three TV themes in **Settings → Appearance** — Afterhours (warm ember, now with saturated glowing sleeves), Sleek (ionic blue · crisp) and Verdant (deep moss · classic) — restyling the whole interface instantly.
- The bottom mini-player slides away while the Now Playing page is open and returns on every other page; clicking it opens Now Playing with focus on the play control.
- Magic Remote BACK (461) and Esc walk back through visited pages before returning Home.
- Cover art chain: embedded ID3/FLAC/M4A art → Drive `thumbnailLink` → folder `cover.jpg` / `folder.jpg` / `front.png`, plus a downscaled thumbnail cache across lists and quiet up-next prefetching.
- Home, Search, Your Library, Favorites, Play Queue, Now Playing, Lyrics and dedicated Settings navigation.
- Now Playing preview of upcoming tracks with cover thumbnails, a format badge, synchronized LRC lyrics, plus clear Loaded / Playing / Buffering status updates.
- Persistent mini-player, shuffle, repeat, recent history and local settings.
- Mornye editorial interface with oversized type and sleeve-inspired track visuals, in three selectable themes.
- ES5 JavaScript for older LG webOS TV browsers.

## Google Cloud setup

Use one Google Cloud project for the Drive API and the two separate OAuth clients.

1. Enable **Google Drive API** and, when using the TV's optional Picker, **Google Picker API**.
2. Configure the Google Auth Platform consent screen. While the app is in testing mode, add the Google account you will authorize as a test user.
3. Create a TV OAuth client with application type **TVs and Limited Input devices**. Copy both its client ID and client secret; enter them on the TV or in Mornye Setup for transfer. The token exchange includes this client secret as required by Google's device-flow documentation. Do not replace this credential with an Android, Web or Desktop client.
4. Create a separate OAuth client with application type **Android** for package `com.mornye.setup`. Add the SHA-1 signing-certificate fingerprint printed by the **Print Android APK signing certificate fingerprint** step in the GitHub Actions APK build. The Android permission screen uses this client; it is distinct from the TV device-flow client.
5. Create an API key for Drive API requests and note the project's numeric project number. The same key is used by the Android helper and the optional TV Picker. Restrict it to the Drive API and (if used) Google Picker API. This version shares one key across the phone helper and TV Picker, so do not apply an Android-only or HTTP-referrer-only application restriction to that shared key.
6. On the TV, open **Settings → Configure from Android phone**. The phone helper address is pre-filled as `http://192.168.1.20:8788`. Reserve that address for the phone in your router's DHCP settings so it remains stable. Open Settings and use **Test phone connection** to verify the helper before pairing.

The TV's limited-input client secret is required by Google's token-poll request. Mornye keeps it in local TV settings and transfers it only over the paired home-LAN helper when using phone setup.

## Android phone setup

Install the **Mornye Setup** APK on Android 8.0 or later.

1. Open Mornye Setup and enter the TV OAuth client ID, API key and numeric project number. Select **Save TV configuration**.
2. Select **Grant Google Drive permission** and complete Google's Android account/consent screen. This is an Android app permission; it is separate from the TV's own sign-in approval.
3. Select **Choose audio from Drive**. Android opens its system document picker. Choose the Google Drive provider and select one or more audio files. The Google Drive app/provider must be installed on the phone and signed in. Android grants Mornye read access only to the files you choose.
4. Select **Start helper**. The app shows its local URL, QR code and an 8-digit pairing code.
5. Keep the phone and TV on the same home network. On the TV, use **Test phone connection**, enter the pairing code, then select **Import TV setup** if the TV's Google Cloud values are not already saved.
6. Select **Load selected phone music** to add the chosen files to the TV library. The TV can then play these files through the phone's local helper.
7. Keep Mornye Setup and its helper running while playing phone-selected audio. Stop the helper when finished.

The native Android picker is a system document picker, not the hosted Google Picker JavaScript UI. The phone's Google access token is not written to app preferences or sent to the TV. The selected file URIs remain on the phone; the TV gets track labels and a short-lived local-network stream capability.

## Google sign-in on the TV

For the TV's own private Drive session, select **Connect Google Drive** in TV Settings. Mornye sends the device-code request and token polling directly to Google's OAuth endpoints from the TV browser. The device-code request contains `client_id` and the `drive.file` scope; token polling contains the matching client ID, client secret, device code and device grant type. Open Google's verification page on any phone, tablet or computer and enter the code. The TV stores its own refresh token locally. No Mornye phone helper or PC companion is required for Google sign-in. If a specific legacy firmware cannot reach Google's OAuth endpoint because of TLS, network or browser CORS support, the app reports that separately; manual credentials cannot bypass a browser/network restriction.

## Public Drive music

- For one public audio file, paste its Google Drive share link into **Your Library → Add music → Shared audio file**.
- For a public folder, share it as **Anyone with the link – Viewer**, paste the folder link into **Shared folder**, and choose **Load folder**.
- Keep the original share link, including any `resourcekey=` value. Mornye sends Drive's `X-Goog-Drive-Resource-Keys` header when a shared file or folder requires it.
- The phone/PC helper is optional and transfers a public source catalog once; the TV then queries Google Drive API directly and plays public file URLs without the helper. Folder listing uses `X-Goog-Drive-Resource-Keys` for shared links when required. Direct listing depends on the legacy webOS browser's TLS and CORS implementation; test the IPK on the actual TV. The Google API key must have Drive API enabled and allowed by its API-key restrictions.
- Public shared-folder scanning does not give Mornye access to every private Drive file. Private TV access remains limited to files explicitly selected in Google Picker or the Android picker.

## Local-network security

The helper listens on the phone's LAN interface and rejects non-private network clients. It requires an eight-digit pairing code, locks after repeated incorrect attempts, and issues a short-lived bearer capability for setup import and a separate time-limited session for music/Google relay endpoints. No cloud relay or router port-forwarding is used. The phone's Google authorization token is not sent to the TV; the TV's own Google token remains local to the TV.

## Legacy TV compatibility

The player code targets legacy webOS TV 4.x and 5.x (05.xx firmware) / Chromium 53+ and avoids modern JavaScript syntax and CSS features unavailable on those browsers. The interface uses established flex layouts, gradients, CSS animations and borders rather than CSS Grid, `gap` or `backdrop-filter`. Embedded MP3 ID3 tags (APIC cover, USLT/TXXX lyrics, and ID3v2.2 PIC/SLT frames), FLAC Vorbis comments and PICTURE blocks, and M4A `covr` / `©lyr` atoms are read via the Drive API when the TV browser permits the request — from the first 2 MB, and when an M4A keeps its `moov` atom at the end of the file, from a final 1.5 MB tail request as well. Phone-library tracks read their tags through the helper audio stream, which serves CORS allow-all with Range support. When a file carries no embedded art, the Drive `thumbnailLink` captured at scan time and per-folder `cover.jpg` / `folder.jpg` / `front.png` art fill the gap; `thumbnailLink` URLs are short-lived and are never persisted. Covers up to about 1.6 MB are shown; a downscaled 176-px JPEG thumbnail is cached on the TV so previously played tracks show artwork across lists, and the up-next track's cover is prefetched quietly after playback starts. Inaccessible metadata endpoints and unsupported containers may not expose tags; a metadata failure never blocks audio playback. LRC timestamps are highlighted, centered and auto-scrolled during playback. Startup rescans of saved public sources are staggered, abort quietly when the network is down, and always keep the last saved queue playable. Google services and firmware network stacks can change independently, so private Picker behavior and audio codec support should be tested on the target TV.

## Build and install

Install LG's maintained CLI:

```sh
npm install -g @webos-tools/cli
```

From the repository root, build the IPK:

```sh
sh webos/package.sh
```

The build creates `dist/mornye-music-webos.ipk`. Install that file using LG webOS developer tools or your preferred deployment workflow.
