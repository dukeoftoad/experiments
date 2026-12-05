import 'dart:async';

import 'package:mornye/services/download_stream_service.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_upload_session.dart';
import 'package:mornye/services/drive_stream_upload_journal.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveStreamUpload');

/// The result of a completed direct-streaming transfer.
typedef DriveStreamUploadOutcome = ({DriveFileMeta meta, int sent});

/// Feeds a download's byte stream into a Google Drive resumable upload
/// session, chunk by chunk, so no complete local audio file needs to be
/// kept: the source streams, Drive confirms, the journal remembers, and
/// an interruption continues from Drive's own confirmed offset.
///
/// Bounded memory by construction: one [chunkSize] buffer is assembled
/// from the pull-based source, uploaded, then the next one is assembled —
/// the source is never read ahead of the session's appetite. The
/// [checkpoint] callback throws to cancel (queue pause/dismiss), leaving
/// the journal and session resumable.
class DriveStreamUploader {
  DriveStreamUploader({
    required DriveApi api,
    required Future<String> Function({bool force}) tokenProvider,
    required this.folderId,
    required DriveStreamUploadJournal journal,
    this.chunkSize = defaultChunkSize,
    this.maxChunkAttempts = 5,
    this.retryPause = const Duration(seconds: 2),
  }) : _api = api,
       _tokenProvider = tokenProvider,
       _journal = journal;

  /// 8 MiB — 32 × 256 KiB, the multiple of 256 KiB Google's resumable
  /// protocol asks for; large enough to amortize request overhead, small
  /// enough for a mobile connection to finish one chunk in a timeout.
  static const int defaultChunkSize = 8 * 1024 * 1024;

  final DriveApi _api;
  final Future<String> Function({bool force}) _tokenProvider;
  final DriveStreamUploadJournal _journal;

  /// The Drive folder the session uploads into.
  final String folderId;

  /// The upload chunk size; a multiple of 256 KiB except the final chunk.
  final int chunkSize;

  final int maxChunkAttempts;
  final Duration retryPause;

