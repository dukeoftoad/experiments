import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:mornye/providers/download_history_provider.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/services/folder_path_template.dart';
import 'package:mornye/services/history_database.dart';
import 'package:mornye/services/network_storage_service.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveUploads');

/// A finished download waiting for its Drive push: where its file is, which
/// history row owns it and, when known, its file name.
typedef DriveUploadJob = ({
  String localPath,
  String? historyId,
  String? fileName,
});

final driveUploadQueueProvider = Provider<DriveUploadQueue>(
  DriveUploadQueue.new,
);

/// Pushes finished downloads to Google Drive while Auto-push is on, one file
/// at a time, through the `cloud_uploads` journal in history.db: an app
/// killed mid-upload retries after the next start without downloading the
/// song again. A push failure never fails its download; the Cloud Storage
/// page shows the queue and retries it.
class DriveUploadQueue extends ChangeNotifier {
  DriveUploadQueue(this._ref) {
    _ref.onDispose(dispose);
    unawaited(_restore());
  }

  final Ref _ref;

  final _pending = Queue<DriveUploadJob>();
  var _draining = false;
  var _disposed = false;

  /// The upload in flight, for the Cloud Storage page's progress row.
  DriveUploadJob? current;

  /// Bytes sent and total of [current], when the Drive session answers.
  ({int sent, int total})? currentProgress;

  DateTime? _currentStartedAt;
  DateTime? _lastProgressNotifyAt;
  int _currentStartBytes = 0;

  /// Average upload speed of [current] in bytes/sec, or null while warming up.
  double? get currentBytesPerSecond {
    final progress = currentProgress;
    final started = _currentStartedAt;
    if (progress == null || started == null) return null;
    final elapsedMs = DateTime.now().difference(started).inMilliseconds;
    final delta = progress.sent - _currentStartBytes;
    if (elapsedMs < 500 || delta <= 0) return null;
    return delta / (elapsedMs / 1000.0);
  }

  /// Estimated remaining duration of [current], or null when unknown.
  Duration? get currentEta {
    final progress = currentProgress;
    final speed = currentBytesPerSecond;
    if (progress == null || speed == null || speed <= 0 || progress.total <= 0) {
      return null;
    }
    final remaining = progress.total - progress.sent;
    if (remaining <= 0) return Duration.zero;
    return Duration(seconds: (remaining / speed).round());
  }

  /// The most recent failure, shown with its retry action. Also carries
  /// the journal's own reason across an app restart: the retry card would
  /// otherwise say only "The last upload failed" for failures the user
  /// cannot diagnose anymore.
  String? lastError;

  /// The file name the queue will push next, when the journal recorded
  /// one — the Cloud Storage page's waiting line. Restored rows without a
  /// recorded name stay unnamed until their upload resolves it.
  String? get nextFileName {
    final job = _pending.isNotEmpty ? _pending.first : null;
    final name = job?.fileName?.trim() ?? '';
    return name.isEmpty ? null : name;
  }

  /// The local path whose push last finished, and the one whose last
  /// attempt failed. A manual "upload to Drive" run tracks its own batch
  /// against these to show per-file progress; they are otherwise unused.
  String? lastFinishedPath;
  String? lastFailedPath;

  /// Uploads waiting or in flight.
  int get pendingCount => _pending.length + (current == null ? 0 : 1);

  Set<String> get _pendingPaths => {
    if (current != null) current!.localPath,
    for (final job in _pending) job.localPath,
  };

  var _failedCount = 0;

  /// Uploads whose last attempt failed.
  int get failedCount => _failedCount;

  var _uploadedCount = 0;

  /// Uploads finished since the app started.
  int get uploadedCount => _uploadedCount;

  /// Whether [job] should go to Drive now: Auto-push is on. Network-stored
  /// downloads are left out: their files sit on a server already. The
  /// journal row lands before the queue picks the job up, so a fast drain
  /// can never finish an upload its journal entry has not yet recorded.
  void enqueue(DriveUploadJob job) {
    if (_disposed) return;
    final path = job.localPath;
    if (path.isEmpty || path.startsWith('network://')) return;
    unawaited(
      DriveService.instance.initialize().then((_) async {
        if (_disposed) return;
        if (!DriveService.instance.autoPushToDrive) return;
        await _admit(job);
      }),
    );
  }

