import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/l10n/supported_locales.dart';
import 'package:mornye/models/unified_library_item.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/providers/drive_upload_provider.dart';
import 'package:mornye/providers/local_library_provider.dart';
import 'package:mornye/providers/network_offline_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/batch_work.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/services/link/features/link_save_offline.dart';
import 'package:mornye/services/network_library_upload.dart';
import 'package:mornye/services/network_storage_service.dart';

/// Emits when the Google Drive session appears or goes — not on every
/// upload-progress tick — so upload destination lists rebuild only when
/// Drive actually starts or stops being a destination. The controller's
/// onListen replays the current state, so a list built after the session
/// was restored from storage still learns Drive is connected.
final driveConnectionEventsProvider = StreamProvider<bool>((ref) {
  bool? last;
  late final StreamController<bool> controller;
  void listener() {
    final connected = DriveService.instance.connected;
    if (last != null && connected == last) return;
    last = connected;
    controller.add(connected);
  }

  controller = StreamController<bool>.broadcast(
    onListen: () {
      // Whatever the state is right now, say it once.
      last = null;
      listener();
    },
  );
  DriveService.instance.addListener(listener);
  ref.onDispose(() {
    DriveService.instance.removeListener(listener);
    unawaited(controller.close());
  });
  return controller.stream;
});

/// The saved connections that accept uploads, plus Google Drive when its
/// session lives — uploads land in the account's Mornye folder through the
/// journal-backed Drive queue. Invalidate it after a connection is added,
/// edited or removed, and when the Drive session changes.
final networkUploadConnectionsProvider =
    FutureProvider<List<NetworkConnection>>((ref) async {
      // Rebuild on Drive connect/disconnect, but never make NAS/WebDAV
      // availability wait for the optional Google Drive secure-store restore.
      ref.watch(driveConnectionEventsProvider);
      // Restore Drive in parallel. The listener above publishes its state
      // when initialization completes and the provider recomputes then.
      unawaited(
        DriveService.instance.initialize().catchError((Object _) {}),
      );
      final storage = ref.watch(networkOfflineStorageProvider);
      final connections = <NetworkConnection>[];
      for (final connection in await storage.connections()) {
        if (connection.id == driveConnectionId) {
          if (DriveService.instance.connected) connections.add(connection);
          continue;
        }
        if (connection.writable && storage.virtualFor(connection.id) == null) {
          connections.add(connection);
        }
      }
      return connections;
    });

/// The `network://drive/` destination marker: uploads go to the account's
/// Mornye folder, wherever the songs were picked.
final driveUploadFolder = NetworkStorageService.source(driveConnectionId, '');

/// Whether [folder] sends the upload to Google Drive.
bool isDriveUploadFolder(String folder) {
  final uri = Uri.tryParse(folder);
  return uri != null &&
      uri.scheme == 'network' &&
      uri.host == driveConnectionId;
}

final networkUploadProvider =
    NotifierProvider<NetworkUploadNotifier, NetworkUploadStatus?>(
      NetworkUploadNotifier.new,
    );

/// The upload that runs, or the last one until the next starts or
/// [NetworkUploadNotifier.clear] drops it, so its progress and result stay
/// reachable after the progress sheet closes.
class NetworkUploadStatus {
  const NetworkUploadStatus(this.progress, {this.result, this.error});

  final LinkOfflineProgress progress;

  /// How the run ended; null while it runs or when it failed as a whole.
  final NetworkUploadResult? result;

  /// Why the run failed as a whole, such as [NetworkUploadReadOnly].
  final Object? error;

  bool get running => result == null && error == null;
}

/// One upload at a time, shared by both themes and every Library entry
/// point, like Save offline. Leaving a screen keeps it running.
class NetworkUploadNotifier extends Notifier<NetworkUploadStatus?> {
  LinkOfflineCancel? _cancel;

  @override
  NetworkUploadStatus? build() {
    ref.onDispose(() => _cancel?.cancel());
    return null;
  }

  void cancel() => _cancel?.cancel();

  /// Drops the result of the last upload; a running one stays.
  void clear() {
    if (_cancel == null) state = null;
  }

