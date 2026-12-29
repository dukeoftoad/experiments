import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:mornye/services/drive_stream_upload_journal.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveStreamRecovery');

/// Answers "what happened to the direct-streaming transfers when the app
/// died": the durable answer is the journal, plus the staging
/// directories themselves.
///
/// The queue is the primary recovery engine — its persisted items
/// short-circuit into [DriveStreamStaging] and resume from Drive's
/// confirmed offset. What the queue cannot see is the debris: journal
/// records whose staged file is gone (a failed transfer that can never
/// resume — it says so, on the Cloud Storage page), and orphaned staging
/// directories no journal record and no queue item claims.
class DriveStreamRecovery {
  DriveStreamRecovery({
    DriveStreamUploadJournal? journal,
    Future<Directory> Function()? directory,
  }) : _journal = journal ?? DriveStreamUploadJournal.instance,
       _directory = directory ?? getApplicationSupportDirectory;

  static final instance = DriveStreamRecovery();

  final DriveStreamUploadJournal _journal;
  final Future<Directory> Function() _directory;

  /// Best-effort and quiet, like every startup pass: a failure here only
  /// leaves stale rows for the next run.
  Future<void> recover() async {
    try {
      await _markGoneStaging();
      await _sweepOrphans();
    } catch (error) {
      _log.w('Drive stream recovery failed: $error');
    }
  }

  /// Pending records whose staged file vanished become failures with
  /// their own reason — an unanswered "uploading" forever would read as
  /// an active transfer that never moves.
  Future<void> _markGoneStaging() async {
    for (final entry in await _journal.pendingEntries()) {
      final staged = File(entry.stagedPath);
      if (entry.stagedPath.isNotEmpty && !await staged.exists()) {
        await _journal.update(
          entry.id,
          status: 'failed',
          lastError: 'The staged transfer file is gone from the device',
        );
        _log.i('Drive stream ${entry.id}: staged file is gone');
      }
    }
  }

  /// Staging directories with neither a journal record with bytes, nor a
  /// ready.json the queue could still pick up: debris of hard kills
  /// before the journal write, cleared so the app's private storage does
  /// not collect interrupted downloads.
  Future<void> _sweepOrphans() async {
    final root = Directory(p.join((await _directory()).path, 'drive_stream'));
    if (!await root.exists()) return;
    final pending = await _journal.pendingEntries();
    final claimed = {
      for (final entry in pending)
        if (entry.stagedPath.isNotEmpty) entry.stagedPath,
    };
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final ready = File(p.join(entity.path, 'ready.json'));
      final inside = claimed.any(
        (path) => p.isWithin(entity.path, path) || path.startsWith(entity.path),
      );
      if (inside || await ready.exists()) continue;
      try {
        await entity.delete(recursive: true);
        _log.i('Swept orphaned Drive stream staging: ${entity.path}');
      } catch (error) {
        _log.w('Could not sweep ${entity.path}: $error');
      }
    }
  }
}
