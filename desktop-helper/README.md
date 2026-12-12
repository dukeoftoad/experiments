# Mornye Music PC Helper

The PC companion lets you curate public Google Drive file and folder links on Windows, macOS or Linux, then send that catalog to Mornye Music on an LG webOS TV. It uses the same paired transfer API as Mornye Setup for Android.

## Requirements

- Python 3.10 or later (the source script uses only the Python standard library).
- The PC and LG TV on the same private home network.
- A Google Drive API key with the Drive API enabled.

## Run it

**Windows:** double-click `start-windows.bat`.

**macOS / Linux:** open a terminal in this folder and run:

```sh
python3 mornye_helper.py
```

Or download the standalone `mornye-pc-helper` executable from the matching operating-system artifact in the GitHub Actions **Validate Mornye PC Helper** workflow.

The helper opens the public source manager in your browser at `http://127.0.0.1:8788`. Enter the Google Drive API key and paste one public file/folder share URL per line. Optional formats are `Label | URL` or a `folder:` / `file:` prefix. Keep original `resourcekey=` values in the share URLs. Select **Save public library links**.

The helper displays the computer's LAN URL(s) and an eight-digit pairing code. On the TV, open **Settings → Phone / PC companion**, enter the PC's LAN URL and pairing code, then select **Import public library links**. The TV imports the catalog and queries Google Drive directly. The PC helper can be closed after the import completes.

## Supported audio types

The helper accepts FLAC, MP3, M4A/M4B, AAC, WAV, OGG/OGA, Opus, WebM audio, WMA, AIFF, ALAC, APE, WavPack, AMR, 3GP and MIDI extensions. LG webOS TV 4.0 documents native playback support for FLAC, MP3, PCM WAV, OGG/Vorbis and WMA; AAC/AMR may be supported in compatible MP4/3GP containers. Other listed extensions are best-effort only and depend on the TV's firmware codecs. See the [LG webOS TV 4.0 AV format table](https://webostv.developer.lge.com/develop/specifications/video-audio-40).

## Security

The PC server listens on LAN interfaces but rejects non-private peer addresses. Pairing uses an eight-digit code, locks after repeated failures, and issues a 12-hour bearer token. Catalog edits are accepted only from a loopback browser on the PC; the local editor endpoints do not enable cross-origin access. The helper stores its catalog under `~/.mornye-helper/public_sources.json` with restrictive file permissions where supported. It does not store Google user OAuth tokens, relay public audio, or need router port forwarding.

## Test

```sh
python3 -m py_compile mornye_helper.py
python3 mornye_helper.py --self-test
```
