# Mornye Music for LG webOS TV

Mornye Music is a music player for LG webOS TVs, designed for the big screen and Magic Remote. Version **1.8.0** requests and polls Google's TV device sign-in directly from the TV, so manually entered TV credentials no longer require a phone helper. Public playback remains legacy-URL-first with a `webContentLink` fallback. The player adds a dedicated Lyrics page, embedded MP3 ID3 and FLAC Vorbis-comment / cover parsing, M4A lyric / cover atom support, an upcoming-queue panel, explicit media-key handling and loaded / playing status updates. Embedded metadata reads are best-effort and do not interrupt audio playback.

## Features

- Built-in Google Drive connection using Google's **TVs and Limited Input devices** OAuth device flow.
- Android 8.0+ companion with Google Drive permission grant through Google Play services and a native Android audio document picker.
- TV-side Android helper address pre-filled as `http://192.168.1.20:8788`, with a connection test and pairing-code workflow.
- Public Google Drive files and nested shared-folder scanning directly from the IPK, including Drive resource keys from `resourcekey=` shared links. The phone/PC helper is only needed for one-time source-catalog transfer; it is not used for public browsing or playback.
- Phone-selected audio streams from Android to the TV over the same private LAN; the helper must remain running during this separate phone-audio playback mode.
- The app recognises common file extensions including FLAC, MP3, M4A/M4B, AAC, WAV, OGG/OGA, Opus, WebM audio, WMA, AIFF, ALAC, APE, WavPack, AMR, 3GP and MIDI. LG's webOS TV 4.0 spec documents native audio support for FLAC, MP3, PCM WAV, OGG/Vorbis and WMA; AAC/AMR are listed in certain MP4/3GP containers. The remaining extensions are experimental and require a firmware codec. See the [LG webOS TV 4.0 AV format table](https://webostv.developer.lge.com/develop/specifications/video-audio-40).
- Optional Google Picker on the TV for firmware/browser combinations where the hosted Picker library works.
- Home, Search, Your Library, Favorites, Play Queue, Now Playing, Lyrics and dedicated Settings navigation.
- Now Playing preview of upcoming tracks, synchronized display for embedded LRC lyrics, embedded cover art, plus clear Loaded / Playing / Buffering status updates.
- Persistent mini-player, shuffle, repeat, recent history and local settings.
- Mornye Afterhours interface with warm ink, ember, ivory and muted-violet tones, oversized editorial type and sleeve-inspired track visuals.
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

The player code targets webOS TV 4.x / Chromium 53 and avoids modern JavaScript syntax and CSS features unavailable on that browser. The interface uses established flex layouts, gradients and borders rather than CSS Grid, `gap` or `backdrop-filter`. Embedded MP3 ID3 tags (APIC cover and USLT/TXXX lyrics), FLAC Vorbis comments and PICTURE blocks, and basic M4A `covr` / `©lyr` atoms are read from the first 2 MB via the Drive API when the TV browser permits the request. Larger files, inaccessible metadata endpoints and unsupported containers may not expose tags; a metadata failure never blocks audio playback. LRC timestamps are highlighted during playback. Google services and firmware network stacks can change independently, so private Picker behavior and audio codec support should be tested on the target TV.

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
