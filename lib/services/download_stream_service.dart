import 'dart:async';
import 'dart:io';

/// A download's audio, normalized into a Dart byte stream ready to feed a
/// Google Drive resumable upload session — the seam between "where the
/// bytes come from" and "where the bytes go".
///
/// Mornye's provider byte engine is native (the staged, resumable,
/// checksum-verified transfer the Rust backend owns), so Dart-side sources
/// today wrap durable staged files. The abstraction exists so a future
/// provider-to-Drive native chunk channel, an HTTP range re-fetch during
/// recovery, or an in-memory conversion pipe can join the same Drive
/// streaming uploader without touching it.
abstract class DownloadStreamSource {
  /// The audio bytes, starting at the source's own beginning (see
  /// [startOffset] on file-backed sources for resume). Pull-based: the
  /// consumer's read pace is the backpressure, so a bounded consumer keeps
  /// the producer bounded.
  Stream<List<int>> get stream;

  /// The total number of bytes [stream] yields, when known, resolved
  /// asynchronously because file-backed sources stat their file. A known
  /// length lets the Drive session declare `X-Upload-Content-Length`, keeps
  /// the "already uploaded" size reconciliation honest, and makes progress
  /// exact. Null means the stream must upload with a `*` total.
  Future<int?> get contentLength;

  /// The file name the bytes land under at the destination.
  String get fileName;

  /// The audio MIME type, from the extension when nothing better is known.
  String get mimeType;

  /// Releases whatever the source holds. Idempotent; the stream may simply
  /// end on its own afterwards. Never throws.
  Future<void> cancel();
}

/// A file-backed [DownloadStreamSource]: the finalized output of a
/// completed native download, streamed into Drive.
///
/// [startOffset] resumes from a Drive-confirmed offset after an
/// interruption: the file holds all the bytes, the upload session already
/// holds the first `startOffset` of them, so the stream simply begins at
/// that byte. `contentLength` stays the file's full size — it is the total
/// the Drive session expects, not the number of bytes left to read.
class FileDownloadStreamSource implements DownloadStreamSource {
  FileDownloadStreamSource(
    this.file, {
    required String fileName,
    this.startOffset = 0,
    String? mimeType,
  }) : _fileName = fileName,
       _mimeType = mimeType ?? audioMimeForFileName(fileName);

  final File file;
  final int startOffset;
  final String _fileName;
  final String _mimeType;

  @override
  Stream<List<int>> get stream => file.openRead(startOffset);

  @override
  Future<int?> get contentLength async {
    try {
      return await file.length();
    } catch (_) {
      return null;
    }
  }

  @override
  String get fileName => _fileName;

  @override
  String get mimeType => _mimeType;

  @override
  Future<void> cancel() async {}
}

/// Normalizes provider outputs into [DownloadStreamSource]s and owns the
/// byte-level facts the Drive streaming pipeline needs. Version 1
/// normalizes the native download's finalized staged file; the interface
/// is where future true provider byte streams plug in.
class DownloadStreamService {
  const DownloadStreamService();

  /// A stream source over [file], resumed from [startOffset] when the
  /// Drive session already holds that many bytes.
  FileDownloadStreamSource sourceForFile(
    File file, {
    required String fileName,
    int startOffset = 0,
  }) => FileDownloadStreamSource(
    file,
    fileName: fileName,
    startOffset: startOffset,
  );

  /// The audio MIME type a file name implies; `application/octet-stream`
  /// for anything unrecognized, which Drive accepts for audio playback
  /// through its own content-type sniffing.
  static String mimeFor(String fileName) => audioMimeForFileName(fileName);
}

/// The audio MIME map, by extension. Drive keeps the content type on the
/// stored file, and some players (Mornye's proxy included) read it back
/// when answering playback requests, so the honest type is worth setting.
String audioMimeForFileName(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final extension = dot > 0 ? fileName.substring(dot + 1).toLowerCase() : '';
  return switch (extension) {
    'flac' => 'audio/flac',
    'mp3' => 'audio/mpeg',
    'm4a' || 'mp4' => 'audio/mp4',
    'aac' => 'audio/aac',
    'ogg' || 'oga' => 'audio/ogg',
    'opus' => 'audio/ogg',
    'wav' => 'audio/wav',
    'aiff' || 'aif' => 'audio/aiff',
    'wv' => 'audio/x-wavpack',
    _ => 'application/octet-stream',
  };
}
