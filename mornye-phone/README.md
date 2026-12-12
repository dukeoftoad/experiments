# Mornye Setup for Android

Mornye Setup version **1.3.0** targets Android API 36 and adds a public Google Drive file/folder source manager.

Mornye Setup is the Android companion for **Mornye Music on LG webOS TV**. It lets you choose local/Drive audio on the phone, manage public Google Drive file/folder links, transfer the TV's Google configuration and public source catalog, and stream only phone-selected audio over your home LAN.

## Requirements

- Android 8.0 (API 26) or later.
- Google Play services for the Google authorization screen.
- Google Play services updated enough to support the Android Google Drive Picker folder-selection flow.
- Phone and LG TV connected to the same home router/LAN.

## One-time Google Cloud setup

Use the same Cloud project as Mornye Music, but create two distinct OAuth clients.

1. Enable **Google Drive API** and configure the Google Auth Platform consent screen. Add the account as a test user while the consent screen is in testing mode.
2. Create an OAuth client of type **Android** with package name `com.mornye.setup` and the SHA-1 certificate fingerprint printed in the **Print Android APK signing certificate fingerprint** step of the GitHub Actions APK build.
3. Separately create the TV OAuth client of type **TVs and Limited Input devices**. This client ID is the value entered in Mornye Setup as **TV OAuth client ID**. Do not use the Android client ID for the TV app.
4. Create a Google API key with Drive API enabled. The same key is transferred to the TV for direct public shared-folder/file lookups and can also be used by the optional TV Picker. Restrict it to the Drive API and (if used) Google Picker API, but do not add Android-only or HTTP-referrer-only application restrictions to this shared key.

The Android client package/signature must match the installed APK. A debug APK can have a different signing fingerprint when it is built by a different CI runner; use the fingerprint printed for the APK you install.

## Use

1. In Google Cloud, enable **Google Drive API** and configure the consent screen/test user. Create an **Android** OAuth client for package `com.mornye.setup` using the signing SHA-1 printed by the APK build workflow.
2. Open Mornye Setup and choose **Sign in & choose Drive folders**. Google opens its secure mobile Drive Picker. Select one or more music folders (multi-select is supported) and confirm. Mornye verifies each selected root, then scans nested folders for audio. Use **Rescan library** after adding or moving music.
3. (Optional, for legacy TV-direct Google sign-in/public shared libraries) Enter the **TV OAuth client ID**, **TV OAuth client secret**, **Google API key** and numeric **Google Cloud project number**, then select **Save TV configuration**. The phone folder library does not require the TV's OAuth client secret.
4. (Optional compatibility path) Select **Choose audio from Drive** to add individual files through Android's document picker. These remain available alongside the folder catalogue.
5. Select **Start helper**. Mornye Setup shows its local helper URL, QR code and 8-digit pairing code.
6. Keep the phone and TV on the same home network. On the TV open **Settings → Configure from Android phone**, enter the helper URL and pairing code, then select **Load selected phone music**. The TV uses the existing paired library protocol.
7. Keep Mornye Setup and its helper running while phone-selected music plays. Public shared sources can still be imported once and then played directly by the TV. Select **Stop helper** when finished with phone-selected music.

The folder flow uses Google's Android/mobile Picker through Google Play services AuthorizationClient. It requests only `drive.file`, opts out of previously granted broader scopes, enables folder selection and multi-selection, and consumes the returned `picked_file_ids`. The phone persists only selected folder IDs/names and discovered audio metadata. Google access tokens are held only in process memory and reacquired through Google Play services when needed; tokens are not written to preferences, logs, QR codes, playback URLs or TV responses. The individual-file document picker remains supported for compatibility.

## Public source manager and supported audio

Paste one Google Drive public file or folder URL per line in the **Public Drive Library** section. Folder links are detected automatically; use `folder:` or `file:` at the beginning of a line to override the type. A line may also start with `Label | URL`. Keep any `resourcekey=` query parameter intact. Share each item as **Anyone with the link – Viewer**. After starting the helper, use **Import public library links** on the TV. The helper transfers only the public URL catalog and API key; the TV then queries Google Drive directly. Stop the phone helper after the import. The PC companion uses the same catalog transfer endpoint.

Android picker recognises common audio extensions including FLAC, MP3, M4A/M4B, AAC, WAV, OGG/OGA, Opus, WebM audio, WMA, AIFF, ALAC, APE, WavPack, AMR, 3GP and MIDI. LG webOS 4.0's documented native audio formats are FLAC, MP3, PCM WAV, OGG/Vorbis and WMA; AAC/AMR may be supported inside compatible MP4/3GP containers. Other extensions are offered as best-effort only and will play only if that TV's firmware supplies the decoder. See the [LG webOS TV 4.0 AV format table](https://webostv.developer.lge.com/develop/specifications/video-audio-40).

## TV Google sign-in

TV device-code and token requests still use the paired helper's network stack so older webOS Chromium does not need to make the OAuth exchange directly. The TV shows Google's verification code and receives its own Google access/refresh tokens. The TV OAuth client secret is transferred over the paired LAN connection and is not included in the public-source catalog. When Google returns an error, Mornye shows the HTTP status, Google error code and description without displaying credential values.

## Local security

The helper is reachable only by private-LAN devices. It uses an eight-digit pairing code, locks after repeated incorrect attempts, and uses separate short-lived setup and music session tokens. Selected URIs remain on the phone. The Android app's Google token is never copied to the TV or placed in the QR code or music URLs. The TV separately stores its own device-flow session for direct private Drive playback. Do not enable router port forwarding for this helper.

## Build

Requires JDK 17, Android SDK platform 36, build-tools 36.0.0 and Gradle 8.13.

```sh
gradle -p mornye-phone :app:assembleDebug :app:lintDebug
```

The APK is written to `mornye-phone/app/build/outputs/apk/debug/app-debug.apk`. GitHub Actions publishes the `mornye-setup-android-apk` artifact and prints the signing-certificate fingerprint.
