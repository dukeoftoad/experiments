# Google Drive (Cloud Storage)

Open Settings → Cloud Storage, paste your Google OAuth **Client ID and
Client Secret** (see [Setup](#setup) below) and choose **Connect Google
Drive**. The browser
opens Google's consent page; once approved, the redirect lands on a
loopback server inside the app itself, so the same sign-in works on
Android, iOS, macOS, Windows and Linux. The session — a refresh token,
never your password — sits in the platform secure store. Disconnect signs
out and removes the `network://` connection; the Drive files and the cloud
library stay, so signing in again brings everything straight back.

## What it does

- **Auto-push after download** (off until you turn it on): every finished
  download uploads to the Drive folder **Mornye**, one file at a time,
  after the download queue finishes it. The push is journaled in the app
  database: an app killed mid-upload retries after the next start, without
  downloading the song again. A push failure never marks the download
  itself as failed — the Cloud Storage page shows the queue and a retry.
- **Direct streaming downloads** (off until you turn it on, and it turns
  Auto-push off): new downloads transfer straight into the **Mornye**
  folder on Drive instead of landing on the device. The audio is staged in
  the app's private cache while the native download finishes, streams into
  a Google resumable upload session in 8 MiB chunks, and the staged copy
  is deleted the moment Drive confirms the final byte — no local audio
  file is kept. The track lands in Downloads with its
  `network://drive/...` source and plays from the cloud. An interruption
  (app killed, connection lost) continues from the bytes Drive itself has
  confirmed — the transfer never restarts from zero while the staged bytes
  survive, and an expired session re-uploads with the same-name/same-size
  reconciliation so nothing duplicates. Download decryption, format
  conversion, tag embedding and cover art all still run — on the staged
  copy — before the upload.
- **Stream back**: a track whose device copy is gone (deleted to free
  space, or after moving devices) plays straight from Drive. Playback,
  seeking, gapless prefetch and the offline copy all work through the same
  private loopback proxy the SMB, WebDAV, HTTP and Subsonic sources use.
- **Cloud library filter**: the Library's filter sheet gains a **Cloud
  (Google Drive)** chip listing every track the account holds, including
  those whose local file is gone.
- **Browse**: the Google Drive connection appears in Settings → Network
  storage and browses like a NAS folder.
- **Storage**: the Cloud Storage page shows the account's Drive usage.

## How Mornye limits what it can touch

Sign-in requests two OAuth scopes, each the least its side needs:
`drive.readonly` — reading, scanning and streaming every file of the
account, so browsing works like a NAS — and `drive.file` — writing only
the files Mornye itself creates (the **Mornye** upload folder). Network
paths carry opaque ids (`network://drive/<fileId>~<fileName>`; earlier
builds wrote `<fileId>/<fileName>` and stay readable), queue items and
the library never hold tokens, and the access token only ever travels to
`googleapis.com` inside the app's own HTTP client and loopback proxy.
The client ID and secret are app identifiers, not account credentials:
Google marks desktop clients public, prints both in the console, and the
sign-in still proves itself with a PKCE code challenge on top.

## Upload behavior

Files land flat in the **Mornye** folder under their download file name,
streamed in one pass with progress on the Cloud Storage page. A file with
the same name and size already in the folder is treated as the finished
upload of a retry (reconciled, not uploaded twice); a same-named file of
a different size receives a numbered suffix, as network uploads do, and
nothing on Drive is ever overwritten. Android storage documents (SAF) are
copied to a private temp file for the upload and removed after. Network
download destinations (downloads written straight to a NAS) are skipped:
their files sit on a server already.

The `cloud_tracks` and `cloud_uploads` tables in history.db (schema v20)
keep the mapping and the journal. The download history row of an uploaded
track gains a Drive `origin_file_path`, the same field an offline-saved
network song uses, so the player's existing local-file → network fallback
streams it from the cloud. A row that already carries another network
origin keeps it.

The Cloud Storage page reads its lines from the journal: the **Upload
queue** line names the next file it will push, and the **Retry failed
uploads** card shows the failure reason the queue recorded — including
across an app restart, where the journal's own reason is shown instead of
a generic message. A Drive listing that fails to answer leaves the **Drive
folder** line on "could not count — tap to retry" rather than a number
that would read as an empty folder.

## Direct streaming behavior

Direct streaming changes the destination, not the download: the native
provider pipeline — staged resumable download, verification, container
probing, decryption, conversion, embedding — runs unchanged, into an
app-private staging directory instead of the music folder. Only then do
the bytes move on: the streaming uploader pipes them into a Drive
resumable session (8 MiB chunks, each a 256 KiB multiple, the final chunk
the remainder), Drive's `Range` answers advance a durable journal, and
the staged file dies on confirmation. Turning direct streaming off
restores the previous destination for new downloads; nothing already in
Drive is touched, and the tracks keep streaming from the cloud either
way. While direct streaming is on, the download queue row shows
"Uploading to Google Drive" with a live percentage, and the Cloud Storage
page shows the transfers in flight and the interrupted ones the journal
holds. External `.lrc` lyric sidecars are not uploaded in this mode yet;
embedded lyrics are.

## Setup (one time, in Google Cloud Console)

1. Create a project (any name, e.g. "Mornye Drive") at
   <https://console.cloud.google.com/>.
2. **APIs & Services → Library** → enable **Google Drive API**.
3. **APIs & Services → OAuth consent screen** → External → add yourself
   as a test user. No scopes need pre-registration (Mornye requests
   `drive.readonly` and `drive.file` at runtime), and unverified-test-mode
   is fine for personal use — Google shows a "not verified" warning you
   can expand and continue past. Publish the app if you want the warning
   gone.
4. **APIs & Services → Credentials → Create credentials → OAuth client
   ID** → type **Desktop app**. One client covers every platform Mornye
   runs on, because the sign-in redirect goes to `127.0.0.1` on the
   device itself. (Android/iOS clients with SHA-1 fingerprints and
   `google-services.json` are not needed for this flow.)
5. Copy the **Client ID** *and* the **Client Secret** — the console shows
   both for the client, one under the other — into Mornye's Settings →
   Cloud Storage page, or build with
   `--dart-define=DRIVE_CLIENT_ID=<id> --dart-define=DRIVE_CLIENT_SECRET=<secret>`.
   Google's token endpoint requires the secret even for Desktop clients,
   with and without PKCE, and on every grant type including refreshes: an
   exchange without it fails with `invalid_request — client_secret is
   missing`. A Desktop client's secret is an app identifier, not a
   password — the console prints it in the clear — so it is safe to keep
   on the device; Mornye stores it in the platform secure store anyway.

The **client type in step 4 is the one that matters**. The Settings →
Cloud Storage page carries the same guide, and Mornye validates the
request with Google before opening the browser, so a mismatched client
type fails immediately with the reason instead of Google's error page.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Browser shows **"Access blocked: mornye's request is invalid — Error 400: invalid_request"** | The OAuth client is not a **Desktop app** client. An Android, iOS or Web application client cannot use Mornye's `127.0.0.1` loopback redirect, and Google rejects the request outright. Create a new OAuth client of type **Desktop app** (step 4 above) and paste that Client ID. |
| "Google could not find this OAuth client ID" | A typo, or the client belongs to another project. Copy the ID again from Credentials — it ends in `apps.googleusercontent.com`. |
| "The OAuth client does not allow Mornye's 127.0.0.1 redirect" | A Web application client without the loopback redirect registered. Prefer a Desktop app client, or register `http://127.0.0.1` under the client's authorized redirect URIs. |
| Consent shows an **access_denied** / "app not verified" wall | Your Google account is not an OAuth consent-screen test user (step 3), or the app is unpublished and you are outside the organization. Add yourself as a test user and retry. |
| "The Google Cloud project does not serve the Drive scope" | The project has not enabled the **Google Drive API** (step 2), or the account is not a test user. |
| Sign-in never returns; "did not finish in time" | The browser could not reach the loopback redirect — stay on the same device, finish the consent within five minutes, and make sure the app is not killed in the background while the browser is open. |
| "invalid_request — client_secret is missing" or "Add the Google OAuth Client Secret" | Google requires the client secret that goes with the Client ID (step 5). Copy it from Google Cloud Console → Credentials → your Desktop client, and paste it into the Client Secret entry on the Cloud Storage page. |
| "Could not reach Google to finish the sign-in" | A device network failure during the token exchange — often the app resuming from the browser hand-off. The sign-in retries it twice itself; if it still fails, check the connection and try again. |
| **Signed in, then "the Google Drive API is turned off for the Google Cloud project"** | Google granted the OAuth session but the project behind the client (step 1) never enabled the **Google Drive API** (step 2) — sign-in works, every Drive call answers 403. Enable it in Google Cloud Console → APIs & Services → Library → "Google Drive API", then tap the account entry on the Cloud Storage page to retry: the sign-in itself is kept, no reconnect needed. |
| **Signed out — "connect it again" right after connecting** | Only a revoked or expired OAuth grant does this (Google refuses the refresh). A 403 never signs the account out anymore — it reports the reason above instead. If it recurs on an old install, update to the current release. |

## Validation

This integration was written without a local Flutter toolchain, so before
shipping: run `flutter analyze` and the existing test suite
(`flutter test test/network_storage_service_test.dart
test/history_database_test.dart`), then walk this manual checklist:

1. Connect; the account e-mail and quota appear, and Network storage
   lists a Google Drive connection that browses the Mornye folder.
2. Turn Auto-push on; download a track; the Cloud Storage page shows the
   upload progress, the track count rises, and the Library filter Cloud
   lists it.
3. Delete the local file; the track still plays (streamed from Drive).
4. Kill the app during an upload; on the next start the journal retries.
