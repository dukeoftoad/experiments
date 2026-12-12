import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/secure_storage_options.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveFolderLibrary');

/// A folder the user explicitly approved in Google Picker.
class DriveFolderRoot {
  const DriveFolderRoot({required this.id, required this.name});

  final String id;
  final String name;

  Map<String, Object?> toJson() => {'id': id, 'name': name};

  factory DriveFolderRoot.fromJson(Map<String, dynamic> json) =>
      DriveFolderRoot(
        id: json['id'] as String,
        name: json['name'] as String,
      );
}

/// An audio item discovered below a Picker-approved folder root.
class DriveFolderTrack {
  const DriveFolderTrack({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.folderPath,
    this.size,
    this.modifiedTime,
    required this.rootId,
  });

  final String id;
  final String name;
  final String mimeType;
  final String folderPath;
  final int? size;
  final DateTime? modifiedTime;
  final String rootId;
}

/// Phone-side catalogue for the LG webOS TV. Its OAuth session is stored in
/// Android Keystore-backed secure storage, separately from Cloud Storage.
/// Only the selected root IDs, display names and audio catalogue are exposed
/// to other parts of the app; Google tokens never belong in the TV protocol.
class DriveFolderLibraryService extends ChangeNotifier {
  DriveFolderLibraryService._();

  static final DriveFolderLibraryService instance =
      DriveFolderLibraryService._();

  static const _sessionKey = 'drive_tv_picker_session_v1';
  static const _configKey = 'drive_tv_picker_config_v1';
  static const _rootsPrefsKey = 'drive_tv_picker_roots_v1';
  static const _storage = FlutterSecureStorage(
    aOptions: secureStorageAndroidOptions,
    mOptions: secureStorageMacOsOptions,
  );

  static const _maxTracks = 100000;
  static const _maxEntries = 200000;
  static const _maxDepth = 48;
  static const _audioExtensions = <String>{
    'mp3', 'm4a', 'm4b', 'aac', 'flac', 'wav', 'wave', 'ogg', 'oga',
    'opus', 'weba', 'webm', 'wma', 'aif', 'aiff', 'alac', 'ape', 'wv',
    'amr', '3gp', 'mp4', 'mid', 'midi',
  };

  DriveApi? _api;
  DriveTokens? _tokens;
  String? _clientId;
  String? _clientSecret;
  List<DriveFolderRoot> _roots = const [];
  List<DriveFolderTrack> _tracks = const [];
  Future<void>? _initializing;
  Future<DriveTokens>? _refreshing;
  bool _initialized = false;
  bool _busy = false;
  String? _problem;
  String _scanStatus = 'Not scanned';

  bool get initialized => _initialized;
  bool get busy => _busy;
  bool get connected => _tokens != null && _roots.isNotEmpty;
  String? get problem => _problem;
  String get scanStatus => _scanStatus;
  List<DriveFolderRoot> get roots => List.unmodifiable(_roots);
  List<DriveFolderTrack> get tracks => List.unmodifiable(_tracks);
  int get trackCount => _tracks.length;

  Future<void> initialize() => _initializing ??= _initialize().whenComplete(() {
    _initializing = null;
  });