  /// Journals [jobs] regardless of the Auto-push switch — the manual
  /// "upload to Drive" flow — and starts the queue. Returns the paths the
  /// queue actually took on: a path already uploaded (its journal row is
  /// gone) or already waiting is left out, so the caller's progress only
  /// counts work that will happen.
  Future<Set<String>> enqueueBatch(List<DriveUploadJob> jobs) async {
    if (_disposed) return const {};
    await DriveService.instance.initialize();
    final accepted = <String>{};
    for (final job in jobs) {
      final path = job.localPath;
      if (path.isEmpty || path.startsWith('network://')) continue;
      // Stage while the storage document's read grant is alive — this is
      // the freshest it will ever be. The journal row keeps the original
      // path either way; the staged copy is the retry's fallback bytes.
      await _stageContentSource(path);
      await HistoryDatabase.instance.enqueueCloudUpload(
        localPath: path,
        historyId: job.historyId,
        fileName: job.fileName,
      );
      accepted.add(path);
    }
    await _loadJournal();
    notifyListeners();
    _drain();
    // Rows the journal no longer holds were uploaded before; rows held by
    // the in-flight upload finish on their own.
    return accepted.intersection(_pendingPaths);
  }

  /// Stops waiting on [paths]: their journal rows and queue entries go, so
  /// a cancelled manual upload never starts the rest of its batch. The
  /// upload in flight keeps going — its file lands on Drive and maps into
  /// the cloud library all the same.
  Future<void> cancelBatch(Iterable<String> paths) async {
    if (_disposed) return;
    final drop = paths.toSet();
    for (final path in drop) {
      try {
        await HistoryDatabase.instance.finishCloudUpload(path);
      } catch (_) {}
      _pending.removeWhere((job) => job.localPath == path);
      if (path.startsWith('content://')) {
        try {
          final staged = await _stagedFileFor(path);
          if (await staged.exists()) await staged.delete();
        } catch (_) {}
      }
    }
    await _loadCounts();
    notifyListeners();
  }

  /// Journals [job] and lines it up. The journal row lands before the
  /// queue picks the job up, so a fast drain can never finish an upload
  /// its journal entry has not yet recorded.
  Future<void> _admit(DriveUploadJob job) async {
    await _stageContentSource(job.localPath);
    await HistoryDatabase.instance.enqueueCloudUpload(
      localPath: job.localPath,
      historyId: job.historyId,
      fileName: job.fileName,
    );
    _pending.add(job);
    notifyListeners();
    _drain();
  }

  /// Puts every failed push back in line, as the Retry action does.
  Future<void> retryFailed() async {
    if (_disposed) return;
    await DriveService.instance.initialize();
    await HistoryDatabase.instance.resetCloudUploadAttempts();
    _failedCount = 0;
    lastError = null;
    await _loadJournal();
    notifyListeners();
    _drain();
  }

