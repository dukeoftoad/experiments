import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_stream_upload.dart';
import 'package:mornye/services/drive_stream_upload_journal.dart';
import 'package:mornye/services/download_stream_service.dart';
import 'package:mornye/services/network_storage_service.dart';
import 'package:mornye/services/secure_storage_options.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveService');

/// The `network://` connection id Google Drive registers, so cloud tracks
/// play through the same loopback proxy as SMB, WebDAV and Subsonic sources.
const String driveConnectionId = 'drive';

/// The Drive folder Mornye uploads into, at the account's Drive root; the
/// folder browser itself starts at the account root so the user's own music
/// is reachable.
const String driveFolderName = 'Mornye';

/// A Drive folder saved in Settings so the user can keep both old and new
/// upload folders accessible and switch between them without deleting any
/// files on Drive.
class DriveSavedFolder {
  const DriveSavedFolder({
    required this.id,
    required this.name,
    required this.path,
  });

  final String id;
  final String name;
  final String path;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'path': path};

  static DriveSavedFolder? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] is String ? (raw['id'] as String).trim() : '';
    if (id.isEmpty) return null;
    final name = raw['name'] is String && (raw['name'] as String).trim().isNotEmpty
        ? (raw['name'] as String).trim()
        : driveFolderName;
    final path = raw['path'] is String && (raw['path'] as String).trim().isNotEmpty
        ? (raw['path'] as String).trim()
        : name;
    return DriveSavedFolder(id: id, name: name, path: path);
  }
}

/// Google Drive as Mornye Cloud Storage: sign-in, token refresh, the upload
/// target folder and the `network://drive/...` connection the player, the
/// browse UI and the playback cache resolve through.
///
/// The account never leaves this service: the OAuth session sits in the
/// platform secure store, the loopback proxy carries the Bearer token, and
/// queue items keep only opaque `network://drive/<fileId>~<fileName>`
/// sources. Follows the scrobbling services' lifecycle (Last.fm,
/// ListenBrainz): a [ChangeNotifier] the settings page watches.
class DriveService extends ChangeNotifier {
  DriveService._();

  static final DriveService instance = DriveService._();

  static const _sessionKey = 'drive_session_v1';
  static const _settingsKey = 'drive_settings_v1';
  static const _secretKey = 'drive_client_secret_v1';
  static const _storage = FlutterSecureStorage(
    aOptions: secureStorageAndroidOptions,
    mOptions: secureStorageMacOsOptions,
  );

  DriveApi? _api;
  DriveTokens? _session;
  DriveAccount? _account;
  Future<void>? _initializing;
  Future<DriveTokens>? _refreshing;
  bool _busy = false;
  String? _problem;
  String? _folderId;
  String _folderName = driveFolderName;
  String _folderPath = driveFolderName;
  final List<DriveSavedFolder> _savedFolders = <DriveSavedFolder>[];

  /// Whether [_folderId] was confirmed live on Drive this session. Resets
  /// on sign-out and on any 404, so a folder deleted on Drive re-finds or
  /// recreates itself instead of failing every upload with Drive's
  /// "File not found" 404 forever.
  bool _folderVerified = false;
  bool _autoPush = false;
  bool _directStreaming = false;
  String? _clientId;
  String? _clientSecret;
  bool _settingsLoaded = false;

  /// Whether [signIn] or [refreshQuota] is running, for the settings UI.
  bool get busy => _busy;

  /// The last sign-in or storage failure, shown until the next attempt.
  String? get problem => _problem;

  bool get connected => _session != null;

  /// The signed-in account's e-mail address, or null.
  String? get accountEmail => _account?.email;

  /// Drive storage numbers of the signed-in account.
  DriveAccount? get account => _account;

  /// Whether finished downloads upload to Drive automatically. Off until
  /// the user opts in, so nothing leaves the device unasked.
  bool get autoPushToDrive => _autoPush;

  /// Whether new downloads stream their bytes straight into Drive
  /// (Direct Google Drive streaming): the transfer uploads through a
  /// resumable session, no local audio file is kept, and the track plays
  /// from the cloud. Needs a connected account; when Drive is signed
  /// out, downloads fall back to the device's own storage.
  bool get directStreamingDownloads => _directStreaming;

