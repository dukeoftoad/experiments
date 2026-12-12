# Mornye Setup for Android

Mornye Setup is the optional Android companion for **Mornye Music on LG webOS TV**. It makes the one-time Google Cloud setup easier to enter by letting you type the TV OAuth client ID, API key and numeric project number on a phone, then transfer those values to the TV over your home LAN.

## Requirements

- Android 8.0 (API 26) or later.
- The Android phone and LG TV must be connected to the same home router / LAN. Wi-Fi on the phone and Ethernet on the TV is supported when the router bridges the devices.

## Use

1. Open Mornye Setup and enter the TV OAuth client ID, Google API key and Google Cloud project number from Google Cloud Console.
2. Select **Save configuration**.
3. Select **Start helper**. The app shows a local URL, QR for the helper landing page and an 8-digit pairing code.
4. On the LG TV open **Settings → Configure from Android phone**.
5. Enter the phone helper URL and pairing code on the TV, then choose **Import Google setup**.
6. The TV saves those three values in its own local settings. Continue with **Connect Google Drive** on the TV.
7. Stop the phone helper after the transfer.

The companion does not perform Google sign-in, open Google Picker, access Drive files or receive OAuth tokens. Google sign-in and playback stay in Mornye Music on the TV.

## Local security

The helper listens on the phone's local network only. It accepts RFC1918 private-LAN clients, uses an eight-digit pairing code, locks after five incorrect attempts for 60 seconds, and issues a short-lived single-use bearer token for the configuration transfer. Responses use no-store caching headers. Do not enable port forwarding for this helper.

The three transferred values are application setup identifiers/keys, not a Google account session. Stop the helper when configuration is complete.

## Build

Requires JDK 17, Android SDK platform 35 and Gradle 8.13.

```sh
gradle -p mornye-phone :app:assembleDebug :app:lintDebug
```

The debug APK is written to `mornye-phone/app/build/outputs/apk/debug/app-debug.apk`. GitHub Actions also publishes the `mornye-setup-android-apk` artifact.
