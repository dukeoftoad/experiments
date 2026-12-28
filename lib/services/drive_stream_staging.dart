import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/services/drive_stream_upload_journal.dart';
import 'package:mornye/services/download_stream_service.dart';
import 'package:mornye/services/history_database.dart';
import 'package:mornye/services/network_storage_service.dart';

/// The published result of a direct-streaming transfer: the history row's
/// `network://drive/<fileId>~<fileName>` source and the Drive file itself.
typedef DriveStreamPublishResult = ({String source, DriveFileMeta meta});

/// Durable, per-queue-item handoff for Direct Google Drive streaming —
/// the Drive sibling of [NetworkDownloadStaging]. The native download
/// publishes its finalized output into an app-private staging directory
/// (never user-visible storage), the streaming uploader moves the bytes
/// into a Drive resumable session, and the staged file is deleted the
/// moment Drive confirms the final chunk: the device keeps no local
/// audio, the history row points at the Drive source, playback streams
/// from the cloud.
///
/// A failed or interrupted transfer retains the staged audio and its
/// journal entry across restarts, so Retry — or the queue restoring its
/// own item after a process death — resumes from Drive's confirmed
/// offset instead of downloading the song again.
class DriveStreamStaging {
  DriveStreamStaging({
    DriveStreamUploadJournal? journal,
    DownloadStreamService? streams,
    Future<Directory> Function()? directory,
  }) : _journal = journal ?? DriveStreamUploadJournal.instance,
       _streams = streams ?? const DownloadStreamService(),
       _directory = directory ?? getApplicationSupportDirectory;

  static final instance = DriveStreamStaging();

  final DriveStreamUploadJournal _journal;
  final DownloadStreamService _streams;
  final Future<Directory> Function() _directory;

  Future<Directory> workDirectory(String id) =>
      driveStreamWorkDirectory(id, directory: _directory);

  Future<Map<String, dynamic>?> read(String id) async {
    final dir = await workDirectory(id);
    final journal = File('${dir.path}/ready.json');
    if (!await journal.exists()) return null;
    final data = Map<String, dynamic>.from(
      jsonDecode(await journal.readAsString()) as Map,
    );
    final local = data['localPath'] as String;
    if (!p.isWithin(dir.path, local) || !await File(local).exists()) {
      throw StateError(
        'Prepared Drive streaming download is missing. Remove it from '
        'the queue and download again.',
      );
    }
    return data;
  }

  /// Keep the first finalized output across upload retries. The journal
  /// entry — not this file — carries the resume state; provider URLs and
  /// authorization never enter it.
  Future<void> prepareCompletion({
    required String id,
    required String localPath,
    required String quality,
    required Map<String, dynamic> track,
    required bool externalLrcWritten,
    required Map<String, dynamic> result,
  }) async {
    if (await read(id) != null) return;
    await save(id, {
      'localPath': localPath,
      'quality': quality,
      'track': track,
      'externalLrcWritten': externalLrcWritten,
      'result': {
        for (final key in const [
          'service',
          'quality',
          'actual_bit_depth',
          'actual_sample_rate',
          'bitrate',
          'actual_bitrate',
          'audio_codec',
          'format',
          'genre',
          'label',
          'copyright',
          'title',
          'artist',
          'album',
          'release_date',
          'track_number',
          'disc_number',
          'total_tracks',
          'total_discs',
          'isrc',
          'composer',
          'explicit',
        ])
          if (result[key] != null) key: result[key],
      },
    });
  }

  Future<void> save(String id, Map<String, dynamic> data) async {
    final dir = await workDirectory(id);
    final original = data['localPath'] as String;
    if (!p.isWithin(dir.path, original)) {
      // A post-processing extension may return its own temporary output.
      final owned = p.join(dir.path, p.basename(original));
      await File(original).copy(owned);
      data = {...data, 'localPath': owned};
    }
    final temp = File('${dir.path}/ready.json.tmp');
    await temp.writeAsString(jsonEncode(data), flush: true);
    await temp.rename('${dir.path}/ready.json');
  }

  /// Streams the staged audio into Drive and returns the history source
  /// with the Drive file. [checkpoint] throws to cancel (pause, dismiss);
  /// [progress] reports Drive-confirmed bytes; [onTransfer] feeds the
  /// Cloud Storage page's live transfer rows.
  Future<DriveStreamPublishResult> publish(
    String id, {
    required void Function() checkpoint,
    required void Function(int, int) progress,
    void Function(String id, String fileName, int sent, int total)? onTransfer,
  }) async {
    final data = await read(id);
    if (data == null) throw StateError('Drive streaming download is not ready');
    final localPath = data['localPath'] as String;
    final file = File(localPath);
    final fileName = p.basename(localPath);
    final track = Map<String, dynamic>.from(data['track'] as Map);
    final service = (data['result'] as Map)['service'] as String? ?? '';

    checkpoint();
    onTransfer?.call(id, fileName, 0, 0);
    final outcome = await DriveService.instance.uploadStream(
      journal: _journal,
      itemId: id,
      openSource: (resumeOffset) => _streams.sourceForFile(
        file,
        fileName: fileName,
        startOffset: resumeOffset,
      ),
      fileName: fileName,
      stagedPath: localPath,
      historyId: id,
      trackId: track['id'] as String? ?? '',
      service: service,
      checkpoint: checkpoint,
      onProgress: (sent, total) {
        progress(sent, total);
        onTransfer?.call(id, fileName, sent, total);
      },
    );

    final driveSource = NetworkStorageService.source(
      driveConnectionId,
      driveEntryPath(
        outcome.meta.id,
        outcome.meta.name.isEmpty ? fileName : outcome.meta.name,
      ),
    );
    await HistoryDatabase.instance.upsertCloudTrack(
      localPath: driveSource,
      historyId: id,
      driveFileId: outcome.meta.id,
      fileName: outcome.meta.name.isEmpty ? fileName : outcome.meta.name,
      size: outcome.meta.size,
    );
    return (source: driveSource, meta: outcome.meta);
  }

  /// The staged transfer's work directory, gone: completed uploads, user
  /// dismissals, cancelled downloads.
  Future<void> discard(String id) async {
    final dir = await workDirectory(id);
    if (await dir.exists()) await dir.delete(recursive: true);
    await _journal.remove(id);
  }
}