  Future<NetworkUploadResult?> upload(
    List<UnifiedLibraryItem> items,
    String folder,
  ) async {
    if (_cancel != null) return null;
    final uploadable = networkUploadItems(items);
    if (uploadable.isEmpty) return null;
    final cancel = LinkOfflineCancel();
    _cancel = cancel;
    final storage = ref.read(networkOfflineStorageProvider);
    final settings = ref.read(settingsProvider);
    final queue = ref.read(downloadQueueProvider.notifier);
    final l10n = appLocalizationsFor(settings.locale);
    final work = BatchWork(
      l10n: l10n,
      total: uploadable.length,
      title: l10n.networkUploading,
      single: true,
      onCancel: cancel.cancel,
    );
    state = NetworkUploadStatus(
      LinkOfflineProgress(done: 0, total: uploadable.length, title: ''),
    );
    var lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
    Future<NetworkUploadResult> transfer() async {
      if (isDriveUploadFolder(folder)) {
        return await _uploadToDrive(
          uploadable,
          cancel,
          onProgress: (progress) {
            final now = DateTime.now();
            final shown = state?.progress;
            if (ref.mounted &&
                (shown?.title != progress.title ||
                    shown?.done != progress.done ||
                    now.difference(lastProgressAt).inMilliseconds >= 120)) {
              lastProgressAt = now;
              state = NetworkUploadStatus(progress);
              work.update(
                current: progress.done + 1,
                detail: progress.title,
                fraction: progress.fraction,
              );
            }
          },
        );
      }
      // The folders downloads get on this device, from the songs' tags.
      final songs = await networkUploadSongs(
        uploadable,
        folderFor: (item) => queue.libraryFolderFor(item, settings),
      );
      final result =
          await NetworkLibraryUploader(
            connections: storage.connections,
            prepare: storage.prepareNewUpload,
            publish: storage.publishUpload,
          ).upload(
            songs,
            folder: folder,
            cancel: cancel,
            onProgress: (progress) {
              final now = DateTime.now();
              final shown = state?.progress;
              if (ref.mounted &&
                  (shown?.title != progress.title ||
                      shown?.done != progress.done ||
                      now.difference(lastProgressAt).inMilliseconds >= 120)) {
                lastProgressAt = now;
                state = NetworkUploadStatus(progress);
                work.update(
                  current: progress.done + 1,
                  detail: progress.title,
                  fraction: progress.fraction,
                );
              }
            },
          );
      if (ref.mounted) {
        state = NetworkUploadStatus(
          LinkOfflineProgress(
            done: result.saved + result.skipped + result.failed,
            total: songs.length,
            title: '',
          ),
          result: result,
        );
        if (result.uploaded.isNotEmpty) _rescan(result.uploaded);
      }
      if (result.cancelled) work.markStopped();
      work.failed = result.failed == songs.length;
      work.summary = l10n.networkUploadResult(
        result.saved,
        result.skipped,
        result.failed,
      );
      return result;
    }

    try {
      return await work.run(transfer);
    } on Object catch (error) {
      if (ref.mounted) {
        state = NetworkUploadStatus(
          state?.progress ??
              LinkOfflineProgress(done: 0, total: uploadable.length, title: ''),
          error: error,
        );
      }
      rethrow;
    } finally {
      _cancel = null;
    }
  }

  /// Uploads to Google Drive through the journal-backed Drive queue: every
  /// file keeps its place across restarts and failures, the Cloud Storage
  /// page shows and retries it, and a finished push maps the track into the
  /// cloud library with its Drive origin. Progress follows the queue's own
  /// notifications — one file in flight at a time.
  Future<NetworkUploadResult> _uploadToDrive(
    List<UnifiedLibraryItem> uploadable,
    LinkOfflineCancel cancel, {
    required void Function(LinkOfflineProgress progress) onProgress,
  }) async {
    final drive = DriveService.instance;
    await drive.initialize();
    if (!drive.connected) {
      throw const DriveApiException('Google Drive is not connected');
    }
    final settings = ref.read(settingsProvider);
    final downloadQueue = ref.read(downloadQueueProvider.notifier);
    final songs = await networkUploadSongs(
      uploadable,
      folderFor: (item) => downloadQueue.libraryFolderFor(item, settings),
    );
    final queue = ref.read(driveUploadQueueProvider);
    final accepted = await queue.enqueueBatch([
      for (final song in songs)
        (
          localPath: song.path,
          historyId: song.historyId,
          fileName: song.fileName,
        ),
    ]);
    // Paths the queue did not take on were uploaded before: they count as
    // already there, like the SMB flow's name-taken skips.
    var skipped = songs.length - accepted.length;
    var saved = 0;
    var failed = 0;
    var cancelled = false;
    if (accepted.isEmpty) {
      final result = NetworkUploadResult(
        saved: saved,
        skipped: skipped,
        failed: failed,
        cancelled: false,
      );
      onProgress(
        LinkOfflineProgress(done: songs.length, total: songs.length, title: ''),
      );
      return result;
    }
    final remaining = accepted.toSet();
    final total = songs.length;
    final completer = Completer<NetworkUploadResult>();
    void listener() {
      // One event per queue change; each path finishes exactly once, and
      // removing it from [remaining] makes later events for it no-ops.
      if (queue.lastFinishedPath case final path? when remaining.remove(path)) {
        saved++;
      }
      if (queue.lastFailedPath case final path? when remaining.remove(path)) {
        failed++;
      }
      if (completer.isCompleted) {
        queue.removeListener(listener);
        return;
      }
      if (cancel.cancelled && !cancelled) {
        cancelled = true;
        unawaited(queue.cancelBatch(remaining));
        // The upload in flight still completes; its event empties what is
        // left. Nothing running means nothing is left to wait for.
        if (queue.current == null) remaining.clear();
      }
      onProgress(
        LinkOfflineProgress(
          done: saved + skipped + failed,
          total: total,
          title: queue.current?.fileName ?? '',
          received: queue.currentProgress?.sent ?? 0,
          size: queue.currentProgress?.total,
        ),
      );
      if (remaining.isEmpty) {
        queue.removeListener(listener);
        completer.complete(
          NetworkUploadResult(
            saved: saved,
            skipped: skipped,
            failed: failed,
            cancelled: cancelled,
          ),
        );
      }
    }

    queue.addListener(listener);
    // Drive state changes during the run keep the queue going on its own;
    // this listener only follows the batch's paths to their end.
    return completer.future;
  }

  /// Network Library folders that received files scan again, so the new
  /// songs appear there; browsing the connection lists them directly.
  void _rescan(List<String> uploaded) {
    final library = ref.read(localLibraryProvider.notifier);
    final ids = networkUploadSourcesToRescan(
      ref.read(localLibraryProvider).sources,
      uploaded,
    );
    if (ids.isEmpty) return;
    unawaited(() async {
      try {
        for (final id in ids) {
          if (!ref.mounted) return;
          await library.startSourceScan(
            id,
            notify: false,
            waitForCurrentScan: true,
          );
        }
      } catch (_) {
        // The next scan of that folder finds the files.
      }
    }());
  }
}
