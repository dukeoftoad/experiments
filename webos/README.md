# Mornye Music for LG webOS TV

Mornye Music is a remote-first, music-only player for LG webOS TVs. The interface is designed around a 1080p living-room screen, large focus targets and a persistent mini-player that stays visible while moving between pages.

## TV interface

Version 1.3.1 introduces the **Aurora Glass** visual theme: layered translucent surfaces, soft teal/blue light, rounded glass panels, pill-shaped status and controls, and brighter focus states. It is implemented with legacy-compatible CSS gradients, alpha transparency, borders and shadows; it does not depend on `backdrop-filter`, CSS Grid, external UI packages or online assets. Playback, focus navigation and remote-control behavior are unchanged.

- **Home** – recently played tracks, favorites and quick access to the library.
- **Search** – search the tracks already added to this TV's library and favorites.
- **Your Library** – browse tracks added from Google Drive.
- **Favorites** – keep a locally saved list of liked tracks.
- **Play Queue** – see the current listening list.
- **Now Playing** – expanded artwork, playback controls, seek and volume.
- **Settings** – configure private Google Drive sign-in and the public Drive API key.
- Persistent bottom player with previous, play/pause, next, seek and favorite controls on every page.
- Shuffle, repeat off / repeat all / repeat one, recently played history, and local persistence.
- Magic Remote directional navigation and media-key support where exposed by the TV.

The library/search features operate on music explicitly added to the TV. Search does not crawl or index an entire Google Drive account in the background.

## Google Drive playback

- Play public Google Drive audio files and scan public shared folders.
- Sign in to a private Google account using Google's TV / limited-input device OAuth flow.
- Select private audio files using Google Drive Picker, then play those explicitly authorized files.
- Public folder scanning supports nested folders and audio file types recognised by the app.

### Public Google Drive setup

1. Enable Google Drive API v3 in a Google Cloud project.
2. Create an API key.
3. Share the audio folder as **Anyone with the link – Viewer**.
4. Enter the API key in Settings, then paste the folder link in Your Library and choose **Load folder**.
5. For one-off public tracks, paste a Google Drive file share link in Your Library. Public files do not require OAuth.

### Private Google Drive setup

Private access uses Google's OAuth 2.0 flow for TVs and limited-input devices. It does **not** reuse Mornye Android's Desktop OAuth callback: a packaged webOS app has no Android-style native loopback callback service.

1. In Google Cloud Console, enable **Google Drive API** and **Google Picker API**.
2. Configure the OAuth consent screen and add your Google account as a test user if the app is in testing mode.
3. Create an OAuth client with application type **TVs and Limited Input devices**. Do not use the Android or Desktop client ID for this TV flow.
4. Copy the TV client ID and client secret into the Private Google Drive fields in Settings.
5. Create an API key for the Picker API and note the Google Cloud project number. Enter both in Settings.
6. Choose **Connect account**. On a phone or computer, open the verification URL shown on the TV and enter the displayed code.
7. After authorization succeeds, choose **Choose tracks** and select one or more audio files in Google Picker.

The TV stores the refresh token so the session can renew access tokens without asking you to sign in every time. Use **Sign out** to revoke and clear the saved session.

## Mornye Link phone companion (recommended)

Mornye Link moves private Google Drive authorization and media access to a helper running on an Android phone with Termux or on a Windows/macOS/Linux computer. The LG TV stays a lightweight ES5 player. The TV makes outbound HTTP requests to the helper; it does not need to host a server.

1. Start the helper using the instructions in [helper/README.md](helper/README.md). It prints its LAN address, such as `http://192.168.1.20:8787`.
2. On the TV open **Settings → Mornye Link · Phone connection**, enter that address and select **Connect TV**.
3. Scan the pairing QR code with your phone, enter the six-digit code displayed on the TV, and approve the TV.
4. On the phone page, save the Google TVs and Limited Input devices OAuth client details, Picker API key and Cloud project number.
5. Select **Sign in with Google**, open Google's official verification page, enter the Google user code, and approve Drive access.
6. Choose audio files in Google Picker on the phone. Sync the phone library on the TV, or use the phone remote to search and control playback.

The helper keeps the Google refresh token encrypted on the host. The phone browser receives a short-lived access token only to open Google Picker. The TV receives a separate Mornye Link session credential and a time-limited media ticket scoped to a selected audio file; it never receives the Google refresh token. Helper pairing sessions are currently held in memory, so restarting the helper requires pairing the TV again.

**Network security:** the helper uses plain HTTP on the local network so legacy webOS browsers can connect. Use only a trusted private home Wi-Fi network. Do not use guest/public Wi-Fi, expose the helper port to the internet, or create a router port-forward. Anyone able to monitor the same Wi-Fi could observe LAN session traffic.

## Legacy direct phone-assisted Google sign-in

The original direct-TV mode remains available as a fallback. When you choose **Connect account**, the TV requests Google's device authorization code and displays the verification URL and user code. Scan the QR with your phone, open Google's official page, enter the code, and approve access. The TV polls Google and completes sign-in after approval. Your Google account password is entered only on Google's page, never on the TV.

