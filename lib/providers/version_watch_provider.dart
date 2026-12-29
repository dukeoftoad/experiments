import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/constants/app_info.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/notification_service.dart';
import 'package:mornye/services/outside/outside_bridge.dart';
import 'package:mornye/services/update_checker.dart';
import 'package:mornye/services/version_memory.dart';
import 'package:mornye/utils/desktop_platform.dart';

/// Tells of a new version by a notice: Android looks once a day by itself,
/// a computer while the app is open. The app's own prompt at the start is
/// separate.
final versionWatchProvider = Provider<VersionWatch>((ref) {
  final watch = VersionWatch(ref);
  ref.onDispose(watch._stop);
  return watch;
});

class VersionWatch {
  VersionWatch(this._ref);

  static const _pause = Duration(hours: 6);

  final Ref _ref;
  Timer? _timer;

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Background update notifications are disabled; always stop the watch.
  void refresh() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(OutsideBridge.checkVersions(null));
      return;
    }
    if (!isDesktopPlatform) return;
    _stop();
  }

  @visibleForTesting
  Future<void> look({UpdateChecker? checker}) async {
    final settings = _ref.read(settingsProvider);
    final update = await (checker ?? UpdateChecker()).checkForUpdate(
      channel: settings.updateChannel,
    );
    if (update == null) return;
    final version = update.version;
    if (await VersionMemory.told(version) ||
        await VersionMemory.skipped(version)) {
      return;
    }
    await VersionMemory.tell(version);
    await NotificationService().showNewVersion(
      version: version,
      changes: releaseHighlights(update.changelog),
    );
  }
}
