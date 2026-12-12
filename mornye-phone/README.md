# Mornye Setup for Android

Mornye Setup version **1.1.1** adds the TV OAuth client secret field required by Google's TV device-token exchange.

Mornye Setup is the Android companion for **Mornye Music on LG webOS TV**. It lets you grant Google Drive permission on the phone, choose audio with Android's native document picker, transfer the TV's Cloud configuration, and stream only the files you selected to the TV over your home LAN.

## Requirements

- Android 8.0 (API 26) or later.
- Google Play services for the Google authorization screen.
- The Google Drive app/provider installed and signed in if you want Drive locations in Android's system document picker.
- Phone and LG TV connected to the same home router/LAN.

## One-time Google Cloud setup

Use the same Cloud project as Mornye Music, but create two distinct OAuth clients.

1. Enable **Google Drive API** and configure the Google Auth Platform consent screen. Add the account as a test user while the consent screen is in testing mode.
2. Create an OAuth client of type **Android** with package name `com.mornye.setup` and the SHA-1 certificate fingerprint printed in the **Print Android APK signing certificate fingerprint** step of the GitHub Actions APK build.
3. Separately create the TV OAuth client of type **TVs and Limited Input devices**. This client ID is the value entered in Mornye Setup as **TV OAuth client ID**. Do not use the Android client ID for the TV app.
4. Create a Google API key with Drive API enabled. The same key is used by the phone helper for public shared-folder lookups and by the optional TV Picker running on the TV. Restrict it to the Drive API and (if used) Google Picker API, but do not add Android-only or HTTP-referrer-only application restrictions to this shared key.

The Android client package/signature must match the installed APK. A debug APK can have a different signing fingerprint when it is built by a different CI runner; use the fingerprint printed for the APK you install.

## Use

1. Open Mornye Setup and enter the **TV OAuth client ID**, **TV OAuth client secret**, **Google API key** and numeric **Google Cloud project number**. Select **Save TV configuration**.
2. Select **Grant Google Drive permission**. Android opens Google's account/consent flow for the `drive.file` scope. Complete the grant. This permission belongs to the Android companion; it is separate from the TV OAuth device sign-in.
3. Select **Choose audio from Drive**. Android opens its multi-document picker. Choose the **Drive** provider and select one or more audio files. The Drive app/provider must be installed and signed in. Android gives Mornye read access only to the specific URIs selected.
4. Select **Start helper**. Mornye Setup shows its local helper URL, QR code and 8-digit pairing code.
5. Keep the phone and TV on the same home network. The TV defaults to `http://192.168.1.20:8788`; reserve that IP for the phone in your router so it does not change. On the TV choose **Test phone connection**, enter the pairing code, and select **Import TV setup** if needed.
6. Select **Load selected phone music** on the TV. The phone sends file names/IDs and streams the selected file bytes to the TV over the paired LAN connection.
7. Leave Mornye Setup and its helper running while the TV plays phone-selected music. Select **Stop helper** when finished.

The picker is Android's native document picker, not the hosted Google Picker JavaScript interface. The OAuth access token returned by Google Play services is not stored in preferences or sent to the TV. Persisted URI grants let the helper read only the documents the user explicitly selected.

## TV Google sign-in and public folders

The phone helper relays the TV's Google device-code/token requests and public Drive metadata/folder-list requests. This allows the older webOS browser to use the phone's current TLS/network stack. The TV still shows Google's verification code and receives its own Google access/refresh tokens. The TV client secret is imported over the paired LAN connection and sent to Google's token endpoint; the phone helper relays the response in memory and does not persist the TV tokens.

For public folders, share the folder as **Anyone with the link – Viewer** and retain the original URL's `resourcekey=` parameter. Mornye sends the matching `X-Goog-Drive-Resource-Keys` header when needed.

## Local security

The helper is reachable only by private-LAN devices. It uses an eight-digit pairing code, locks after repeated incorrect attempts, and uses separate short-lived setup and music session tokens. Selected URIs remain on the phone. The Android app's Google token is never copied to the TV or placed in the QR code or music URLs. The TV separately stores its own device-flow session for direct private Drive playback. Do not enable router port forwarding for this helper.

## Build

Requires JDK 17, Android SDK platform 35 and Gradle 8.13.

```sh
gradle -p mornye-phone :app:assembleDebug :app:lintDebug
```

The APK is written to `mornye-phone/app/build/outputs/apk/debug/app-debug.apk`. GitHub Actions publishes the `mornye-setup-android-apk` artifact and prints the signing-certificate fingerprint.
