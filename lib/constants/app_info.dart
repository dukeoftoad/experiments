import 'package:flutter/foundation.dart';

class AppInfo {
  static const String version = '5.6.5-beta.1';
  static const String buildNumber = '190';

  static const String gitCommit = String.fromEnvironment('GIT_COMMIT');
  static String get shortGitCommit =>
      gitCommit.length > 8 ? gitCommit.substring(0, 8) : gitCommit;

  /// The version shown to people; debug builds stay internal.
  static String get displayVersion => versionLabel();

  @visibleForTesting
  static String versionLabel({bool debug = kDebugMode}) =>
      debug ? 'Internal' : version;

  static const String appName = 'Mornye';
  static const String license = 'LGPL-3.0-only';
  static const String copyright = '© 2026 Zarz Eleutherius';

  static const String mobileAuthor = 'zarzet';

  /// Original upstream repository used by existing installs before the fork
  /// began publishing its own Android releases.
  static const String upstreamGithubRepo = 'mornyeapp/Mornye';

  /// Source and Android release repository for this fork.
  static const String githubRepo = 'dukeoftoad/experiments';
  static const String githubUrl = 'https://github.com/$githubRepo';

  /// Desktop packages are still published in upstream's desktop repository.
  static const String desktopGithubRepo = 'mornyeapp/Mornye-Desktop';
  // The server keeps the endpoint name from before the rename.
  static const String remoteConfigApiUrl =
      'https://api.zarz.moe/v1/spotiflac-mobile/config';

  static const String kofiUrl = 'https://ko-fi.com/zarzet';
  static const String githubSponsorsUrl = 'https://github.com/sponsors/zarzet/';
}
