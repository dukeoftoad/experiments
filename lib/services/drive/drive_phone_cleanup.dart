import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/services/history_database.dart';
import 'package:mornye/services/network_storage_service.dart';
import 'package:mornye/utils/file_access.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DrivePhoneCleanup');

/// One local file whose Drive copy the account holds: what "clear my
/// phone" may delete to free space, while the track keeps streaming from
/// Google Drive.
class DriveCleanupTarget {
  const DriveCleanupTarget({
    required this.localPath,
    required this.driveFileId,
    required this.fileName,
    required this.historyId,
    required this.size,
  });

  /// The device file, a plain path — Android storage documents
  /// (`content://`) cannot be deleted through SAF here and stay local.
  final String localPath;
  final String driveFileId;
  final String fileName;

  /// The history row the Drive origin is claimed for, when the track is a
  /// download; local-library scans have none.
  final String? historyId;
  final int size;
}

/// What a planned clear would do.
class DriveCleanupPlan {
  const DriveCleanupPlan({
    required this.targets,
    required this.contentCopies,
    required this.missingCloud,
  });

  /// Local files safe to delete once their Drive copy is verified.
  final List<DriveCleanupTarget> targets;

  /// Uploads whose device copy is an Android storage document; their file
  /// cannot be deleted from here, so the clear skips them.
  final int contentCopies;

  /// Mappings whose local file is already gone — no space to free.
  final int missingCloud;

  int get totalBytes => targets.fold(0, (sum, t) => sum + t.size);
}

/// How a clear ended.
class DriveCleanupResult {
  const DriveCleanupResult({
    required this.deleted,
    required this.freedBytes,
    required this.keptNoCloud,
    required this.failed,
    required this.contentCopies,
  });

  /// Files actually removed from the device.
  final int deleted;
  final int freedBytes;

  /// Files kept because their Drive copy could not be verified (offline,
  /// trashed, deleted on Drive).
  final int keptNoCloud;
  final int failed;

  /// Android storage documents skipped as undeletable from here.
  final int contentCopies;

  bool get changed => deleted > 0 || failed > 0;
}

/// Frees device space by deleting local copies that Google Drive holds:
/// every `cloud_tracks` mapping whose local file exists, whose Drive file
/// still answers, and whose copy is deletable, loses its local file; its
/// history row keeps the Drive origin, so the track streams from the cloud
/// exactly as it did for network downloads.
class DrivePhoneCleanup {
  const DrivePhoneCleanup();

  /// Gathers the candidates. Drive file existence is checked later, per
  /// file, at clear time — the plan only needs the sizes for the dialog.
  Future<DriveCleanupPlan> plan() async {
    final rows = await HistoryDatabase.instance.cloudTracks();
    final targets = <DriveCleanupTarget>[];
    var contentCopies = 0;
    var missingCloud = 0;
    for (final row in rows) {
      final localPath = row['local_path'] as String? ?? '';
      if (localPath.isEmpty) continue;
      if (isContentUri(localPath)) {
        contentCopies++;
        continue;
      }
      final file = File(localPath);
      if (!await file.exists()) {
        missingCloud++;
        continue;
      }
      targets.add(
        DriveCleanupTarget(
          localPath: localPath,
          driveFileId: row['drive_file_id'] as String? ?? '',
          fileName: row['file_name'] as String? ?? p.basename(localPath),
          historyId: row['history_id'] as String?,
          size: (row['size'] as num?)?.toInt() ?? await file.length(),
        ),
      );
    }
    return DriveCleanupPlan(
      targets: targets,
      contentCopies: contentCopies,
      missingCloud: missingCloud,
    );
  }

  /// Verifies every target's Drive copy, then deletes the local file and
  /// its lyrics sidecar, claiming the Drive origin on the history row so
  /// playback continues from the cloud. A target whose Drive file does not
  /// answer keeps its local file.
  Future<DriveCleanupResult> clear(
    DriveCleanupPlan plan, {
    void Function(int done, int total)? onProgress,
  }) async {
    var deleted = 0, freedBytes = 0, keptNoCloud = 0, failed = 0;
    final total = plan.targets.length;
    for (var i = 0; i < total; i++) {
      final target = plan.targets[i];
      onProgress?.call(i, total);
      if (target.driveFileId.isEmpty) {
        keptNoCloud++;
        continue;
      }
      try {
        await DriveService.instance.fileMeta(target.driveFileId);
      } on DriveApiException catch (error) {
        _log.w(
          'Keeping ${target.localPath}: its Drive copy did not verify '
          '(${error.message})',
        );
        keptNoCloud++;
        continue;
      } catch (error) {
        _log.w('Keeping ${target.localPath}: $error');
        keptNoCloud++;
        continue;
      }
      try {
        final file = File(target.localPath);
        final bytes = target.size > 0 ? target.size : 0;
        await file.delete();
        await deleteFileQuietly(File(p.setExtension(target.localPath, '.lrc')));
        deleted++;
        freedBytes += bytes;
        await _claimOrigin(target);
      } catch (error) {
        _log.w('Could not delete ${target.localPath}: $error');
        failed++;
      }
    }
    onProgress?.call(total, total);
    return DriveCleanupResult(
      deleted: deleted,
      freedBytes: freedBytes,
      keptNoCloud: keptNoCloud,
      failed: failed,
      contentCopies: plan.contentCopies,
    );
  }

  /// The Drive source takes a row no other network origin owns, so the
  /// player streams the track from Drive once its local file is gone.
  Future<void> _claimOrigin(DriveCleanupTarget target) async {
    final historyId = target.historyId;
    if (historyId == null || historyId.isEmpty) return;
    try {
      final history = HistoryDatabase.instance;
      if (await history.getOriginFilePath(historyId) != null) return;
      await history.setCloudOrigin(
        historyId,
        NetworkStorageService.source(
          driveConnectionId,
          driveEntryPath(target.driveFileId, target.fileName),
        ),
      );
    } catch (error) {
      _log.w('Could not claim the Drive origin of $historyId: $error');
    }
  }
}