  /// The folder uploads land in; null until the connection is verified.
  String? get folderId => _folderId;

  /// Display name of the active upload folder (defaults to `Mornye`).
  String get folderName => _folderName;

  /// Human-readable path of the active upload folder (e.g. `Music / Mornye`).
  String get folderPath => _folderPath;

  /// All saved Drive folders (active + previously used), so users can switch
  /// between old and new folders while existing cloud tracks keep streaming.
  List<DriveSavedFolder> get savedFolders => List.unmodifiable(_savedFolders);

  /// True when the active folder differs from the default root `Mornye` name.
  bool get hasCustomFolder =>
      _folderPath.trim().isNotEmpty && _folderPath.trim() != driveFolderName;

  /// The OAuth client ID in use: the user's Settings entry, else the
  /// `DRIVE_CLIENT_ID` build define.
  String get effectiveClientId => _clientId?.trim() ?? '';

  /// The OAuth client secret in use: the user's Settings entry, else the
  /// `DRIVE_CLIENT_SECRET` build define. Google's token endpoint requires
  /// it together with the client ID, so the pair is set up side by side.
  String get effectiveClientSecret => _clientSecret?.trim() ?? '';

  String get _apiClientId => effectiveClientId.isNotEmpty
      ? effectiveClientId
      : DriveApi.defaultDriveClientId;

  String get _apiClientSecret => effectiveClientSecret.isNotEmpty
      ? effectiveClientSecret
      : DriveApi.defaultDriveClientSecret;

  bool get clientIdConfigured => _apiClientId.trim().isNotEmpty;

  /// The API client for the client ID and secret in use.
  DriveApi get _driveApi {
    final wantedId = _apiClientId;
    final wantedSecret = _apiClientSecret;
    final existing = _api;
    if (existing != null &&
        existing.clientId == wantedId &&
        existing.clientSecret == wantedSecret) {
      return existing;
    }
    existing?.close();
    return _api = DriveApi(clientId: wantedId, clientSecret: wantedSecret);
  }

  /// Reads the session and switches, once, from the secure store. Safe to
  /// call from every entry point (upload queue, settings, network browse).
  Future<void> initialize() => _initializing ??= _initialize().whenComplete(() {
    _initializing = null;
  });

  Future<void> _initialize() async {
    if (_settingsLoaded) return;
    _settingsLoaded = true;
    await _readSettings();
    try {
      final raw = await _storage.read(key: _sessionKey);
      if (raw != null && raw.trim().isNotEmpty) {
        _session = DriveTokens.fromJson(_jsonDecodeMap(raw));
      }
      final secret = await _storage.read(key: _secretKey);
      if (secret != null && secret.trim().isNotEmpty) {
        _clientSecret = secret.trim();
      }
    } catch (error) {
      _log.w('Could not restore the Drive session: $error');
      _session = null;
    }
    if (_session != null) {
      _installTokenHook();
      // Publish the restored folder id before browser screens can reuse the
      // cached connection list.
      await _registerConnection();
      unawaited(_learnScopeQuietly());
      unawaited(refreshQuota());
    }
    notifyListeners();
  }

  /// Refreshes once to learn the granted scopes of a session restored from
  /// storage by a build that did not persist them, then applies the browsing
  /// scope hint. Google answers the granted scope with every token; the
  /// learned value is persisted by the refresh, so this runs at most once
  /// per restored session.
  Future<void> _learnScopeQuietly() async {
    final session = _session;
    if (session == null || session.scope != null) {
      _checkBrowseScope();
      return;
    }
    try {
      await _refreshSession(session);
    } catch (_) {
      // Network trouble now; a later refresh reports the scopes.
    }
    _checkBrowseScope();
  }

