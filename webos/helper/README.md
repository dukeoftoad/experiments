# Mornye Link Helper

Mornye Link Helper is a small Node.js companion host for the Mornye Music LG webOS player. It runs on an Android phone (using Termux), Windows, macOS or Linux on the same trusted Wi-Fi network as the TV.

It provides:
- A mobile web remote with search, previous/play-pause/next and volume controls.
- QR-assisted, six-digit TV pairing with a separate controller credential and TV credential.
- Google's official OAuth 2.0 device authorization flow, initiated and polled by the helper.
- Google Picker in the phone browser for choosing private audio files.
- Encrypted-at-rest Google OAuth configuration and refresh token (AES-256-GCM).
- A private Drive audio proxy with HTTP Range support, so the TV can seek without receiving Google access or refresh tokens.

The TV app remains ES5-compatible. It makes ordinary HTTP requests to the helper; no server is hosted by the TV.

## Requirements

- Node.js 20 or newer.
- Android: Termux from its official distribution source, with Node.js installed.
- A private home Wi-Fi network shared by the phone/computer and LG TV.
- A Google Cloud project with Drive API and Picker API enabled.
- An OAuth client of type **TVs and Limited Input devices**.

## Start on Android with Termux

```sh
pkg update
pkg install nodejs-lts git
git clone https://github.com/dukeoftoad/experiments.git
cd experiments/webos/helper
npm install
npm start
```

Keep Termux running while the TV uses the helper. Android battery optimisation can stop background processes; exempt Termux from battery optimisation and keep the phone awake while streaming. The helper prints the phone's LAN address, for example **http://192.168.1.20:8787**.

## Start on a computer

```sh
git clone https://github.com/dukeoftoad/experiments.git
cd experiments/webos/helper
npm install
npm start
```

On Windows, macOS and Linux, use the LAN address printed by the helper. Allow Node.js to accept private-network connections through the computer firewall. Do not create a router port-forward.

You can also open **http://localhost:8787/** on the host to check the service.

## Google Cloud setup

1. Enable **Google Drive API** and **Google Picker API** in the same Cloud project.
2. Configure the OAuth consent screen and add your Google account as a test user while the app is in testing.
3. Create an OAuth client with application type **TVs and Limited Input devices**. Do not use a web, Android or desktop client for this device-code flow.
4. Create an API key for the Picker API. Restrict the key to the Google Picker API where possible.
5. Keep the OAuth client ID, client secret, Picker API key and Cloud project number available for the phone page.

The phone page requests the **drive.file** scope. Use Google Picker to select files that the app may access. This intentionally does not crawl or silently index the entire private Drive.

## Pair and use the TV

1. Start the helper on the phone/computer and note its LAN address.
2. On the TV, open **Settings → Mornye Link · Phone connection**.
3. Enter the helper address (including **http://** and port), such as **http://192.168.1.20:8787**, then choose **Connect TV**.
4. Scan the QR code on the TV with the phone. The page opens in the phone browser.
5. Enter the six-digit code shown on the TV and approve pairing.
6. On the phone page, enter the Google OAuth client details and Picker settings, save them, and choose **Sign in with Google**.
7. Open Google's official verification page, enter its user code, and approve access.
8. Choose **Choose music** on the phone. Selected audio files appear in the helper library; on the TV choose **Sync phone library** or wait for the phone's remote controls.
9. Search and control playback from the phone page.

The helper's pairing state and TV sessions are held in memory. Restarting the helper requires pairing the TV again. Google credentials and selected-file metadata remain under the helper's data directory.

## Data and security

The helper stores its data in **webos/helper/data** by default. Set **MORNYE_LINK_DATA** to choose another directory. The file **master.key** is created with restrictive file permissions; the private Google config **private-config.json** is encrypted using AES-256-GCM. Back up master.key together with private-config.json or the encrypted config cannot be decrypted on restore.

**Important LAN security boundary:** the helper uses plain HTTP on the local network for compatibility with older webOS browsers. Pairing uses an unpredictable one-time pairing ID, a six-digit approval code, separate random TV/controller bearer credentials, and file-scoped media tickets. However, HTTP does not protect those session credentials from a person who can monitor the same Wi-Fi network. Use only a trusted private network; do not use guest/public Wi-Fi, do not expose port 8787 to the internet, and do not configure router port forwarding. Disconnect a TV before disposing of or sharing it.

Google refresh tokens are not sent to the TV. The phone browser receives a short-lived Google access token only when opening Google Picker; the helper retains the refresh token. The TV receives a Mornye Link session credential and a time-limited media ticket for one selected audio file.

## Tests

```sh
npm install
npm run check
npm test
```