  Future<void> _initialize() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final rawConfig = await _storage.read(key: _configKey);
      if (rawConfig != null) {
        final config = _decodeMap(rawConfig);
        _clientId = config['clientId'] as String?;
        _clientSecret = config['clientSecret'] as String?;
      }
      final rawSession = await _storage.read(key: _sessionKey);
      if (rawSession != null) _tokens = DriveTokens.fromJson(_decodeMap(rawSession));
      final prefs = await SharedPreferences.getInstance();
      final rawRoots = prefs.getString(_rootsPrefsKey);
      if (rawRoots != null) {
        final decoded = jsonDecode(rawRoots);
        if (decoded is List) {
          _roots = decoded
              .whereType<Map>()
              .map((item) => DriveFolderRoot.fromJson(
                    Map<String, dynamic>.from(item),
                  ))
              .toList(growable: false);
        }
      }
      if (_tokens != null && _clientId?.isNotEmpty == true) {
        _api = DriveApi(
          clientId: _clientId,
          clientSecret: _clientSecret,
        );
      }
    } catch (error) {
      _problem = 'Could not restore the LG TV Drive library: $error';
      _log.w(_problem!);
    }
    notifyListeners();
  }

  /// Starts Google's system-browser Picker flow and persists only the narrow
  /// drive.file grant and the folder IDs the user chose.
  Future<void> pickFolders({
    required String clientId,
    required String clientSecret,
  }) async {
    await initialize();
    if (_busy) return;
    final id = clientId.trim();
    if (id.isEmpty) {
      _problem = 'Set the Google OAuth Client ID in Cloud Storage first.';
      notifyListeners();
      return;
    }
    _busy = true;
    _problem = null;
    _scanStatus = 'Opening Google Drive folder picker…';
    notifyListeners();
    try {
      final api = _useApi(id, clientSecret.trim());
      final grant = await api.pickDriveFolders(openBrowser: _openBrowser);
      if (grant == null) {
        _scanStatus = 'Folder selection cancelled';
        return;
      }
      final roots = <DriveFolderRoot>[];
      for (final folderId in grant.pickedFileIds) {
        final meta = await api.fileMeta(grant.tokens.accessToken, folderId);
        if (meta.mimeType != 'application/vnd.google-apps.folder') {
          throw const DriveApiException(
            'Google returned a selected item that is not a folder. Please select music folders only.',
          );
        }
        roots.add(DriveFolderRoot(id: meta.id, name: meta.name));
      }
      if (roots.isEmpty) {
        throw const DriveApiException('No valid music folders were selected.');
      }
      _tokens = grant.tokens;
      _roots = roots;
      _tracks = const [];
      await _persistSession();
      await _persistConfig();
      await _persistRoots();
      _scanStatus = 'Folders approved · scanning music…';
      await _scanLibraryInternal();
    } catch (error) {
      _problem = _friendlyError(error);
      _scanStatus = 'Folder setup needs attention';
      _log.w('Could not configure the LG TV Drive library: $error');
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Rebuilds the local catalogue from the selected roots. It does not
  /// widen permission or search outside those folders.
  Future<void> rescan() async {
    await initialize();
    if (_busy || !connected) return;
    _busy = true;
    _problem = null;
    _scanStatus = 'Preparing folder scan…';
    notifyListeners();
    try {
      await _scanLibraryInternal();
    } catch (error) {
      _problem = _friendlyError(error);
      _scanStatus = 'Scan failed';
      _log.w('LG TV folder scan failed: $error');
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _scanLibraryInternal() async {
    final token = await _accessToken();
    final pending = <({DriveFolderRoot root, String folderId, String path, int depth})>[
      for (final root in _roots)
        (root: root, folderId: root.id, path: root.name, depth: 0),
    ];
    final visitedFolders = <String>{};
    final visitedFiles = <String>{};
    final found = <DriveFolderTrack>[];
    var visitedEntries = 0;

    while (pending.isNotEmpty) {
      final current = pending.removeLast();
      if (!visitedFolders.add(current.folderId)) continue;
      if (current.depth > _maxDepth) {
        throw DriveApiException(
          'The selected library contains a folder deeper than $_maxDepth levels. Move the music folder closer to its root and rescan.',
        );
      }
      String? pageToken;
      final seenPageTokens = <String>{};
      do {
        final page = await _apiOrThrow().listFolderChildren(
          token,
          parentId: current.folderId,
          pageToken: pageToken,
        );
        for (final item in page.files) {
          visitedEntries++;
          if (visitedEntries > _maxEntries) {
            throw const DriveApiException(
              'This library is larger than the current scan safety limit. Select a smaller set of folders.',
            );
          }
          if (item.mimeType == 'application/vnd.google-apps.folder') {
            pending.add((
              root: current.root,
              folderId: item.id,
              path: '${current.path}/${item.name}',
              depth: current.depth + 1,
            ));
          } else if (_isAudio(item) && visitedFiles.add(item.id)) {
            found.add(DriveFolderTrack(
              id: item.id,
              name: item.name,
              mimeType: item.mimeType,
              size: item.size,
              modifiedTime: item.modifiedTime,
              folderPath: current.path,
              rootId: current.root.id,
            ));
            if (found.length >= _maxTracks) {
              _tracks = List.unmodifiable(found);
              _scanStatus = 'Reached the $_maxTracks track safety limit';
              notifyListeners();
              return;
            }
          }
        }
        pageToken = page.nextPageToken;
        if (pageToken != null && !seenPageTokens.add(pageToken)) {
          throw const DriveApiException(
            'Google Drive returned a repeated page token. Retry the scan.',
          );
        }
        _scanStatus =
            'Scanned $visitedEntries Drive items · found ${found.length} tracks';
        notifyListeners();
      } while (pageToken != null && pageToken.isNotEmpty);
    }
    _tracks = List.unmodifiable(found);
    _scanStatus = 'Library ready · ${found.length} tracks in ${_roots.length} folders';
    notifyListeners();
  }

  static bool _isAudio(DriveFolderItem item) {
    if (item.mimeType.startsWith('audio/')) return true;
    final dot = item.name.lastIndexOf('.');
    if (dot < 0 || dot == item.name.length - 1) return false;
    return _audioExtensions.contains(item.name.substring(dot + 1).toLowerCase());
  }

  Future<String> _accessToken() async {
    final current = _tokens;
    if (current == null) {
      throw const DriveApiException('Connect Google Drive folders for the LG TV first.');
    }
    if (!current.expiresWithin(const Duration(minutes: 1))) {
      return current.accessToken;
    }
    final pending = _refreshing ??= _refreshSession(current);
    try {
      return (await pending).accessToken;
    } finally {
      if (identical(_refreshing, pending)) _refreshing = null;
    }
  }

  Future<DriveTokens> _refreshSession(DriveTokens previous) async {
    final refreshed = await _apiOrThrow().refresh(previous);
    _tokens = refreshed;
    await _persistSession();
    return refreshed;
  }

  DriveApi _useApi(String clientId, String clientSecret) {
    if (_api != null &&
        _clientId == clientId &&
        _clientSecret == clientSecret) {
      return _api!;
    }
    _api?.close();
    _clientId = clientId;
    _clientSecret = clientSecret;
    return _api = DriveApi(clientId: clientId, clientSecret: clientSecret);
  }

  DriveApi _apiOrThrow() {
    final api = _api;
    if (api == null) {
      throw const DriveApiException(
        'Google OAuth is not configured. Open Cloud Storage and save its Client ID and Secret.',
      );
    }
    return api;
  }

  Future<void> disconnect() async {
    _tokens = null;
    _roots = const [];
    _tracks = const [];
    _problem = null;
    _scanStatus = 'Disconnected';
    _refreshing = null;
    try {
      await _storage.delete(key: _sessionKey);
      await _storage.delete(key: _configKey);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_rootsPrefsKey);
    } catch (error) {
      _log.w('Could not clear the LG TV Drive library: $error');
    }
    notifyListeners();
  }

  Future<void> _persistSession() async {
    final tokens = _tokens;
    if (tokens == null) {
      await _storage.delete(key: _sessionKey);
    } else {
      await _storage.write(key: _sessionKey, value: jsonEncode(tokens.toJson()));
    }
  }

  Future<void> _persistConfig() async {
    await _storage.write(
      key: _configKey,
      value: jsonEncode({
        'clientId': _clientId,
        'clientSecret': _clientSecret,
      }),
    );
  }

  Future<void> _persistRoots() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _rootsPrefsKey,
      jsonEncode(_roots.map((root) => root.toJson()).toList()),
    );
  }

  static Future<bool> _openBrowser(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  static String _friendlyError(Object error) {
    if (error is DriveApiException) {
      if (error.statusCode == 403 || error.statusCode == 404) {
        return 'Google signed in, but could not read a selected folder or its contents. Re-select the music folder. Some Drive folder or shared-drive arrangements may require selecting the nested music folders separately. Details: ${error.message}';
      }
      return error.message;
    }
    return error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static Map<String, dynamic> _decodeMap(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw const FormatException('Expected an object');
  }
}