  /// Runs the loopback sign-in. Declining the consent page is not an error:
  /// the state simply stays disconnected.
  Future<void> connect() async {
    await initialize();
    if (_busy || connected) return;
    if (_apiClientId.trim().isEmpty) {
      _problem = 'Add your Google OAuth client ID first';
      notifyListeners();
      return;
    }
    if (_apiClientSecret.trim().isEmpty) {
      _problem =
          'Add the Google OAuth Client Secret that goes with the '
          'client ID — Google requires both (see the setup guide)';
      notifyListeners();
      return;
    }
    _busy = true;
    _problem = null;
    notifyListeners();
    try {
      final tokens = await _driveApi.signIn(openBrowser: _openBrowser);
      if (tokens == null) {
        _problem = null;
        return;
      }
      _session = tokens;
      await _persistSession();
      _installTokenHook();
      await _registerConnection();
      // Verify inline, so the state the Connect card settles on is the
      // truth. A 403 here — the Drive API is off in the OAuth client's
      // Google Cloud project, a permission gap — keeps the session and
      // says what to do, instead of silently signing out an account the
      // user has just consented.
      await refreshQuota();
      await _verifyFolderQuietly();
      _checkBrowseScope();
    } on DriveApiException catch (error) {
      _session = null;
      _problem = error.message;
    } catch (error) {
      _session = null;
      // Never swallow the cause again: a bare "sign-in failed" hid the
      // actual error (timeouts, sockets, casts) from the very people who
      // could act on it.
      _problem = 'Google Drive sign-in failed — $_oneLine(error)';
      _log.w('Drive sign-in failed: $error');
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Signs out. The Drive files and the local cloud-track mappings stay, so
  /// signing in again brings the cloud library straight back.
  Future<void> disconnect() async {
    _session = null;
    _account = null;
    _problem = null;
    _refreshing = null;
    // The stored folder id stays: reconnecting verifies it and keeps the
    // same folder. Only the per-session health mark resets.
    _folderVerified = false;
    try {
      await _storage.delete(key: _sessionKey);
    } catch (_) {}
    NetworkStorageService.instance.driveAccessToken = null;
    NetworkStorageService.instance.driveCanBrowse = null;
    NetworkStorageService.instance.driveSavedFolders = null;
    try {
      await NetworkStorageService.instance.remove(driveConnectionId);
    } catch (error) {
      _log.w('Could not remove the Drive connection: $error');
    }
    notifyListeners();
  }

  /// Turns Auto-push after download on or off.
  Future<void> setAutoPushToDrive(bool value) async {
    if (_autoPush == value) return;
    _autoPush = value;
    await _saveSettings();
    notifyListeners();
  }

  /// Turns Direct Google Drive streaming on or off. Turning it on turns
  /// Auto-push off: with every new download landing in Drive already,
  /// there is nothing left to push afterwards, and two switches racing
  /// the same file would only confuse the queue.
  Future<void> setDirectStreamingDownloads(bool value) async {
    if (_directStreaming == value) return;
    _directStreaming = value;
    if (value && _autoPush) {
      _autoPush = false;
    }
    await _saveSettings();
    notifyListeners();
  }

  /// Sets the user's OAuth client ID (a Google Cloud "Desktop app" client).
  Future<void> setClientId(String value) async {
    final trimmed = value.trim();
    if (_clientId == trimmed) return;
    _clientId = trimmed;
    _problem = null;
    await _saveSettings();
    notifyListeners();
  }

  /// Sets the client secret that goes with the OAuth client ID. It sits in
  /// the platform secure store — next to the session, not in the plain
  /// settings — and stays configured across sign-outs.
  Future<void> setClientSecret(String value) async {
    final trimmed = value.trim();
    if (_clientSecret == trimmed) return;
    _clientSecret = trimmed;
    _problem = null;
    await _persistSecret();
    notifyListeners();
  }

  /// Reloads the account and Drive storage numbers.
  ///
  /// Authorization failures split in two. A 401 means the access token is
  /// dead: one forced refresh is tried, and only Google rejecting the
  /// refresh itself ends the session. A 403 never does — the token is
  /// valid and consented, Google is denying the Drive side of it, the
  /// classic case being the Drive API never enabled in the OAuth client's
  /// Google Cloud project — so the user gets the actionable reason while
  /// the sign-in stays.
  Future<void> refreshQuota() async {
    if (_session == null) return;
    try {
      final token = await accessToken();
      _account = await _driveApi.account(token);
      _problem = null;
    } on DriveApiException catch (error) {
      final code = error.statusCode ?? 0;
      if (code == 401) {
        await _recoverAccountAfterUnauthorized(error);
      } else if (code == 403) {
        _problem = deniedProblem(error);
        _log.w('Drive denied the account read: ${error.message}');
      } else {
        _log.w('Could not read the Drive account: ${error.message}');
      }
    } catch (error) {
      _log.w('Could not read the Drive account: $error');
    }
    notifyListeners();
  }

  /// One forced refresh after the access token itself was rejected; a
  /// session only ends when Google refuses the refresh.
  Future<void> _recoverAccountAfterUnauthorized(DriveApiException first) async {
    try {
      final token = await forceAccessToken();
      _account = await _driveApi.account(token);
      _problem = null;
    } on DriveApiException catch (error) {
      if (!error.retryable) {
        // The refresh itself was refused: the grant was revoked or has
        // expired. Only a new consent goes on from here.
        await _handleAuthorizationFailure();
        return;
      }
      _log.w(
        'Could not read the Drive account: ${first.message} '
        '(${error.message})',
      );
    }
  }

  /// What to tell the user when Drive answers 403 to a valid session.
  /// Google's own message drives the diagnosis; the reason confirms it.
  static String deniedProblem(DriveApiException error) {
    final message = error.message.toLowerCase();
    final reason = (error.reason ?? '').toLowerCase();
    if (message.contains('has not been used in project') ||
        message.contains('it is disabled') ||
        reason.contains('notconfigured')) {
      return 'Signed in, but the Google Drive API is turned off for the '
          'Google Cloud project of this OAuth client. Google Cloud Console '
          '→ APIs & Services → Library → "Google Drive API" → Enable, then '
          'tap here to retry';
    }
    if (reason.contains('insufficient') ||
        message.contains('insufficient permissions')) {
      return 'Signed in, but the account did not grant Drive file access — '
          'Disconnect and Connect again, allowing the "See and download '
          'all the files in your Google Drive" permission';
    }
    return 'Signed in, but Drive declined: ${error.message}';
  }

  /// The browsing/scan/streaming scope gap hint. A session signed in by an
  /// earlier build carries only `drive.file`: uploads still work, but the
  /// folder browser and the Library see nothing of the account — the exact
  /// "connected but everything is empty" state. Google reports the granted
  /// scopes with every token; a null scope answer is treated as capable.
  void _checkBrowseScope() {
    final session = _session;
    if (session == null) return;
    if (!driveScopeCanBrowse(session.scope)) {
      _problem =
          'Drive uploads work, but browsing and streaming need the wider '
          'access this build asks for — Disconnect and Connect again to '
          'grant "See and download all the files in your Google Drive"';
      notifyListeners();
    }
  }

  /// A currently valid access token, refreshing first when the stored one
  /// is about to expire. Concurrent callers share one refresh.
  Future<String> accessToken() async {
    final session = _session;
    if (session == null) {
      throw const DriveApiException('Google Drive is not connected');
    }
    if (!session.expiresWithin(const Duration(minutes: 1))) {
      return session.accessToken;
    }
    final pending = _refreshing ??= _refreshSession(session);
    try {
      return (await pending).accessToken;
    } finally {
      if (identical(_refreshing, pending)) _refreshing = null;
    }
  }

  /// Drops the cached access token and forces a refresh, for a 401 answer.
  Future<String> forceAccessToken() async {
    final session = _session;
    if (session == null) {
      throw const DriveApiException('Google Drive is not connected');
    }
    final pending = _refreshing ??= _refreshSession(session);
    try {
      return (await pending).accessToken;
    } finally {
      if (identical(_refreshing, pending)) _refreshing = null;
    }
  }

  /// Ensures the "Mornye" folder exists at the Drive root and returns its
  /// id, creating it once. The id travels on the network connection, so
  /// browsing needs no Drive call.
  ///
  /// The stored id is never trusted blindly: a folder deleted on Drive —
  /// or one saved under a previous account — used to stay in settings
  /// forever, and every upload then died on Drive's `File not found: fileId`
  /// while "Retry" kept repeating it. The id is verified once per session
  /// (and again after any 404) through [DriveApi.folderIsAlive]; a dead id
  /// is dropped and re-found by name, else the folder is created fresh.
  Future<String> ensureFolder() async {
    final token = await accessToken();
    final stored = _folderId;
    if (stored != null && stored.isNotEmpty && _folderVerified) {
      return stored;
    }
    if (stored != null && stored.isNotEmpty) {
      DriveFolderMeta? meta;
      try {
        meta = await _driveApi.folderMeta(token, stored);
      } on DriveApiException {
        // Unverifiable right now (offline, 403): keep the stored id —
        // dropping it on an inconclusive answer could orphan a good
        // folder. The upload attempt itself reports the real failure.
        rethrow;
      }
      if (meta != null) {
        _folderVerified = true;
        var changed = false;
        if (meta.name.isNotEmpty && meta.name != _folderName) {
          _folderName = meta.name;
          final parts = _folderPath.split(' / ');
          parts[parts.length - 1] = meta.name;
          _folderPath = parts.join(' / ');
          changed = true;
        }
        changed = _upsertSavedFolder(stored, _folderName, _folderPath) || changed;
        if (changed) {
          await _saveSettings();
          notifyListeners();
        }
        return stored;
      }
      _log.w(
        'The stored Drive folder id no longer resolves on Drive — '
        're-finding or recreating it',
      );
      await _invalidateFolder();
    }
    final targetName = _folderName.trim().isNotEmpty
        ? _folderName.trim()
        : driveFolderName;
    final existing = await _driveApi.findFolder(token, targetName);
    if (existing != null && existing.isNotEmpty) {
      _folderId = existing;
      _folderName = targetName;
      if (_folderPath.trim().isEmpty) _folderPath = targetName;
      _folderVerified = true;
      _upsertSavedFolder(existing, _folderName, _folderPath);
      await _saveSettings();
      await _registerConnection();
      notifyListeners();
      return existing;
    }
    final created = await _driveApi.createFolder(token, targetName);
    _folderId = created;
    _folderName = targetName;
    _folderPath = targetName;
    _folderVerified = true;
    _upsertSavedFolder(created, _folderName, _folderPath);
    await _saveSettings();
    await _registerConnection();
    notifyListeners();
    return created;
  }

  /// Lists subfolders inside [parentId] (or Drive root when omitted) for the
  /// Cloud Storage folder picker.
  Future<List<DriveFolderMeta>> listFolders({String? parentId}) async {
    final token = await accessToken();
    return _driveApi.listFolders(token, parentId: parentId);
  }

  /// Creates a Mornye-managed folder (under [parentId] or Drive root), makes
  /// it the active upload folder, and preserves the previous folder inside
  /// [savedFolders].
  Future<DriveFolderMeta> createAndSelectFolder(
    String name, {
    String? parentId,
    String? parentPath,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const DriveApiException('Folder name cannot be empty');
    }
    final token = await accessToken();
    final id = await _driveApi.createFolder(token, trimmed, parentId: parentId);
    final meta = DriveFolderMeta(id: id, name: trimmed, createdByMornye: true);
    final base = parentPath?.trim() ?? '';
    final path = base.isEmpty ? trimmed : '$base / $trimmed';
    await selectFolder(meta, displayPath: path);
    return meta;
  }

  /// Makes an existing folder the active upload folder while keeping any
  /// previously used folders in [savedFolders].
  Future<void> selectFolder(
    DriveFolderMeta folder, {
    required String displayPath,
  }) async {
    final trimmedPath = displayPath.trim().isNotEmpty
        ? displayPath.trim()
        : folder.name;
    // Keep the previously active folder saved so users can browse/switch back.
    final prevId = _folderId;
    if (prevId != null && prevId.isNotEmpty && prevId != folder.id) {
      _upsertSavedFolder(prevId, _folderName, _folderPath);
    }
    _folderId = folder.id;
    _folderName = folder.name;
    _folderPath = trimmedPath;
    _folderVerified = true;
    _upsertSavedFolder(folder.id, folder.name, trimmedPath);
    await _saveSettings();
    await _registerConnection();
    notifyListeners();
  }

  /// Removes a folder from the local saved-folders list (never deletes files
  /// from Drive). If the removed folder was active, falls back to another
  /// saved folder or the default root `Mornye` folder.
  Future<void> removeSavedFolder(String folderId) async {
    final before = _savedFolders.length;
    _savedFolders.removeWhere((f) => f.id == folderId);
    if (_savedFolders.length == before) return;
    if (_folderId == folderId) {
      if (_savedFolders.isNotEmpty) {
        final next = _savedFolders.first;
        _folderId = next.id;
        _folderName = next.name;
        _folderPath = next.path;
        _folderVerified = false;
      } else {
        _folderId = null;
        _folderName = driveFolderName;
        _folderPath = driveFolderName;
        _folderVerified = false;
      }
      await _registerConnection();
    }
    await _saveSettings();
    notifyListeners();
  }

  /// Switches new uploads back to the default root `Mornye` folder while
  /// keeping any previously selected folders in [savedFolders].
  Future<void> resetToDefaultFolder() async {
    final prevId = _folderId;
    if (prevId != null && prevId.isNotEmpty) {
      _upsertSavedFolder(prevId, _folderName, _folderPath);
    }
    _folderId = null;
    _folderName = driveFolderName;
    _folderPath = driveFolderName;
    _folderVerified = false;
    await _saveSettings();
    await ensureFolder();
    notifyListeners();
  }

  /// Adds or updates [id] in [_savedFolders]; returns true if the list changed.
  bool _upsertSavedFolder(String id, String name, String path) {
    final existingIndex = _savedFolders.indexWhere((f) => f.id == id);
    final entry = DriveSavedFolder(id: id, name: name, path: path);
    if (existingIndex >= 0) {
      final prev = _savedFolders[existingIndex];
      if (prev.name == entry.name && prev.path == entry.path) return false;
      _savedFolders[existingIndex] = entry;
      return true;
    }
    _savedFolders.add(entry);
    return true;
  }

  /// Forgets the stored folder id: gone from settings and from the
  /// network connection, so the next [ensureFolder] re-finds or recreates
  /// it and browsing follows.
  Future<void> _invalidateFolder() async {
    _folderId = null;
    _folderVerified = false;
    await _saveSettings();
    await _registerConnection();
  }

  /// The number of files in the Mornye folder, straight from Drive — the
  /// Cloud Storage page's folder line. Only a failed listing throws: an
  /// empty folder and an unanswered one must stay distinguishable, or a
  /// network hiccup would read as the folder losing its tracks.
  Future<int> folderTrackCount() async {
    final folderId = await ensureFolder();
    final token = await accessToken();
    return _driveApi.countChildren(token, folderId);
  }

  /// The Drive file [fileId], with a fresh-enough token: the check "clear
  /// my phone" makes before deleting a local copy its cloud twin must
  /// replace. A dead session throws; the caller keeps the local file.
  Future<DriveFileMeta> fileMeta(String fileId) async {
    final token = await accessToken();
    return _driveApi.fileMeta(token, fileId);
  }

  /// Uploads [file] into the Mornye folder as [name], reconciling retries:
  /// a same-named file of the same size in the folder is the finished
  /// upload, and a same-named file of a different size receives a numbered
  /// suffix, as network uploads do, instead of being replaced.
  ///
  /// A 404 restarts the upload once on a freshly resolved folder: the
  /// target can be deleted on Drive between the health check and the
  /// byte stream, and one self-healing round beats a failed journal row
  /// that only a manual retry would clear.
  Future<DriveFileMeta> uploadFile(
    File file, {
    required String name,
    void Function(int sent, int total)? onProgress,
  }) async {
    try {
      return await _uploadFileInto(file, name: name, onProgress: onProgress);
    } on DriveApiException catch (error) {
      if ((error.statusCode ?? 0) != 404) rethrow;
      _log.w(
        'Drive upload hit a missing target (${error.message}) — '
        'resolving the folder again and retrying once',
      );
      await _invalidateFolder();
      return await _uploadFileInto(file, name: name, onProgress: onProgress);
    }
  }

  Future<DriveFileMeta> _uploadFileInto(
    File file, {
    required String name,
    void Function(int sent, int total)? onProgress,
  }) async {
    final folderId = await ensureFolder();
    final size = await file.length();
    var target = name;
    for (var attempt = 2; attempt < 100; attempt++) {
      final token = await accessToken();
      final existing = await _driveApi.findFileInFolder(
        token,
        folderId: folderId,
        name: target,
      );
      if (existing == null) {
        return _driveApi.uploadFile(
          token,
          name: target,
          folderId: folderId,
          file: file,
          onProgress: onProgress,
        );
      }
      if (size > 0 && existing.size == size) {
        // The interrupted upload finished on the server already.
        _log.i('Drive upload of "$name" reconciled with an existing file');
        return existing;
      }
      target = _suffixed(name, attempt);
    }
    throw const DriveApiException('Could not find a free file name on Drive');
  }

  /// Streams a download's bytes straight into a Drive resumable upload
  /// session — the direct-streaming upload. The transfer is journal-backed
  /// through [journal] and [itemId]: an interruption continues from the
  /// session's own confirmed offset on the next attempt, and the
  /// same-name/same-size reconciliation makes retries idempotent.
  ///
  /// A 404 restarts the transfer once on a freshly resolved folder, the
  /// same self-healing round [uploadFile] uses.
  Future<DriveStreamUploadOutcome> uploadStream({
    required DriveStreamUploadJournal journal,
    required String itemId,
    required DownloadStreamSource Function(int resumeOffset) openSource,
    required String fileName,
    required String stagedPath,
    String? mimeType,
    String? historyId,
    String trackId = '',
    String service = '',
    void Function(int sent, int total)? onProgress,
    void Function()? checkpoint,
  }) async {
    Future<DriveStreamUploadOutcome> run() async {
      final folderId = await ensureFolder();
      final uploader = DriveStreamUploader(
        api: _driveApi,
        tokenProvider: ({bool force = false}) =>
            force ? forceAccessToken() : accessToken(),
        folderId: folderId,
        journal: journal,
      );
      return uploader.upload(
        itemId: itemId,
        openSource: openSource,
        fileName: fileName,
        stagedPath: stagedPath,
        mimeType: mimeType,
        historyId: historyId,
        trackId: trackId,
        service: service,
        onProgress: onProgress,
        checkpoint: checkpoint,
      );
    }

    try {
      return await run();
    } on DriveApiException catch (error) {
      if ((error.statusCode ?? 0) != 404) rethrow;
      _log.w(
        'Drive stream upload hit a missing target (${error.message}) — '
        'resolving the folder again and retrying once',
      );
      await _invalidateFolder();
      return await run();
    }
  }

  // ---------------------------------------------------------------- helpers

  /// [ensureFolder] without letting its failure land as an unhandled async
  /// error: a 403 turns into the same actionable problem the account read
  /// reports, everything else is logged.
  Future<void> _verifyFolderQuietly() async {
    try {
      await ensureFolder();
    } on DriveApiException catch (error) {
      if ((error.statusCode ?? 0) == 403) {
        _problem = deniedProblem(error);
      } else {
        _log.w('Could not prepare the Drive folder: ${error.message}');
      }
    } catch (error) {
      _log.w('Could not prepare the Drive folder: $error');
    }
  }

  Future<DriveTokens> _refreshSession(DriveTokens session) async {
    try {
      final refreshed = await _driveApi.refresh(session);
      _session = refreshed;
      await _persistSession();
      if (driveScopeCanBrowse(refreshed.scope)) {
        // A widening grant clears the reconnect hint on its own.
        if (_problem != null && _problem!.contains('Disconnect and Connect')) {
          _problem = null;
          notifyListeners();
        }
      }
      return refreshed;
    } on DriveApiException catch (error) {
      if (!error.retryable && _session == session) {
        // A revoked or expired grant: sign in again is the only way on.
        await _handleAuthorizationFailure();
      }
      rethrow;
    }
  }

  Future<void> _handleAuthorizationFailure() async {
    await disconnect();
    _problem = 'Google Drive is signed out — connect it again';
    notifyListeners();
  }

  void _installTokenHook() {
    // The loopback proxy adds this Bearer token to every Drive media and
    // listing request; no other layer ever sees it. The force flag serves
    // the network layer's one 401 retry with a freshly refreshed token, and
    // the browse-scope flag tells listings when the session predates the
    // broadened read grant — they then fail with a reconnect message
    // instead of a silently empty Drive.
    NetworkStorageService.instance.driveAccessToken = ({bool force = false}) =>
        force ? forceAccessToken() : accessToken();
    NetworkStorageService.instance.driveCanBrowse = () =>
        driveScopeCanBrowse(_session?.scope);
    NetworkStorageService.instance.driveSavedFolders = () => [
      for (final folder in _savedFolders) (id: folder.id, name: folder.name),
    ];
  }

  Future<void> _registerConnection() async {
    final session = _session;
    if (session == null) return;
    try {
      await NetworkStorageService.instance.save(
        NetworkConnection(
          id: driveConnectionId,
          name: 'Google Drive',
          protocol: NetworkProtocol.googleDrive,
          // A syntactically valid https root; Drive URLs are built from the
          // file ids in the path, never from this address.
          address: 'https://www.googleapis.com/',
          driveFolderId: _folderId,
        ),
      );
    } catch (error) {
      _log.w('Could not register the Drive connection: $error');
    }
  }

  static Future<bool> _openBrowser(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  Future<void> _persistSession() async {
    final session = _session;
    try {
      if (session == null) {
        await _storage.delete(key: _sessionKey);
      } else {
        await _storage.write(
          key: _sessionKey,
          value: jsonEncode(session.toJson()),
        );
      }
    } catch (error) {
      _log.w('Could not persist the Drive session: $error');
    }
  }

  Future<void> _persistSecret() async {
    try {
      final secret = _clientSecret;
      if (secret == null || secret.isEmpty) {
        await _storage.delete(key: _secretKey);
      } else {
        await _storage.write(key: _secretKey, value: secret);
      }
    } catch (error) {
      _log.w('Could not persist the Drive client secret: $error');
    }
  }

  Future<void> _readSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_settingsKey);
      if (raw == null || raw.isEmpty) return;
      final json = _jsonDecodeMap(raw);
      _clientId = _stringOf(json['clientId']);
      _autoPush = json['autoPush'] == true;
      _directStreaming = json['directStreaming'] == true;
      _folderId = _stringOf(json['folderId']);
      _folderName = _stringOf(json['folderName']) ?? driveFolderName;
      _folderPath = _stringOf(json['folderPath']) ?? _folderName;
      _savedFolders.clear();
      final rawSaved = json['savedFolders'];
      if (rawSaved is List) {
        for (final entry in rawSaved) {
          final parsed = DriveSavedFolder.fromJson(entry);
          if (parsed != null && !_savedFolders.any((f) => f.id == parsed.id)) {
            _savedFolders.add(parsed);
          }
        }
      }
      if (_folderId != null && _folderId!.isNotEmpty) {
        _upsertSavedFolder(_folderId!, _folderName, _folderPath);
      }
    } catch (error) {
      _log.w('Could not read the Drive settings: $error');
    }
  }

  Future<void> _saveSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _settingsKey,
        jsonEncode({
          if (_clientId != null && _clientId!.isNotEmpty) 'clientId': _clientId,
          'autoPush': _autoPush,
          'directStreaming': _directStreaming,
          if (_folderId != null && _folderId!.isNotEmpty) 'folderId': _folderId,
          'folderName': _folderName,
          'folderPath': _folderPath,
          if (_savedFolders.isNotEmpty)
            'savedFolders': [for (final f in _savedFolders) f.toJson()],
        }),
      );
    } catch (error) {
      _log.w('Could not save the Drive settings: $error');
    }
  }

  static String _suffixed(String name, int attempt) {
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final extension = dot > 0 ? name.substring(dot) : '';
    return '$base ($attempt)$extension';
  }

  /// One readable line out of an unexpected error, for the Settings page.
  static String _oneLine(Object error) {
    final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length <= 160 ? text : '${text.substring(0, 157)}…';
  }

  static String? _stringOf(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  static Map<String, dynamic> _jsonDecodeMap(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw const FormatException('Not a JSON object');
  }
}
