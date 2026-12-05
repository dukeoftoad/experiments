import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:mornye/services/drive_stream_upload_journal.dart';

/// The live state of Direct Google Drive streaming transfers, for the
/// Cloud Storage page: which items are streaming into Drive right now,
/// how many bytes Drive has confirmed, and the interrupted transfers the
/// journal still holds. The download queue reports into it while an item
/// uploads; nothing here drives the transfer itself — the queue does.
final driveStreamTransfersProvider = Provider<DriveStreamTransfers>(
  DriveStreamTransfers.new,
);

/// One live direct-streaming transfer.
typedef DriveStreamTransfer = ({String fileName, int sent, int total});

class DriveStreamTransfers extends ChangeNotifier {
  DriveStreamTransfers(this._ref) {
    _ref.onDispose(dispose);
    unawaited(refreshFromJournal());
  }

  final Ref _ref;

  final Map<String, DriveStreamTransfer> _active = {};

  /// Interrupted transfers the journal holds, across restarts.
  int failedCount = 0;

  /// The journal's own reason for the latest failure.
  String? lastError;

  bool _disposed = false;

  /// The transfers in flight, by queue item id.
  Map<String, DriveStreamTransfer> get active => Map.unmodifiable(_active);

  void report(String id, String fileName, int sent, int total) {
    if (_disposed) return;
    _active[id] = (fileName: fileName, sent: sent, total: total);
    notifyListeners();
  }

  void end(String id) {
    if (_disposed) return;
    if (_active.remove(id) != null) {
      notifyListeners();
    }
  }

  void fail(String id, Object error) {
    if (_disposed) return;
    _active.remove(id);
    failedCount += 1;
    lastError = error.toString();
    notifyListeners();
  }

  /// Re-reads the journal's failures — the restart truth for the Cloud
  /// Storage page's interrupted-transfers rows.
  Future<void> refreshFromJournal() async {
    if (_disposed) return;
    try {
      final failed = await DriveStreamUploadJournal.instance.failedEntries();
      failedCount = failed.length;
      lastError = failed.isEmpty ? null : failed.last.lastError ?? lastError;
      notifyListeners();
    } catch (_) {
      // The journal is best-effort state for one page.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
