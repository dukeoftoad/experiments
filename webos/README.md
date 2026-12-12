# Mornye Music for LG webOS TV

A remote-first, music-only LG webOS TV app with large focus targets, clear source panels, a persistent queue and readable playback controls. It is isolated in this directory and does not change Mornye's Flutter or Rust code.

## Features

- Play public Google Drive audio files and scan public shared folders.
- Sign in to a private Google account using Google's TV / limited-input device OAuth flow.
- Select private audio files using Google Drive Picker, then play those explicitly authorized files.
- Queue, play/pause, previous/next, seek and volume controls.
- Magic Remote directional navigation and media-key support where exposed by the TV.
- Persist queue and settings locally on the TV.
- ES5 JavaScript and flexbox layout, targeting the Chromium 53 engine used by webOS TV 4.x (2018–2019) as well as newer webOS releases.
- No third-party app framework or bundled JS dependency.

## Legacy TV compatibility

LG's webOS TV web engine table identifies webOS TV 4.x (2018–2019) as Chromium 53 and webOS TV 5.x (2020) as Chromium 68. The player code avoids ES6 syntax and newer browser APIs (such as `fetch`, `URL`, `async/await`, CSS Grid and flexbox `gap`) so the core player UI and public Drive playback can run on those older engines.

**Important firmware-version distinction:** a TV software/firmware string such as `05.40.xx` is not itself the webOS platform version. Check Settings → General → TV Information for the webOS TV version. Many 2019 models are webOS TV 4.5 / Chromium 53, but the exact model and firmware must be tested.

The Google Picker is loaded from Google's hosted JavaScript library at runtime. Google may change that library independently of the TV firmware; therefore private-file Picker compatibility on Chromium 53 is not guaranteed until tested on a real 2019 TV. Public-folder browsing and the local player do not depend on the Picker library.

## Public Google Drive setup

1. Enable Google Drive API v3 in a Google Cloud project.
2. Create an API key.
3. Share the audio folder as **Anyone with the link – Viewer**.
4. Enter the API key and folder link in Mornye Music and choose **Load folder**.

For one-off public tracks, paste a Google Drive file share link. Public files do not require OAuth.

## Private Google Drive setup

Private access uses Google's OAuth 2.0 flow for TVs and limited-input devices. It does **not** reuse Mornye Android's Desktop OAuth callback: a packaged webOS app has no Android-style native loopback callback service.

1. In Google Cloud Console, enable **Google Drive API** and **Google Picker API**.
2. Configure the OAuth consent screen and add your Google account as a test user if the app is in testing mode.
3. Create an OAuth client with application type **TVs and Limited Input devices**. Do not use the Android or Desktop client ID for this TV flow.
4. Copy the TV client ID and client secret into the Private Google Drive fields on the TV.
5. Create an API key for the Picker API and note the Google Cloud project number. Enter both on the TV.
6. Choose **Connect private Drive**. On a phone or computer, open the verification URL shown on the TV and enter the displayed code.
7. After authorization succeeds, choose **Choose private tracks** and select one or more audio files in Google Picker.

The TV stores the refresh token so the session can renew access tokens without asking you to sign in every time. Use **Sign out** to revoke and clear the saved session.

### Private Drive access scope limitation

Google's official device OAuth flow permits the `drive.file` scope for Drive. It does **not** permit `drive.readonly`, which is the broader scope Mornye's Android/desktop app uses to scan every file in an account. This TV build therefore uses the least-privilege `drive.file` scope and relies on Google Picker to grant the app access to files you explicitly select. It cannot silently enumerate the whole private Drive account or scan all private folders.

The TV OAuth flow requires a TV / limited-input OAuth client. Google documents the device-code request and token polling parameters, including the client secret used during polling. The client secret is an app identifier supplied by Google for this client type; do not enter your Google account password.

### Token storage and streaming note

webOS packaged apps do not expose the same platform secure-store integration used by Mornye's native Android app. This build stores the OAuth refresh token in the app's local storage so it can persist across launches. Use this only on a TV profile you control; signing out clears the token and requests revocation. For private playback, the audio element uses a short-lived access token in the Google Drive media URL because the HTML audio element cannot attach a custom Authorization header. Avoid sharing playback URLs or diagnostic logs.

## Build and install the IPK

LG's app metadata requires the `appDescription` to be no longer than 60 characters, a three-part numeric version, and the correct icon sizes. This release packages version `1.1.1` so it can be installed as an update over version 1.1.0.

Install the maintained LG webOS CLI:

```sh
npm install -g @webos-tools/cli
```

From the repository root, create and inspect an IPK:

```sh
sh webos/package.sh
```

The script explicitly selects the `tv` profile, stages only `appinfo.json`, `index.html`, `player.js`, `icon.png` and `largeIcon.png`, packages with `ares-package --no-minify`, then inspects the result with `ares-package --info`. Developer documentation and packaging scripts are not installed on the TV. The default output is `dist/com.mornye.musicplayer_1.1.1_all.ipk`. Pass a different output directory as the first argument to `package.sh` to change the destination.

The GitHub Actions workflow `.github/workflows/webos-ipk.yml` performs the same metadata, icon, JavaScript, DOM-reference and legacy-layout checks, then uploads the `mornye-music-webos-ipk` artifact. A failed workflow without an assigned hosted runner does not produce an IPK; use the local CLI build if GitHub Actions is not enabled for the repository.

Register the TV with `ares-setup-device`, enable Developer Mode on the TV, then install and launch:

```sh
ares-install --device YOUR_TV dist/com.mornye.musicplayer_1.1.1_all.ipk
ares-launch --device YOUR_TV com.mornye.musicplayer
```

Use the exact filename produced by the CLI if it differs.

## Validation

The inline / external JavaScript is ES5 syntax and should be syntax-checked with a modern parser, but that is not a substitute for testing the actual Chromium 53 engine. Before release, test:

1. Install and launch on a webOS TV 4.5 / 2019 model and a webOS TV 5.x or newer model.
2. Confirm initial Play focus, D-pad navigation, text-field editing, native slider adjustment, queue scrolling, media keys, volume and seeking.
3. Play a public Drive track and scan a public folder.
4. Complete TV device authorization from a phone; restart the app and confirm refresh-token renewal.
5. Open Google Picker on the target TV, select private audio tracks, and verify playback after selection.
6. Sign out and confirm the saved refresh token is revoked and cleared.

Physical TV installation, Picker rendering on Chromium 53 and actual audio playback are not yet verified. D-pad focus follows visible control geometry, preserves horizontal text editing and slider adjustment, and scrolls overflowing panels; the platform's Back/Home behavior is left untouched.

## References

- [LG webOS TV web engine versions](https://webostv.developer.lge.com/develop/specifications/web-api-and-web-engine)
- [LG webOS backward compatibility](https://webostv.developer.lge.com/develop/guides/backward-compatibility)
- [Google OAuth 2.0 for TVs and limited-input devices](https://developers.google.com/identity/protocols/oauth2/limited-input-device)
- [Google Drive Picker for web apps](https://developers.google.com/workspace/drive/picker/guides/web-picker)
- [Google Drive API: list files](https://developers.google.com/workspace/drive/api/guides/search-files)
- [Google Drive API: get file content](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/get)
