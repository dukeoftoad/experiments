# Mornye Setup for Android

Mornye Setup version **1.4.0** targets Android API 36 and provides a phone-side Google Drive folder browser for Mornye Music on LG webOS.

Mornye Setup is the Android companion for **Mornye Music on LG webOS TV**. Sign in with Google on the phone, browse Drive, add selected music folders to the TV library, and pair the TV over the home LAN. The helper serves the selected catalogue and streams tracks to the TV; Google credentials never leave the phone.

## Requirements

- Android 8.0 (API 26) or later.
- Google Play services for Google account authorization.
- Google Drive API enabled in the Google Cloud project.
- Phone and LG TV connected to the same home router/LAN.

## One-time Google Cloud setup

Use the same Cloud project as Mornye Music, but create separate Android and TV OAuth clients.

1. Enable **Google Drive API** and configure the Google Auth Platform consent screen.
2. Under **Data Access**, add the scope `https://www.googleapis.com/auth/drive.readonly`. Google classifies this as a **restricted scope**. The app must request it to browse folders and recursively list their children; the mobile Google Picker's `drive.file` grant is not a reliable permission boundary for reading every child of a selected folder.
3. While the consent screen is in **Testing**, add the Google account you will use on the phone as a test user. For public distribution, complete Google's restricted-scope verification process and any security-assessment requirements that Google applies. An unverified/test configuration may show an unverified-app warning or be subject to user limits.
4. Create an OAuth client of type **Android** with package name `com.mornye.setup` and the SHA-1 certificate fingerprint printed in the **Print Android APK signing certificate fingerprint** step of the GitHub Actions APK build.
5. Separately create the TV OAuth client of type **TVs and Limited Input devices**. This client ID is the value entered in Mornye Setup as **TV OAuth client ID**. Do not use the Android client ID for the TV app.
6. Create a Google API key with Drive API enabled. The key is transferred to the TV for direct public shared-folder/file lookups and can also be used by the optional TV Picker. Restrict it to the APIs the TV actually uses; do not add Android-only or HTTP-referrer-only application restrictions to this shared key.

The Android client package/signature must match the installed APK. A debug APK can have a different signing fingerprint when it is built by a different CI runner; use the fingerprint printed for the exact APK you install.

## Use

1. Open Mornye Setup and tap **Sign in & browse Drive folders**. Google displays the account and read-only consent flow.
2. After authorization, Mornye opens its on-phone Drive browser. Browse **My Drive** or **Shared with me**, open folders, and tick one or more folders to add as library roots. Use **Add selected folders** to scan the chosen roots and their nested folders for audio.
3. Use **Rescan library** after adding or moving music. Use **Change selected folders** to adjust the roots or **Clear** to remove the phone-side library.
4. (Optional, for legacy TV-direct Google sign-in/public shared libraries) Enter the **TV OAuth client ID**, **TV OAuth client secret**, **Google API key** and numeric **Google Cloud project number**, then select **Save TV configuration**. The phone folder library does not require the TV's OAuth client secret.
5. (Optional compatibility path) Use **Choose individual audio** to add specific audio documents outside the folder library.
6. Select **Start helper**. Mornye Setup shows its local helper URL, QR code and 8-digit pairing code.
7. Keep the phone and TV on the same home network. On the TV open **Settings → Configure from Android phone**, enter the helper URL and pairing code, then select **Load selected phone music**. The TV uses the existing paired library protocol.
8. Keep Mornye Setup and its helper running while phone-selected music plays. Public shared sources can still be imported once and then played directly by the TV. Select **Stop helper** when finished with phone-selected music.

## Drive permission and privacy

The phone folder browser uses Google's `drive.readonly` OAuth scope. This scope is read-only, but Google defines it at the **whole-Drive** level: it can technically allow the app to list and download any file in the signed-in account. Google does not provide a recursive folder-only OAuth scope for this phone-side Drive API flow. The narrower mobile Picker `drive.file` scope is not sufficient to guarantee recursive access to every descendant of a selected parent folder.

Mornye applies a separate application-level boundary: it stores the folder IDs that you explicitly add, scans only those roots and their descendants, and only serves audio IDs present in that selected catalogue. It does not edit, create or delete Drive files. You should grant this permission only if you accept the whole-Drive read-only scope. Remove the grant from your Google Account's third-party access page to revoke it; use **Clear** in Mornye Setup to remove the local folder selection and catalogue.

The Google access token is held in phone process memory and reacquired through Google Play services when needed. It is not written to preferences, logs, QR codes, playback URLs or TV responses. The TV receives track metadata and audio through the phone's paired local helper, never the Google token. The existing individual-document picker remains available as a separate compatibility path.

## Public source manager and supported audio

Paste one Google Drive public file or folder URL per line in the **Public Drive Library** section. Folder links are detected automatically; use `folder:` or `file:` at the beginning of a line to override the type. A line may also start with `Label | URL`. Keep any `resourcekey=` query parameter intact. Share each item as **Anyone with the link – Viewer**. After starting the helper, use **Import public library links** on the TV. The helper transfers only the public URL catalogue and API key; the TV then queries Google Drive directly. Stop the phone helper after the import. The PC companion uses the same catalogue transfer endpoint.

The phone catalogue recognises common audio extensions including FLAC, MP3, M4A/M4B, AAC, WAV, OGG/OGA, Opus, WebM audio, WMA, AIFF, ALAC, APE, WavPack, AMR, 3GP and MIDI. LG webOS 4.0's documented native audio formats are FLAC, MP3, PCM WAV, OGG/Vorbis and WMA; AAC/AMR may be supported inside compatible MP4/3GP containers. Other extensions are best-effort only and will play only if that TV's firmware supplies the decoder. See the [LG webOS TV 4.0 AV format table](https://webostv.developer.lge.com/develop/specifications/video-audio-40).

## TV Google sign-in

TV device-code and token requests still use the paired helper's network stack so older webOS Chromium does not need to make the OAuth exchange directly. The TV shows Google's verification code and receives its own Google access/refresh tokens. The TV OAuth client secret is transferred over the paired LAN connection and is not included in the public-source catalogue. When Google returns an error, Mornye shows the HTTP status, Google error code and description without displaying credential values.

## Local security

The helper is reachable only by private-LAN devices. It uses an eight-digit pairing code, locks after repeated incorrect attempts, and uses separate short-lived setup and music session tokens. Selected document URIs remain on the phone. The phone's Google Drive token is never copied to the TV or placed in the QR code or music URLs. The TV separately stores its own device-flow session for direct private Drive playback. Do not enable router port forwarding for this helper.

## Build

Requires JDK 17, Android SDK platform 36, build-tools 36.0.0 and Gradle 8.13.

```sh
gradle -p mornye-phone :app:assembleDebug :app:lintDebug
```

The APK is written to `mornye-phone/app/build/outputs/apk/debug/app-debug.apk`. GitHub Actions publishes the `mornye-setup-android-apk` artifact and prints the signing-certificate fingerprint.