  /// Streams [openSource]'s bytes to Drive as [fileName].
  ///
  /// [openSource] is a factory because a resumed transfer opens its
  /// source at Drive's confirmed offset, not at the beginning — the
  /// uploader decides the offset after probing the journaled session.
  /// [checkpoint] is called before every chunk; throwing cancels.
  Future<DriveStreamUploadOutcome> upload({
    required String itemId,
    required DownloadStreamSource Function(int resumeOffset) openSource,
    required String fileName,
    required String stagedPath,
    String? mimeType,
    String? historyId,
    String trackId = '',
    String service = '',
    void Function(int sent, int total)? onProgress,
    void Function()? checkpoint,
  }) async {
    checkpoint?.call();

    // The transfer's total, when the source can say.
    final probeSource = openSource(0);
    final total = await probeSource.contentLength;
    if (total != null && total <= 0) {
      throw const DriveApiException(
        'The staged file is empty — nothing to upload',
      );
    }
    final type = mimeType ?? probeSource.mimeType;

    // Reconciliation: a same-name, same-size file already in the folder
    // is this transfer's own finished result from an earlier attempt —
    // adopt it instead of pushing the bytes again.
    if (total != null) {
      final adopted = await _reconcile(fileName, total);
      if (adopted != null) {
        await _journal.remove(itemId);
        onProgress?.call(total, total);
        return (meta: adopted, sent: total);
      }
    }
    checkpoint?.call();

    // The journal is the interruption memory: an entry with a live
    // session resumes from Drive's own confirmed offset.
    final existing = await _journal.entry(itemId);
    var confirmed = 0;
    var sessionUri = await _journal.readSession(itemId);
    if (sessionUri != null && total != null && existing != null) {
      try {
        final session = DriveUploadSession(
          api: _api,
          tokenProvider: _tokenProvider,
          sessionUri: sessionUri,
          total: total,
          confirmed: 0,
        );
        final alreadyDone = await session.probe();
        if (alreadyDone != null) {
          // The session finished after all — the crash lost the answer,
          // not the file.
          await _journal.remove(itemId);
          onProgress?.call(total, total);
          return (meta: alreadyDone, sent: total);
        }
        final probed = session.confirmed;
        confirmed = probed < 0
            ? 0
            : probed > total
            ? total
            : probed;
      } on DriveUploadSessionExpired {
        _log.i('Drive session for $itemId expired; restarting the transfer');
        sessionUri = null;
      } catch (error) {
        // The probe failed (network, Drive); a fresh session is safe —
        // the old one simply goes unused.
        _log.w('Could not probe the Drive session: $error');
        sessionUri = null;
      }
    } else {
      sessionUri = null;
    }

    if (sessionUri == null) {
      final token = await _tokenProvider();
      sessionUri = await _api.initiateResumableSession(
        token,
        name: fileName,
        folderId: folderId,
        mimeType: type,
        contentLength: total,
      );
      await _journal.writeSession(itemId, sessionUri);
      confirmed = 0;
    }

    await _journal.put(
      DriveStreamJournalEntry(
        id: itemId,
        fileName: fileName,
        stagedPath: stagedPath,
        folderId: folderId,
        status: 'uploading',
        confirmedBytes: confirmed,
        attempts: existing?.attempts ?? 0,
        trackId: trackId,
        service: service,
        historyId: historyId,
        contentLength: total,
        createdAt: existing?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    final session = DriveUploadSession(
      api: _api,
      tokenProvider: _tokenProvider,
      sessionUri: sessionUri,
      total: total,
      confirmed: confirmed,
      maxChunkAttempts: maxChunkAttempts,
      retryPause: retryPause,
    );

    try {
      final meta = await _pump(
        session: session,
        openSource: openSource,
        itemId: itemId,
        total: total,
        onProgress: onProgress,
        checkpoint: checkpoint,
      );
      await _journal.remove(itemId);
      return (meta: meta, sent: total ?? session.confirmed);
    } catch (error) {
      await _fail(itemId, error);
      rethrow;
    }
  }

  /// The chunk pump: assembles [chunkSize] buffers from the source (the
  /// final chunk carries whatever remains) and appends each to the
  /// session. One buffer in flight at a time — the source's pull-based
  /// stream supplies the backpressure, keeping memory bounded to one
  /// chunk plus whatever the source yields.
  Future<DriveFileMeta> _pump({
    required DriveUploadSession session,
    required DownloadStreamSource Function(int resumeOffset) openSource,
    required String itemId,
    required int? total,
    required void Function(int sent, int total)? onProgress,
    required void Function()? checkpoint,
  }) async {
    final source = openSource(session.confirmed);
    final iterator = StreamIterator<List<int>>(source.stream);
    try {
      onProgress?.call(session.confirmed, total ?? 0);
      // Bytes of the last source piece that did not fit the current
      // chunk; carried into the next one so every intermediate chunk is
      // exactly `chunkSize` — a 256 KiB multiple, as the resumable
      // protocol requires — and only the final chunk is the remainder.
      List<int>? pending;
      while (total == null || session.confirmed < total) {
        var want = chunkSize;
        if (total != null) {
          final left = total - session.confirmed;
          want = left < chunkSize ? left : chunkSize;
        }
        if (want <= 0) break;
        final chunk = <int>[];
        if (pending != null) {
          final take = pending.length < want ? pending.length : want;
          chunk.addAll(pending.sublist(0, take));
          pending = take < pending.length ? pending.sublist(take) : null;
        }
        while (chunk.length < want) {
          if (!await iterator.moveNext()) break;
          final piece = iterator.current;
          final fits = want - chunk.length;
          if (piece.length > fits) {
            chunk.addAll(piece.sublist(0, fits));
            pending = piece.sublist(fits);
          } else {
            chunk.addAll(piece);
          }
        }
        if (chunk.isEmpty) break;
        checkpoint?.call();
        // An unknown total can only be declared once the source has
        // ended — a short chunk is the source's own last word.
        final declareTotal = total == null && chunk.length < want
            ? session.confirmed + chunk.length
            : null;
        final meta = await session.append(chunk, totalOverride: declareTotal);
        await _journal.update(
          itemId,
          confirmedBytes: session.confirmed,
          status: 'uploading',
        );
        onProgress?.call(session.confirmed, total ?? session.confirmed);
        if (meta != null) {
          return meta;
        }
      }
      if (total != null && session.confirmed < total) {
        throw const DriveApiException(
          'The audio stream ended before its declared size',
        );
      }
      // The source ended without Drive answering 200/201 for the final
      // bytes (a `*` total, or a server that answered 308 to the very
      // last chunk): ask the session to finalize with the now-known
      // total — an empty `Content-Range: bytes */total` PUT.
      final meta = await session.probe(
        totalOverride: total ?? session.confirmed,
      );
      if (meta != null) return meta;
      throw const DriveApiException(
        'The Drive upload finished without a file id',
      );
    } finally {
      await iterator.cancel();
    }
  }

  /// A same-name file in the folder whose size matches [total] is this
  /// transfer's own earlier result; the resumable equivalent of the
  /// auto-push reconciliation.
  Future<DriveFileMeta?> _reconcile(String fileName, int total) async {
    try {
      final token = await _tokenProvider();
      final existing = await _api.findFileInFolder(
        token,
        folderId: folderId,
        name: fileName,
      );
      if (existing != null && existing.size == total) {
        return existing;
      }
    } catch (error) {
      // A failed reconciliation never blocks the transfer.
      _log.w('Could not reconcile the Drive folder: $error');
    }
    return null;
  }

  Future<void> _fail(String itemId, Object error) async {
    try {
      final existing = await _journal.entry(itemId);
      await _journal.update(
        itemId,
        status: 'failed',
        attempts: (existing?.attempts ?? 0) + 1,
        lastError: error.toString(),
      );
    } catch (journalError) {
      _log.w('Could not journal the failed stream upload: $journalError');
    }
  }
}
