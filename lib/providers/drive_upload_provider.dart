import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:mornye/providers/download_history_provider.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';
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

  /// The most recent failure, shown with its retry action.
  String? lastError;

  /// Uploads waiting or in flight.
  int get pendingCount => _pending.length + (current == null ? 0 : 1);

  var _failedCount = 0;

  /// Uploads whose last attempt failed.
  int get failedCount => _failedCount;

  var _uploadedCount = 0;

  /// Uploads finished since the app started.
  int get uploadedCount => _uploadedCount;

  /// Queues [job] when Auto-push after download is on. Network-stored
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
        await HistoryDatabase.instance.enqueueCloudUpload(
          localPath: path,
          historyId: job.historyId,
          fileName: job.fileName,
        );
        _pending.add(job);
        notifyListeners();
        _drain();
      }),
    );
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
    _pending.clear();
    super.dispose();
  }

  // ---------------------------------------------------------------- private

  Future<void> _restore() async {
    if (_disposed) return;
    try {
      await DriveService.instance.initialize();
      await _loadCounts();
      if (DriveService.instance.connected && _failedCount > 0) {
        // A previous run's failed pushes try again once the app is back.
        await retryFailed();
      }
    } catch (error) {
      _log.w('Could not restore the Drive upload journal: $error');
    }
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
    _failedCount = rows
        .where((row) => ((row['attempts'] as num?) ?? 0) > 0)
        .length;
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
          await HistoryDatabase.instance.finishCloudUpload(job.localPath);
        }
        current = null;
        currentProgress = null;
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

    // The file name: what the download finished with, else the history
    // row's own record of it.
    var fileName = job.fileName;
    final historyId = job.historyId;
    if ((fileName == null || fileName.trim().isEmpty) && historyId != null) {
      final row = await history.getById(historyId);
      if (row != null) {
        fileName = row['saf_file_name'] as String?;
        if (fileName == null || fileName.trim().isEmpty) {
          fileName = _fileNameOf(row['file_path'] as String? ?? '');
        }
      }
    }
    if (fileName == null || fileName.trim().isEmpty) {
      fileName = _fileNameOf(job.localPath);
    }
    if (fileName == null || fileName.trim().isEmpty) {
      throw const DriveApiException(
        'Could not determine the file name of the download',
      );
    }

    // The bytes: directly, or through a temp copy of an Android storage
    // document, as the network upload staging does.
    final source = job.localPath;
    File? file;
    String? tempCopy;
    if (source.startsWith('content://')) {
      final temp = await PlatformBridge.copyContentUriToTemp(source);
      if (temp == null) {
        throw const DriveApiException(
          'Could not open the downloaded storage document',
        );
      }
      file = File(temp);
      tempCopy = temp;
    } else {
      file = File(source);
      if (!await file.exists()) {
        // The file is gone for good: no retry can ever push it, so the
        // journal entry is dropped without a failure.
        _log.w('Cloud upload source is gone: $source');
        await history.finishCloudUpload(source);
        return;
      }
    }

    try {
      final meta = await DriveService.instance.uploadFile(
        file,
        name: fileName,
        onProgress: (sent, total) {
          currentProgress = (sent: sent, total: total);
          notifyListeners();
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
    } finally {
      if (tempCopy != null) {
        try {
          await File(tempCopy).delete();
        } catch (_) {}
      }
    }
  }

  static String? _fileNameOf(String path) {
    if (path.isEmpty) return null;
    if (path.startsWith('content://')) return null;
    final name = path.split(RegExp(r'[\\/]')).last;
    return name.isEmpty ? null : name;
  }
}
