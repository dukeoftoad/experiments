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
  final Map<String, ({DateTime at, int bytes})> _started = {};
  final Map<String, DateTime> _lastNotify = {};

  /// Interrupted transfers the journal holds, across restarts.
  int failedCount = 0;

  /// The journal's own reason for the latest failure.
  String? lastError;

  bool _disposed = false;

  /// The transfers in flight, by queue item id.
  Map<String, DriveStreamTransfer> get active => Map.unmodifiable(_active);

  void report(String id, String fileName, int sent, int total) {
    if (_disposed) return;
    final now = DateTime.now();
    _started.putIfAbsent(id, () => (at: now, bytes: sent));
    _active[id] = (fileName: fileName, sent: sent, total: total);
    final edge = sent <= 0 || (total > 0 && sent >= total);
    final last = _lastNotify[id];
    if (edge || last == null || now.difference(last).inMilliseconds >= 300) {
      _lastNotify[id] = now;
      notifyListeners();
    }
  }

  /// Average upload speed in bytes/sec for transfer [id], or null early on.
  double? speedFor(String id) {
    final transfer = _active[id];
    final start = _started[id];
    if (transfer == null || start == null) return null;
    final elapsedMs = DateTime.now().difference(start.at).inMilliseconds;
    final delta = transfer.sent - start.bytes;
    if (elapsedMs < 500 || delta <= 0) return null;
    return delta / (elapsedMs / 1000.0);
  }

  /// Estimated time remaining for transfer [id], or null when unknown.
  Duration? etaFor(String id) {
    final transfer = _active[id];
    final speed = speedFor(id);
    if (transfer == null || speed == null || speed <= 0 || transfer.total <= 0) {
      return null;
    }
    final remaining = transfer.total - transfer.sent;
    if (remaining <= 0) return Duration.zero;
    return Duration(seconds: (remaining / speed).round());
  }

  void end(String id) {
    if (_disposed) return;
    _started.remove(id);
    _lastNotify.remove(id);
    if (_active.remove(id) != null) {
      notifyListeners();
    }
  }

  void fail(String id, Object error) {
    if (_disposed) return;
    _started.remove(id);
    _lastNotify.remove(id);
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