  /// Reloads the counts the Cloud Storage page shows.
  Future<void> refreshCounts() async {
    if (_disposed) return;
    await _loadCounts();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_driveListenerAttached) {
      DriveService.instance.removeListener(_onDriveChanged);
      _driveListenerAttached = false;
    }
    _pending.clear();
    super.dispose();
  }

  // ---------------------------------------------------------------- private

  var _driveListenerAttached = false;

  Future<void> _restore() async {
    if (_disposed) return;
    // The listener goes on first: whatever initialization does — restore a
    // session, fail offline — a later connect must still wake this queue.
    if (!_driveListenerAttached) {
      _driveListenerAttached = true;
      // Connecting later must wake the queue: jobs journaled while Drive
      // was off wait exactly until this fires, whether the connection
      // comes back from a sign-in or from the restored session.
      DriveService.instance.addListener(_onDriveChanged);
    }
    try {
      await DriveService.instance.initialize();
      await _loadCounts();
      if (DriveService.instance.connected) {
        // The journal is the authority across restarts: interrupted pushes
        // (attempts == 0, the app was killed mid-upload) and failed ones
        // (attempts > 0) alike come back in line here.
        await _loadJournal();
        unawaited(_sweepStagedOrphans());
        notifyListeners();
        _drain();
      } else {
        // Orphan sweeping needs the journal, not a connection.
        unawaited(_sweepStagedOrphans());
      }
    } catch (error) {
      _log.w('Could not restore the Drive upload journal: $error');
    }
  }

  /// A Drive state change with a live session reloads the journal and
  /// drains: the connect-time catch-up for everything queued while the
  /// account was offline. No-op while a drain is already running — its
  /// loop picks up whatever is queued.
  void _onDriveChanged() {
    if (_disposed || _draining) return;
    if (!DriveService.instance.connected) return;
    unawaited(() async {
      try {
        await _loadJournal();
        await _loadCounts();
        notifyListeners();
        _drain();
      } catch (error) {
        _log.w('Could not resume the Drive upload journal: $error');
      }
    }());
  }

  Future<void> _loadJournal() async {
    // The journal is the authority: rebuild the queue from it instead of
    // appending, so a retry never double-lines a job that is already
    // waiting (and would then upload twice, suffixed "(2)").
    final rows = await HistoryDatabase.instance.pendingCloudUploads();
    _pending.clear();
    for (final row in rows) {
      final localPath = row['local_path'] as String;
      if (localPath == current?.localPath) continue;
      _pending.add((
        localPath: localPath,
        historyId: row['history_id'] as String?,
        fileName: row['file_name'] as String?,
      ));
    }
  }

  Future<void> _loadCounts() async {
    final rows = await HistoryDatabase.instance.pendingCloudUploads();
    var failed = 0;
    String? journalError;
    for (final row in rows) {
      if (((row['attempts'] as num?) ?? 0) <= 0) continue;
      failed++;
      // The newest queued failure speaks for the whole card: rows come
      // ordered oldest first, so the last failed row seen is the latest
      // one the queue has.
      final error = (row['last_error'] as String?)?.trim() ?? '';
      if (error.isNotEmpty) {
        journalError = error;
      }
    }
    _failedCount = failed;
    // A restart clears the in-memory error but never the journal's: keep
    // the in-memory one when it is fresher, fall back to the journal's
    // when there is nothing to show yet.
    lastError ??= journalError;
  }

  Future<void> _drain() async {
    if (_disposed || _draining) return;
    _draining = true;
    try {
      while (_pending.isNotEmpty && !_disposed) {
        if (!DriveService.instance.connected) {
          // The journal keeps the rest until the next connect or start.
          return;
        }
        final job = _pending.removeFirst();
        current = job;
        currentProgress = null;
        _currentStartedAt = null;
        _lastProgressNotifyAt = null;
        _currentStartBytes = 0;
        notifyListeners();
        var finished = false;
        try {
          await _upload(job);
          _uploadedCount++;
          finished = true;
        } on DriveApiException catch (error) {
          if (error.statusCode == 401) {
            try {
              await DriveService.instance.forceAccessToken();
              // One immediate retry with the fresh token.
              await _upload(job);
              _uploadedCount++;
              finished = true;
            } catch (retryError) {
              await _fail(job, retryError);
            }
          } else {
            await _fail(job, error);
          }
        } catch (error) {
          await _fail(job, error);
        }
        if (finished) {
          lastFinishedPath = job.localPath;
          lastFailedPath = null;
          await HistoryDatabase.instance.finishCloudUpload(job.localPath);
        }
        current = null;
        currentProgress = null;
        _currentStartedAt = null;
        _lastProgressNotifyAt = null;
        _currentStartBytes = 0;
        await _loadCounts();
        notifyListeners();
      }
    } finally {
      _draining = false;
      notifyListeners();
    }
  }

  Future<void> _fail(DriveUploadJob job, Object error) async {
    lastError = error is DriveApiException
        ? error.message
        : 'The Drive upload failed';
    lastFinishedPath = null;
    lastFailedPath = job.localPath;
    _log.w('Could not push ${job.localPath} to Drive: $error');
    try {
      await HistoryDatabase.instance.recordCloudUploadFailure(
        job.localPath,
        lastError!,
      );
    } catch (journalError) {
      _log.w('Could not journal the failed upload: $journalError');
    }
  }

  Future<void> _upload(DriveUploadJob job) async {
    final history = HistoryDatabase.instance;

    // The file name: what the journal kept, else the history row's own
    // record of it — the storage document's name, its path's last segment
    // or the song's own `Title - Artist.ext` — else the local path's. A
    // `content://` URI hides its name from its path, so the row matters.
    var fileName = job.fileName;
    final historyId = job.historyId;
    if ((fileName == null || fileName.trim().isEmpty) && historyId != null) {
      var row = await history.getById(historyId);
      if (row == null) {
        // The journal can outrun the history write of a download that
        // just finished; give the row one moment to land first.
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        row = await history.getById(historyId);
      }
      if (row != null) fileName = _nameOfRow(row);
    }
    if (fileName == null || fileName.trim().isEmpty) {
      fileName = _fileNameOf(job.localPath);
    }
    if (fileName == null || fileName.trim().isEmpty) {
      throw const DriveApiException(
        'Could not determine the file name of the download',
      );
    }
    // Restored jobs usually start with a null fileName, and the Cloud
    // Storage page would sit on the generic "A track" for the whole
    // transfer. The resolved name goes back into the in-flight job.
    if (current != null && current!.localPath == job.localPath) {
      current = (
        localPath: job.localPath,
        historyId: job.historyId,
        fileName: fileName,
      );
      notifyListeners();
    }

    // The bytes: a plain file directly, an Android storage document
    // through its durable staged copy. The staged copy is what survives
    // restarts — a `content://` read grant dies with the process that
    // received it, so a retry that rereads the document after an app
    // restart failed forever with "Could not open the downloaded storage
    // document". Staging happens at journal time (grant alive); the
    // upload falls back to a fresh copy, and only gives up when both the
    // document and its staged copy are unreadable.
    final source = job.localPath;
    File file;
    String? stagedCopy;
    if (source.startsWith('content://')) {
      final staged = await _stageContentSource(source);
      if (staged == null) {
        throw const DriveApiException(
          'Could not open the downloaded storage document — its storage '
          'access was lost. Re-download the song, or pick the file again '
          'from the Library to upload it',
        );
      }
      file = staged;
      stagedCopy = staged.path;
    } else {
      file = File(source);
      if (!await file.exists()) {
        // The file is gone for good: no retry can ever push it, so the
        // journal entry is dropped without a failure. The dropped marker
        // still goes out — a manual upload tracking this path must see it
        // accounted, or its progress would wait on a path that never
        // uploads again.
        _log.w('Cloud upload source is gone: $source');
        // Direct, not ??=: a stale error from an earlier job must not
        // stand in for this one's reason on the retry card.
        lastError = 'The file is gone from the device';
        lastFinishedPath = null;
        lastFailedPath = source;
        await history.finishCloudUpload(source);
        return;
      }
    }

    var reached = false;
    try {
      final meta = await DriveService.instance.uploadFile(
        file,
        name: fileName,
        onProgress: (sent, total) {
          final now = DateTime.now();
          if (_currentStartedAt == null) {
            _currentStartedAt = now;
            _currentStartBytes = sent;
          }
          currentProgress = (sent: sent, total: total);
          final edge = sent <= 0 || (total > 0 && sent >= total);
          final last = _lastProgressNotifyAt;
          if (edge ||
              last == null ||
              now.difference(last).inMilliseconds >= 300) {
            _lastProgressNotifyAt = now;
            notifyListeners();
          }
        },
      );
      final driveSource = NetworkStorageService.source(
        driveConnectionId,
        driveEntryPath(meta.id, meta.name),
      );
      await history.upsertCloudTrack(
        localPath: source,
        historyId: job.historyId,
        driveFileId: meta.id,
        fileName: meta.name,
        size: meta.size,
      );
      // The Drive origin only claims a row no other network origin owns.
      if (job.historyId case final historyId?) {
        if (await history.getOriginFilePath(historyId) == null) {
          await history.setCloudOrigin(historyId, driveSource);
        }
      }
      // Library rows pick the new cloud origin up on the next reload.
      unawaited(
        _ref
            .read(downloadHistoryProvider.notifier)
            .refreshFromStorage()
            .catchError((Object _) {}),
      );
      reached = true;
    } finally {
      // A staged copy whose upload completed is device space wasted —
      // drop it, including the reconciled case where Drive already held
      // the file. A failed attempt keeps its copy: the next retry reads
      // those bytes instead of facing the storage document again.
      if (reached && stagedCopy != null) {
        try {
          await File(stagedCopy).delete();
        } catch (_) {}
      }
    }
  }

  // ------------------------------------------------------------- staging

  /// The durable staged copy of a `content://` source, or null when the
  /// document and every fallback are unreadable. Lives in the app's
  /// support directory — not the provider temp cache, which Android may
  /// clear at any moment — keyed by the URI's hash, reused across
  /// retries, deleted once the upload lands.
  Future<File?> _stageContentSource(String source) async {
    try {
      final staged = await _stagedFileFor(source);
      final existing = File(staged.path);
      if (await existing.exists() && await existing.length() > 0) {
        return existing;
      }
      final temp = await PlatformBridge.copyContentUriToTemp(source);
      if (temp == null) {
        return existing.existsSync() ? existing : null;
      }
      final tempFile = File(temp);
      try {
        // Move, not copy: the temp cache is exactly the storage the OS
        // reclaims; keeping the bytes there would re-create the bug.
        return await tempFile.rename(staged.path);
      } catch (_) {
        try {
          await tempFile.copy(staged.path);
          try {
            await tempFile.delete();
          } catch (_) {}
          return staged;
        } catch (error) {
          _log.w('Could not keep the staged copy of $source: $error');
          return null;
        }
      }
    } catch (error) {
      _log.w('Could not stage $source: $error');
      return null;
    }
  }

  /// The staged file's fixed path for [source]: the URI's SHA-1 with a
  /// uniform extension. The name on Drive comes from [upload]'s `name`,
  /// never from this file, so every caller — journal time without a file
  /// name, upload time with one — must agree on one path.
  Future<File> _stagedFileFor(String source) async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'drive_upload_stage'));
    await dir.create(recursive: true);
    final key = sha1.convert(utf8.encode(source)).toString();
    return File(p.join(dir.path, '$key.audio'));
  }

  /// Removes staged copies no pending journal row can ever reach again:
  /// uploads that finished, were cancelled, or whose journal rows were
  /// dropped. Runs once at restore, after the journal is read.
  Future<void> _sweepStagedOrphans() async {
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, 'drive_upload_stage'));
      if (!await dir.exists()) return;
      final rows = await HistoryDatabase.instance.pendingCloudUploads();
      final liveKeys = {
        for (final row in rows)
          if ((row['local_path'] as String?) case final path?)
            if (path.startsWith('content://'))
              sha1.convert(utf8.encode(path)).toString(),
      };
      await for (final entry in dir.list()) {
        if (entry is! File) continue;
        final key = p.basenameWithoutExtension(entry.path);
        if (liveKeys.contains(key)) continue;
        try {
          await entry.delete();
        } catch (_) {}
      }
    } catch (error) {
      _log.w('Could not sweep the upload staging: $error');
    }
  }

  static String? _fileNameOf(String path) {
    if (path.isEmpty) return null;
    if (path.startsWith('content://')) {
      // A document URI keeps its file name, when it carries one, after
      // the last `/` of its id and the `:` of `primary:Music/Song.flac`.
      // A bare numeric document id is not a name.
      final segment = Uri.tryParse(path)?.pathSegments.lastOrNull;
      final name = segment?.split(RegExp(r'[/:]')).last ?? '';
      return name.contains('.') && name.trim().isNotEmpty ? name : null;
    }
    final name = path.split(RegExp(r'[\\/]')).last;
    return name.isEmpty ? null : name;
  }

  /// The name a history row keeps for its file: the storage document's
  /// own name, else the file path's, else the song's own
  /// `Title - Artist.ext` — so a row without any file fields still names
  /// its Drive copy.
  static String? _nameOfRow(Map<String, dynamic> row) {
    final saf = row['saf_file_name'] as String?;
    if (saf != null && saf.trim().isNotEmpty) return saf;
    final fromPath = _fileNameOf(row['file_path'] as String? ?? '');
    if (fromPath != null) return fromPath;
    final track = (row['track_name'] as String?)?.trim() ?? '';
    if (track.isEmpty) return null;
    final artist = (row['artist_name'] as String?)?.trim() ?? '';
    final stem = artist.isEmpty ? track : '$track - $artist';
    final format = (row['format'] as String?)?.trim().toLowerCase() ?? '';
    final extension = RegExp(r'^[a-z0-9]{1,10}$').hasMatch(format)
        ? format
        : 'audio';
    return '${FolderPathTemplate.sanitizeComponent(stem)}.$extension';
  }
}
