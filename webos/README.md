# Mornye Music for LG webOS TV

A small music-only LG webOS TV app. It is intentionally isolated in this directory and does not change Mornye's Flutter or Rust code.

## Features

- Stream audio files shared publicly from Google Drive.
- Scan a public Drive folder and its subfolders for audio files.
- Queue, play/pause, previous/next, seek and volume controls.
- Persist the queue and settings on the TV.
- Navigate with the Magic Remote; media keys are also handled where exposed by webOS.
- No third-party JavaScript libraries, fonts, trackers or backend service.

## Google Drive setup

Folder browsing requires a Google Drive API key:

1. Create a Google Cloud project and enable **Google Drive API v3**.
2. Create an API key. Restrict it to the Drive API and configure an appropriate application restriction for your deployment.
3. Share the Drive folder as **Anyone with the link – Viewer**.
4. Open Mornye Music, paste the API key and folder link, then choose **Load folder**.

For one-off tracks, paste a Google Drive file share link. A public individual file can be added without an API key; an API key enables file metadata lookup and the Drive media endpoint.

**Privacy and access:** this initial webOS version supports public/link-shared content only. It does not sign into Google or access private Drive files. Do not place confidential audio in a public folder. Google may limit downloads or require confirmation for heavily accessed or large files.

## Package and install

Install the LG webOS TV SDK / CLI, then from this directory run:

```sh
ares-package .
```

Register the TV with `ares-setup-device`, then install and launch using the package produced by your CLI:

```sh
ares-install --device YOUR_TV com.mornye.musicplayer_1.0.0_all.ipk
ares-launch --device YOUR_TV com.mornye.musicplayer
```

Use the filename reported by `ares-package` if your SDK version names it differently.

## Testing notes

The app is a standard webOS web app using the HTML audio element. Actual codec support, Google Drive streaming, seeking and playback must be checked on the target TV model and webOS release. Browser-side syntax validation alone cannot certify device playback.

## References

- [LG webOS app metadata](https://webostv.developer.lge.com/develop/references/appinfo-json)
- [LG webOS CLI packaging and deployment](https://webostv.developer.lge.com/develop/tools/cli-dev-guide)
- [Google Drive API: list files and public folders](https://developers.google.com/workspace/drive/api/guides/search-files)
- [Google Drive API: download file content](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/get)
