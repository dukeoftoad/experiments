# Mornye Music for LG webOS TV

Mornye Music is a music player for LG webOS TVs, designed for the big screen and Magic Remote. Version **1.4.0** introduces Mornye Afterhours: a warm, editorial listening-room interface with track-specific sleeve artwork and a built-in Google Drive connection. The TV app handles sign-in, file selection and playback itself. No Mornye Link helper, Node.js service, Termux install, PC server or phone pairing is required.

A phone or computer is only used to approve Google's official device sign-in code, because Google requires a second device for TVs and other limited-input devices.

## Features

- Built-in Google Drive account connection using Google's TV / limited-input OAuth flow.
- Google Picker runs inside the TV app to select private audio tracks.
- Public Google Drive file links and shared-folder scanning.
- Home, Search, Your Library, Favorites, Play Queue, Now Playing and a dedicated Settings button in the persistent side navigation.
- Persistent mini-player, shuffle, repeat, recent history and local settings.
- Mornye Afterhours interface with warm ink, ember, ivory and muted-violet tones, oversized editorial type and sleeve-inspired track visuals.
- Track-specific sleeve artwork generated from file names and IDs; these are designed covers, not fetched album art.
- ES5 JavaScript for older LG webOS TV browsers.

## One-time Google Cloud setup

Private Drive access requires a small Google Cloud project setup. This is a Google platform requirement, not a Mornye helper service.

1. Create or select a project in [Google Cloud Console](https://console.cloud.google.com/).
2. Enable **Google Drive API** and **Google Picker API**.
3. Configure the Google Auth Platform consent screen. While the app is in testing mode, add the Google account you will use as a test user.
4. Create an OAuth client with application type **TVs and Limited Input devices**. Copy its client ID. Do not create a Web, Android or Desktop client for this flow.
5. Create an API key in the same project and note the project's numeric project number.
6. On the TV, open **Settings → Google Drive · Built in** and enter the TV OAuth client ID, API key and project number. Select **Save settings**.

You do not need a client secret. Google documents the device flow as a public-client flow for distributed devices that cannot keep secrets.

## Connect and choose music

1. On the TV, select **Connect Google Drive**.
2. The app displays a QR code, Google verification address and a short code.
3. Scan the QR code with a phone camera (or open the displayed address on another device), sign in to Google and approve Mornye Music.
4. Keep Mornye Music open while it completes authorization. The TV will show that Drive is connected.
5. Select **Choose music**. Google Picker opens inside the TV app; select one or more audio files to add them to Your Library.
6. Play tracks from Your Library, Favorites, Search or the Queue.

After the first successful connection, the app saves the refresh token on the TV and renews short-lived access tokens automatically. Choose **Sign out** to revoke and clear the saved session.

## Google Drive access limits

The official TV / limited-input OAuth flow supports the **`drive.file`** scope for Google Drive. It does not support the broader `drive.readonly` scope. Mornye Music therefore uses Google Picker so you explicitly choose which private files the app can access. It cannot silently scan every private file or folder in your Drive account. Public shared folders can still be scanned using the API key.

The Google Picker library is loaded from Google's hosted service at runtime. Its compatibility with very old TV firmware can vary; the app's playback UI itself does not depend on the Picker library. If Picker does not load on your firmware, you can still add public shared Drive links and folders.

## Public Drive music

- For a single public file, paste its Google Drive link into **Your Library → Add music → Shared audio file**.
- For a public folder, share it as **Anyone with the link – Viewer**, paste the folder link into **Shared folder**, and choose **Load folder**.
- Public folder scanning uses the same API key entered in Settings.

## Legacy TV compatibility

The player code targets webOS TV 4.x / Chromium 53 and avoids modern JavaScript syntax and newer CSS features that are unavailable on that browser. The interface uses established flex layouts, gradients and borders rather than CSS Grid, `gap` or `backdrop-filter`. The Settings page is always available in the left navigation, the side rail can scroll on shorter TV screens, and remote focus is visibly highlighted. Track names come from Drive; artist, album and embedded artwork metadata are not currently extracted. Google-hosted services can change independently of the TV firmware, so private Picker behavior should be tested on the target TV.

## Build and install

Install LG's maintained CLI:

```sh
npm install -g @webos-tools/cli
```

From the repository root, build the IPK:

```sh
sh webos/package.sh
```

The build always creates the same filename, regardless of the app version: `dist/mornye-music-webos.ipk`. Install that file using LG webOS developer tools or your preferred deployment workflow.