This fallback stores the Google refresh token on the TV and requires the TV OAuth client details and Picker settings to be entered in its Settings page. The Mornye Link companion is preferred when you want Google sign-in and file selection to stay off the TV.

### Private Drive access scope limitation

Google's official device OAuth flow permits the `drive.file` scope for Drive. It does **not** permit `drive.readonly`, which is the broader scope Mornye's Android/desktop app uses to scan every file in an account. This TV build therefore uses the least-privilege `drive.file` scope and relies on Google Picker to grant the app access to files you explicitly select. It cannot silently enumerate the whole private Drive account or scan all private folders.

The Google TV device OAuth flow requires a TV / limited-input OAuth client. The client secret is an app identifier supplied by Google for this client type; do not enter your Google account password.

### Token storage and streaming note

When using the recommended Mornye Link companion, Google refresh tokens remain encrypted on the helper host and never enter webOS storage. The TV stores its own paired Link session token and local library/queue settings. Private audio is streamed through the helper using file-scoped media tickets and HTTP Range support. The legacy direct-TV sign-in fallback still stores its Google refresh token in webOS local storage and places a short-lived Google access token in its audio URL; use that fallback only on a TV profile you control.

## Legacy TV compatibility

LG's webOS TV web engine table identifies webOS TV 4.x (2018–2019) as Chromium 53 and webOS TV 5.x (2020) as Chromium 68. The player code avoids ES6 syntax and newer browser APIs (such as `fetch`, `URL`, `async/await`, CSS Grid and flexbox `gap`) so the core player UI and public Drive playback can run on those older engines.

**Important firmware-version distinction:** a TV software/firmware string such as `05.40.xx` is not itself the webOS platform version. Check Settings → General → TV Information for the webOS TV version. Many 2019 models are webOS TV 4.5 / Chromium 53, but the exact model and firmware must be tested.

The Google Picker is loaded from Google's hosted JavaScript library at runtime. Google may change that library independently of the TV firmware; therefore private-file Picker compatibility on Chromium 53 is not guaranteed until tested on a real 2019 TV. Public-folder browsing and the local player do not depend on the Picker library.

## Build and install the IPK

LG's app metadata requires the `appDescription` to be no longer than 60 characters, a three-part numeric version, and the correct icon sizes. This release packages version `1.3.1`.

Install the maintained LG webOS CLI:

```sh
npm install -g @webos-tools/cli
```

From the repository root, create and inspect an IPK:

```sh
sh webos/package.sh
```

The script explicitly selects the `tv` profile, stages only `appinfo.json`, `index.html`, `player.js`, `icon.png` and `largeIcon.png`, packages with `ares-package --no-minify`, then inspects the result with `ares-package --info`. Developer documentation and packaging scripts are not installed on the TV. The default output is `dist/com.mornye.musicplayer_1.3.1_all.ipk`. Pass a different output directory as the first argument to `package.sh` to change the destination.

The GitHub Actions workflow `.github/workflows/webos-ipk.yml` validates metadata, icon dimensions, JavaScript syntax, HTML/JavaScript element references and legacy layout rules, then creates and uploads the installable IPK as the `mornye-music-webos-ipk` artifact. The separate `.github/workflows/webos-link-helper.yml` workflow installs the helper dependency, checks Node.js syntax and runs the pairing/remote API smoke test.

Register the TV with `ares-setup-device`, enable Developer Mode on the TV, then install and launch:

```sh
ares-install --device YOUR_TV dist/com.mornye.musicplayer_1.3.1_all.ipk
ares-launch --device YOUR_TV com.mornye.musicplayer
```

Use the exact filename produced by the CLI if it differs.

## Validation

The inline / external JavaScript uses ES5 syntax and flexbox-based layout for the legacy runtime. Before release, test:

1. Install and launch on a webOS TV 4.5 / 2019 model and a webOS TV 5.x or newer model.
2. Navigate every page with the Magic Remote, including page changes, list scrolling, text entry and slider adjustment.
3. Move between pages while music is playing and confirm the bottom player remains visible and synchronized with Now Playing.
4. Verify search, favorites, recently played, shuffle, repeat, queue clearing, seeking and volume.
5. Play a public Drive track and scan a public folder.
6. Complete TV device authorization from a phone; restart the app and confirm refresh-token renewal.
7. Open Google Picker on the target TV, select private audio tracks, and verify playback after selection.
8. Sign out and confirm the saved refresh token is revoked and cleared.

The app has been packaged by the official LG webOS CLI in GitHub Actions, but physical TV installation, Picker rendering on Chromium 53 and actual audio playback must still be verified on the target hardware.

## References

- [LG webOS TV web engine versions](https://webostv.developer.lge.com/develop/specifications/web-api-and-web-engine)
- [LG webOS backward compatibility](https://webostv.developer.lge.com/develop/guides/backward-compatibility)
- [Google OAuth 2.0 for TVs and limited-input devices](https://developers.google.com/identity/protocols/oauth2/limited-input-device)
- [Google Drive Picker for web apps](https://developers.google.com/workspace/drive/picker/guides/web-picker)
- [Google Drive API: list files](https://developers.google.com/workspace/drive/api/guides/search-files)
- [Google Drive API: get file content](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/get)
