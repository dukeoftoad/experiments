import 'dart:async';
import 'dart:math';

import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveUploadSession');

/// A Drive resumable session expired (404/410): the bytes it already
/// confirmed are unreachable, and the only way on is a fresh session —
/// a full re-transfer of the source. Google keeps sessions around a week,
/// but some interruptions invalidate them sooner.
class DriveUploadSessionExpired implements Exception {
  const DriveUploadSessionExpired(this.reason);

  /// The HTTP status Drive answered with.
  final int reason;

  @override
  String toString() =>
      'The Drive upload session expired (HTTP $reason); it will restart';
}

/// The state machine of one open Drive resumable upload session: where
/// the session lives, how many bytes Drive has confirmed, and the retry
/// policy around each chunk.
///
/// Token freshness is per chunk: every PUT is signed with a token from
/// [tokenProvider] right before it goes out, and a 401 answer triggers
/// one forced refresh before the chunk is resent. Drive sessions survive
/// token rotation — the session is the credential here, not the token.
class DriveUploadSession {
  DriveUploadSession({
    required DriveApi api,
    required Future<String> Function({bool force}) tokenProvider,
    required this.sessionUri,
    required this.total,
    this.confirmed = 0,
    this.maxChunkAttempts = 5,
    this.retryPause = const Duration(seconds: 2),
  }) : _api = api,
       _tokenProvider = tokenProvider;

  final DriveApi _api;
  final Future<String> Function({bool force}) _tokenProvider;

  /// The opaque session URI — a live credential, never logged or
  /// journaled in plain files.
  final String sessionUri;

  /// The transfer's total bytes; null when the source could not say.
  final int? total;

  /// Bytes Drive itself has confirmed — the resume offset.
  int confirmed;

  /// Attempts per chunk before the failure gives up to the job level.
  final int maxChunkAttempts;

  /// Pause between chunk retries, doubling per attempt.
  final Duration retryPause;

  /// Whether the session was answered as expired.
  bool get expired => _expired;
  var _expired = false;

  /// Appends [bytes] — a 256 KiB multiple except the last chunk — at the
  /// session's confirmed offset, with per-chunk retries. [totalOverride]
  /// declares the transfer's total for a `*`-total upload's final chunk
  /// (`bytes start-end/<end+1>`). Returns the finished file when this
  /// chunk completes the upload.
  Future<DriveFileMeta?> append(List<int> bytes, {int? totalOverride}) async {
    if (_expired) {
      throw const DriveUploadSessionExpired(410);
    }
    final total = totalOverride ?? this.total;
    var token = await _tokenProvider();
    var refreshed = false;
    final random = Random();
    Object? lastError;
    for (var attempt = 1; attempt <= maxChunkAttempts; attempt++) {
      try {
        final step = await _api.putSessionChunk(
          token,
          sessionUri: sessionUri,
          bytes: bytes,
          start: confirmed,
          total: total,
        );
        confirmed = step.confirmed;
        return step.meta;
      } on DriveApiException catch (error) {
        lastError = error;
        final status = error.statusCode ?? 0;
        if (status == 401 && !refreshed) {
          // The token died mid-session: one forced refresh, then the same
          // chunk again. A second 401 is a job-level problem.
          refreshed = true;
          token = await _tokenProvider(force: true);
          continue;
        }
        if (status == 401 || status == 403) {
          rethrow;
        }
        if (status == 404 || status == 410) {
          _expired = true;
          throw DriveUploadSessionExpired(status);
        }
        if (!error.retryable) rethrow;
        _log.w(
          'Drive upload chunk attempt $attempt failed '
          '(${error.statusCode ?? 0}): ${error.message}',
        );
      } catch (error) {
        // A network failure mid-PUT: the session keeps its confirmed
        // bytes; resend the same chunk.
        lastError = error;
        if (attempt >= maxChunkAttempts) rethrow;
        _log.w('Drive upload chunk transport failed: $error');
      }
      if (attempt < maxChunkAttempts) {
        final baseMs = retryPause.inMilliseconds * (1 << (attempt - 1));
        final cappedMs = baseMs > 30000 ? 30000 : baseMs;
        final jitterMs = random.nextInt(500);
        await Future<void>.delayed(Duration(milliseconds: cappedMs + jitterMs));
      }
    }
    throw lastError ?? const DriveApiException('The Drive upload failed');
  }

  /// Asks Drive how many bytes the session holds. A session that already
  /// finished answers with its file. An expired session throws
  /// [DriveUploadSessionExpired]. [totalOverride] finalizes a `*`-total
  /// upload whose source has ended: `Content-Range: bytes */<total>`.
  Future<DriveFileMeta?> probe({int? totalOverride}) async {
    final total = totalOverride ?? this.total;
    var token = await _tokenProvider();
    try {
      final step = await _api.querySessionStatus(
        token,
        sessionUri: sessionUri,
        total: total,
      );
      confirmed = step.confirmed;
      return step.meta;
    } on DriveApiException catch (error) {
      final status = error.statusCode ?? 0;
      if (status == 404 || status == 410) {
        _expired = true;
        throw DriveUploadSessionExpired(status);
      }
      if (status == 401 || status == 403) {
        token = await _tokenProvider(force: true);
        final step = await _api.querySessionStatus(
          token,
          sessionUri: sessionUri,
          total: total,
        );
        confirmed = step.confirmed;
        return step.meta;
      }
      rethrow;
    }
  }
}
