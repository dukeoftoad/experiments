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

  final Ref _ref;
  Timer? _timer;

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Android checks use the fork's GitHub release API. The separate startup
  /// update popup remains disabled; Android's native notice is controlled by
  /// the same update and outside-look settings as upstream.
  void refresh() {
    final settings = _ref.read(settingsProvider);
    final on = settings.checkForUpdates && settings.outsideLook.versions;
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(
        OutsideBridge.checkVersions(
          !on
              ? null
              : {
                  'url': UpdateChecker.releasesUrl(AppInfo.githubRepo),
                  'channel': settings.updateChannel,
                  'installed': AppInfo.version,
                  ...NotificationService().versionCheckTexts(),
                },
        ),
      );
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
