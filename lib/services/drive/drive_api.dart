import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveApi');

/// The OAuth scopes Mornye requests, space-joined in the authorization URL.
///
/// `drive.readonly` reads and streams every file of the account, so the
/// folder browser, the Library scan and playback see the user's Drive, not
/// only what Mornye itself uploaded. `drive.file` still covers creating and
/// uploading into the "Mornye" folder. Read-only for the account, per-file
/// for the uploads: the least access each side needs.
const List<String> driveScopes = [
  'https://www.googleapis.com/auth/drive.readonly',
  'https://www.googleapis.com/auth/drive.file',
];

/// Whether the granted [scope] string (Google answers it space-joined in
/// every token response) covers reading the whole account. Sessions signed
/// in by builds before the broadened scope only list app-created files.
bool driveScopeCanBrowse(String? scope) =>
    scope == null || scope.contains('auth/drive.readonly');

/// A Google Drive or OAuth endpoint failure, with the HTTP status when the
/// server answered one and Google's machine-readable reason when it sent
/// one: `invalid_grant` from the token endpoint; `accessNotConfigured`,
/// `insufficientPermissions`, `PERMISSION_DENIED` … from Drive.
class DriveApiException implements Exception {
  const DriveApiException(
    this.message, {
    this.statusCode,
    this.retryable = false,
    this.reason,
  });

  final String message;
  final int? statusCode;

  /// Whether another attempt may succeed, such as a rate limit or a server
  /// error. Authorization failures are never retryable without the user.
  final bool retryable;

  /// Google's machine-readable cause, verbatim as Google sent it. The 401
  /// "dead token" and the 403 "API turned off in the project" both answer
  /// PERMISSION_DENIED statuses; only the reason — and the message — tell
  /// them apart, and only one of them means the session is lost.
  final String? reason;

  @override
  String toString() =>
      'Drive: $message${statusCode == null ? '' : ' (HTTP $statusCode)'}';
}

/// One OAuth session: a short-lived access token, the durable refresh token
/// and when the access token expires.
class DriveTokens {
  const DriveTokens({
    required this.accessToken,
    this.refreshToken,
    required this.expiresAt,
    this.scope,
  });

  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAt;

  /// The scopes Google granted, verbatim and space-joined; null when the
  /// token answer did not say. Drives the "reconnect to broaden access"
  /// hint for sessions granted before `drive.readonly` existed.
  final String? scope;

  bool expiresWithin(Duration margin) =>
      DateTime.now().isAfter(expiresAt.subtract(margin));

  Map<String, dynamic> toJson() => {
    'access_token': accessToken,
    if (refreshToken != null && refreshToken!.isNotEmpty)
      'refresh_token': refreshToken,
    'expires_at': expiresAt.millisecondsSinceEpoch,
    if (scope != null && scope!.isNotEmpty) 'scope': scope,
  };

  factory DriveTokens.fromJson(Map<String, dynamic> json) => DriveTokens(
    accessToken: json['access_token'] as String,
    refreshToken: json['refresh_token'] as String?,
    expiresAt: DateTime.fromMillisecondsSinceEpoch(
      (json['expires_at'] as num).toInt(),
    ),
    scope: json['scope'] as String?,
  );
}

/// The Google account behind a session and how much Drive storage it uses.
/// The narrow authorization result returned by the desktop/mobile Drive Picker.
/// This grant is deliberately separate from Mornye Cloud Storage's broader
/// account-wide session.
class DrivePickerGrant {
  const DrivePickerGrant({
    required this.tokens,
    required this.pickedFileIds,
  });

  final DriveTokens tokens;
  final List<String> pickedFileIds;
}

/// One direct child returned by Drive files.list.
class DriveFolderItem {
  const DriveFolderItem({
    required this.id,
    required this.name,
    required this.mimeType,
    this.size,
    this.modifiedTime,
    this.parents = const [],
  });

  final String id;
  final String name;
  final String mimeType;
  final int? size;
  final DateTime? modifiedTime;
  final List<String> parents;

  bool get isFolder => mimeType == 'application/vnd.google-apps.folder';
}

/// A paginated Drive folder listing.
class DriveFolderPage {
  const DriveFolderPage({required this.files, this.nextPageToken});

  final List<DriveFolderItem> files;
  final String? nextPageToken;
}

class DriveAccount {
  const DriveAccount({
    required this.email,
    this.displayName,
    this.storageUsed,
    this.storageLimit,
  });

  final String email;
  final String? displayName;

  /// Bytes used in Drive; null when the account did not report it.
  final int? storageUsed;

  /// Total bytes the account may store; null for unlimited plans.
  final int? storageLimit;
}

/// A file in the Drive "Mornye" folder.
class DriveFileMeta {
  const DriveFileMeta({
    required this.id,
    required this.name,
    this.size,
    this.mimeType,
  });

  final String id;
  final String name;

  /// Bytes; null when Drive did not report a size.
  final int? size;
  final String? mimeType;
}

/// One answered step of a chunked resumable session transfer: how many
/// bytes Drive itself has confirmed, and the finished file once Drive
/// answers 200/201.
class DriveSessionStep {
  const DriveSessionStep({required this.confirmed, this.meta});

  /// Bytes Drive reported holding (`Range: bytes=0-N` means N+1).
  final int confirmed;

  /// The finished file, present only when the step completed the upload.
  final DriveFileMeta? meta;

  bool get complete => meta != null;
}

/// The Google OAuth error codes worth naming, most frequent first. The
/// codes live in Google's `authError` blob and error pages verbatim.
const List<String> _authErrorCodes = [
  'invalid_client',
  'redirect_uri_mismatch',
  'invalid_request',
  'invalid_scope',
  'disabled_client',
];

/// Google Drive REST and OAuth for Mornye's Cloud Storage.
///
/// Pure transport: no Mornye service, storage or UI depends back on this
/// file, so [DriveService] owns sessions, tokens and retries. Sign-in runs
/// the loopback OAuth 2.0 flow with PKCE: a throwaway server on
/// 127.0.0.1 catches Google's redirect, so the same "Desktop app" OAuth
/// client works on Android, iOS, macOS, Windows and Linux alike.
class DriveApi {
  DriveApi({
    String? clientId,
    String? clientSecret,
    http.Client? client,
    DateTime Function()? now,
  }) : clientId = clientId ?? defaultDriveClientId,
       clientSecret = (clientSecret ?? defaultDriveClientSecret).trim(),
       _client = client ?? http.Client(),
       _now = now ?? DateTime.now;

  /// OAuth client ID of a Google Cloud "Desktop app" client, supplied by
  /// `--dart-define=DRIVE_CLIENT_ID=` or, more conveniently, by the user in
  /// Settings → Cloud Storage. A desktop client is chosen on purpose: Google
  /// allows loopback redirects (`http://127.0.0.1:<port>`) for it on every
  /// platform, where a mobile client would force per-platform setup.
  static const String defaultDriveClientId = String.fromEnvironment(
    'DRIVE_CLIENT_ID',
  );

  /// The client secret that goes with the client ID, supplied by
  /// `--dart-define=DRIVE_CLIENT_SECRET=` or by the user in Settings →
  /// Cloud Storage. Google's token endpoint demands it even for "Desktop
  /// app" clients — with and without PKCE — so the pair travels together.
  /// Google itself marks desktop client secrets as public, not confidential
  /// (the console shows it in the clear), so this is an identifier for the
  /// client, not a credential guarding the account.
  static const String defaultDriveClientSecret = String.fromEnvironment(
    'DRIVE_CLIENT_SECRET',
  );

  final String clientId;

  /// The matching secret, trimmed; empty when none is configured.
  final String clientSecret;

  final http.Client _client;
  final DateTime Function() _now;

  bool get configured => clientId.trim().isNotEmpty;

  static const _authorizeHost = 'accounts.google.com';
  static const _authorizePath = '/o/oauth2/v2/auth';
  static final _tokenEndpoint = Uri(
    scheme: 'https',
    host: 'oauth2.googleapis.com',
    path: '/token',
  );
  static const _consentTimeout = Duration(minutes: 5);
  static const _shortTimeout = Duration(seconds: 30);

  /// 308 Resume Incomplete — Drive's "got it, send more" answer, which
  /// dart:io's [HttpStatus] does not name.
  static const int _resumeIncomplete = 308;

  /// One chunk of a streaming upload gets far more room than a metadata
  /// call: an 8 MiB chunk on a struggling mobile connection legitimately
  /// takes minutes, and a chunk that times out only fails its own step —
  /// the session keeps its confirmed bytes and the retry continues.
  static const _chunkTimeout = Duration(minutes: 5);

  /// The token exchange gets more room than an ordinary API call: it runs
  /// right after the browser returns, when Android may just have resumed the
  /// process from a suspended, frozen state and the first socket needs a
  /// moment to come back to life.
  static const _exchangeTimeout = Duration(seconds: 45);

  /// Runs the loopback sign-in: opens [openBrowser] on Google's consent page
  /// and resolves once the browser redirects back to the loopback server.
  /// Returns the first tokens (including the refresh token), or null when
  /// the user declined the consent. Throws a [DriveApiException] otherwise.
  Future<DriveTokens?> signIn({
    required Future<bool> Function(Uri url) openBrowser,
  }) async {
    if (!configured) {
      throw const DriveApiException('No Google Drive client ID is set');
    }
    final verifier = _codeVerifier();
    final challenge = base64Url
        .encode(sha256.convert(ascii.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomHex();
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    try {
      final redirectUri = 'http://127.0.0.1:${server.port}';
      final authorization = Uri.https(_authorizeHost, _authorizePath, {
        'client_id': clientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': driveScopes.join(' '),
        // The refresh token only comes with offline access and an explicit
        // consent prompt, so always ask for both on sign-in.
        'access_type': 'offline',
        'prompt': 'consent',
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
      });
      if (await _preflightRejected(authorization) case final reason?) {
        throw DriveApiException(reason);
      }
      if (!await openBrowser(authorization)) {
        throw const DriveApiException('Could not open the Google sign-in page');
      }
      final answer = await _awaitCode(server, state);
      if (answer.error != null) {
        _log.i('Drive consent declined: ${answer.error}');
        return null;
      }
      final code = answer.code;
      if (code == null || code.isEmpty) {
        throw const DriveApiException(
          'Google did not return an authorization code',
        );
      }
      // Awaited so the finally — closing the throwaway loopback server —
      // runs at a well-defined point after the exchange; requests still
      // trickling in from the browser meanwhile get a harmless page.
      return await _exchangeCode(
        code: code,
        verifier: verifier,
        redirectUri: redirectUri,
      );
    } finally {
      unawaited(server.close());
    }
  }

  /// Opens the system browser and Google Picker to let the user select Drive
  /// folders for the LG TV library. This flow requests exactly drive.file;
  /// it must never be combined with Mornye Cloud Storage's drive.readonly
  /// permission. Google returns the selected IDs alongside the auth code.
  Future<DrivePickerGrant?> pickDriveFolders({
    required Future<bool> Function(Uri url) openBrowser,
  }) async {
    if (!configured) {
      throw const DriveApiException('No Google Drive client ID is set');
    }
    final verifier = _codeVerifier();
    final challenge = base64Url
        .encode(sha256.convert(ascii.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomHex();
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    try {
      final redirectUri = 'http://127.0.0.1:${server.port}';
      final authorization = Uri.https(_authorizeHost, _authorizePath, {
        'client_id': clientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': 'https://www.googleapis.com/auth/drive.file',
        'access_type': 'offline',
        'prompt': 'consent',
        'trigger_onepick': 'true',
        'allow_folder_selection': 'true',
        'allow_multiple': 'true',
        'mimetypes': 'application/vnd.google-apps.folder',
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
      });
      if (await _preflightRejected(authorization) case final reason?) {
        throw DriveApiException(reason);
      }
      if (!await openBrowser(authorization)) {
        throw const DriveApiException('Could not open Google Drive folder selection');
      }
      final answer = await _awaitPickerCode(server, state);
      if (answer.error != null) {
        _log.i('Drive folder selection cancelled: ${answer.error}');
        return null;
      }
      final code = answer.code;
      if (code == null || code.isEmpty) {
        throw const DriveApiException('Google did not return an authorization code');
      }
      if (answer.pickedFileIds.isEmpty) {
        throw const DriveApiException('No Drive folders were selected');
      }
      final tokens = await _exchangeCode(
        code: code,
        verifier: verifier,
        redirectUri: redirectUri,
      );
      final granted = tokens.scope;
      if (granted != null &&
          !granted.split(RegExp(r'\s+')).contains(
            'https://www.googleapis.com/auth/drive.file',
          )) {
        throw const DriveApiException(
          'Google did not grant the required Drive file permission. Retry folder selection and approve access.',
        );
      }
      return DrivePickerGrant(
        tokens: tokens,
        pickedFileIds: answer.pickedFileIds,
      );
    } finally {
      unawaited(server.close());
    }
  }

  /// Exchanges the refresh token for a fresh access token. The answer may
  /// omit `refresh_token`; the caller keeps the stored one.
  Future<DriveTokens> refresh(DriveTokens session) async {
    final refreshToken = session.refreshToken;
    if (refreshToken == null || refreshToken.isEmpty) {
      throw const DriveApiException(
        'Sign-in is required again',
        retryable: false,
      );
    }
    final response = await _postForm(_tokenEndpoint, {
      'client_id': clientId,
      if (clientSecret.isNotEmpty) 'client_secret': clientSecret,
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
    });
    final json = _jsonOf(response, 'Could not refresh the Google session');
    return _tokensOf(json, fallbackRefreshToken: refreshToken);
  }

  /// The account's e-mail address and Drive storage numbers.
  Future<DriveAccount> account(String accessToken) async {
    final response = await _get(
      accessToken,
      Uri.https('www.googleapis.com', '/drive/v3/about', {
        'fields': 'user(emailAddress,displayName),storageQuota(limit,usage)',
      }),
    );
    final json = _jsonOf(response, 'Could not read the Google account');
    final user = json['user'];
    final quota = json['storageQuota'];
    final userMap = user is Map ? user : const <String, dynamic>{};
    final quotaMap = quota is Map ? quota : const <String, dynamic>{};
    return DriveAccount(
      email: _stringOf(userMap['emailAddress']) ?? '',
      displayName: _stringOf(userMap['displayName']),
      storageUsed: _optionalBytes(quotaMap['usage']),
      storageLimit: _optionalBytes(quotaMap['limit']),
    );
  }

  /// Finds the folder [name] at the Drive root that this client created, or
  /// null. A folder Mornye created carries its `createdBy = mornye` marker,
  /// which `drive.file` scope sees and which survives the read-all grant; a
  /// folder matching by name alone (one made by an earlier build without the
  /// marker) is the fallback, so existing setups keep their upload folder.
  Future<String?> findFolder(String accessToken, String name) async {
    for (final marked in [true, false]) {
      final response = await _get(
        accessToken,
        Uri.https('www.googleapis.com', '/drive/v3/files', {
          'q':
              "name = '${_queryEscape(name)}' and "
              "mimeType = 'application/vnd.google-apps.folder' and "
              "trashed = false"
              '${marked ? " and appProperties has { key = 'createdBy' and value = 'mornye' }" : ''}',
          'fields': 'files(id, name)',
          'pageSize': '5',
        }),
      );
      final json = _jsonOf(response, 'Could not search Drive');
      final files = json['files'] as List? ?? const [];
      for (final raw in files) {
        if (raw is Map && raw['name'] == name) {
          return raw['id'] as String?;
        }
      }
    }
    return null;
  }

  /// Creates a folder at the Drive root and returns its id. Carries the
  /// `createdBy` marker `findFolder` looks for, so the folder stays
  /// identifiable once the broader read scope sees the whole account.
  Future<String> createFolder(String accessToken, String name) async {
    final response = await _postJson(
      accessToken,
      Uri.https('www.googleapis.com', '/drive/v3/files'),
      {
        'name': name,
        'mimeType': 'application/vnd.google-apps.folder',
        'appProperties': {'createdBy': 'mornye'},
      },
    );
    final json = _jsonOf(response, 'Could not create the Drive folder');
    final id = json['id'] as String?;
    if (id == null || id.isEmpty) {
      throw const DriveApiException('Drive did not answer a folder id');
    }
    return id;
  }

  /// The file [name] directly inside [folderId], or null. Used to reconcile
  /// an interrupted upload instead of duplicating the file.
  Future<DriveFileMeta?> findFileInFolder(
    String accessToken, {
    required String folderId,
    required String name,
  }) async {
    final response = await _get(
      accessToken,
      Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q':
            "'${_queryEscape(folderId)}' in parents and "
            "name = '${_queryEscape(name)}' and trashed = false",
        'fields': 'files(id, name, size, mimeType)',
        'pageSize': '5',
      }),
    );
    final json = _jsonOf(response, 'Could not search Drive');
    final files = json['files'] as List? ?? const [];
    for (final raw in files) {
      if (raw is Map && raw['name'] == name) {
        return DriveFileMeta(
          id: raw['id'] as String,
          name: name,
          size: _optionalBytes(raw['size']),
          mimeType: raw['mimeType'] as String?,
        );
      }
    }
    return null;
  }

  /// Lists one page of the direct children of a user-selected folder.
  /// The caller must constrain [parentId] to a folder returned by the Picker.
  Future<DriveFolderPage> listFolderChildren(
    String accessToken, {
    required String parentId,
    String? pageToken,
  }) async {
    final response = await _get(
      accessToken,
      Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q': "'${_queryEscape(parentId)}' in parents and trashed = false",
        'fields': 'nextPageToken,files(id,name,mimeType,size,modifiedTime,parents)',
        'pageSize': '1000',
        'orderBy': 'folder,name',
        'supportsAllDrives': 'true',
        'includeItemsFromAllDrives': 'true',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      }),
    );
    final json = _jsonOf(response, 'Could not list the selected Drive folder');
    final rawFiles = json['files'] as List? ?? const [];
    final files = <DriveFolderItem>[];
    for (final raw in rawFiles) {
      if (raw is! Map) continue;
      final id = raw['id'];
      if (id is! String || id.isEmpty) continue;
      final name = raw['name'] is String ? raw['name'] as String : 'Untitled';
      final mimeType = raw['mimeType'] is String
          ? raw['mimeType'] as String
          : 'application/octet-stream';
      final modified = raw['modifiedTime'];
      final parents = raw['parents'];
      files.add(DriveFolderItem(
        id: id,
        name: name,
        mimeType: mimeType,
        size: _optionalBytes(raw['size']),
        modifiedTime: modified is String ? DateTime.tryParse(modified) : null,
        parents: parents is List
            ? parents.whereType<String>().toList(growable: false)
            : const [],
      ));
    }
    return DriveFolderPage(
      files: files,
      nextPageToken: json['nextPageToken'] as String?,
    );
  }

  /// The Drive file [fileId], for verifying a cloud copy still exists
  /// before the device deletes its local one. Throws — including 404 for
  /// a trashed or deleted file — so the caller keeps the local copy.
  Future<DriveFileMeta> fileMeta(String accessToken, String fileId) async {
    final response = await _get(
      accessToken,
      Uri.https('www.googleapis.com', '/drive/v3/files/$fileId', {
        'fields': 'id, name, size, mimeType',
      }),
    );
    final json = _jsonOf(response, 'Could not read the Drive file');
    final id = json['id'] as String?;
    if (id == null || id.isEmpty) {
      throw const DriveApiException('Drive did not answer the file');
    }
    return DriveFileMeta(
      id: id,
      name: json['name'] as String? ?? '',
      size: _optionalBytes(json['size']),
      mimeType: json['mimeType'] as String?,
    );
  }

  /// Whether [folderId] still resolves to a live, non-trashed Drive
  /// folder. The upload path must not trust a stored folder id forever: a
  /// folder deleted on Drive (or left over from an earlier account) made
  /// every upload die with Drive's `File not found: fileId` 404. False only
  /// on a definitive 404; any other failure rethrows — network trouble is
  /// no verdict, and the caller retries later.
  Future<bool> folderIsAlive(String accessToken, String folderId) async {
    try {
      final response = await _get(
        accessToken,
        Uri.https('www.googleapis.com', '/drive/v3/files/$folderId', {
          'fields': 'id, mimeType, trashed',
        }),
      );
      final json = _jsonOf(response, 'Could not read the Drive folder');
      final trashed = json['trashed'];
      return json['mimeType'] == 'application/vnd.google-apps.folder' &&
          trashed != true;
    } on DriveApiException catch (error) {
      if ((error.statusCode ?? 0) == 404) return false;
      rethrow;
    }
  }

  /// Counts the non-folder, non-shortcut children of [folderId] — the
  /// truth behind the Cloud Storage page's folder line. Pagination keeps
  /// folders past Drive's 1000-file page honest; only a failed listing
  /// throws, so the page can tell "empty" from "unanswered".
  Future<int> countChildren(String accessToken, String folderId) async {
    var count = 0;
    String? pageToken;
    do {
      final response = await _get(
        accessToken,
        Uri.https('www.googleapis.com', '/drive/v3/files', {
          'q':
              "'${_queryEscape(folderId)}' in parents and trashed = false "
              "and mimeType != 'application/vnd.google-apps.folder' and "
              "mimeType != 'application/vnd.google-apps.shortcut'",
          'fields': 'nextPageToken, files(id)',
          'pageSize': '1000',
          if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
        }),
      );
      final json = _jsonOf(response, 'Could not count the Drive folder');
      final files = json['files'] as List? ?? const [];
      count += files.length;
      pageToken = json['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);
    return count;
  }

  /// Streams [file] into [folderId] as [name] through a resumable upload
  /// session, reporting bytes sent through [onProgress]. A single PUT of the
  /// whole file over dart:io's HttpClient — the transport the network
  /// uploads use — keeps this simple: retries start a new session, and
  /// reconciliation happens through [findFileInFolder] before the upload.
  Future<DriveFileMeta> uploadFile(
    String accessToken, {
    required String name,
    required String folderId,
    required File file,
    void Function(int sent, int total)? onProgress,
  }) async {
    final size = await file.length();
    final initiate = await _client
        .post(
          Uri.https('www.googleapis.com', '/upload/drive/v3/files', {
            'uploadType': 'resumable',
          }),
          headers: {
            'Authorization': 'Bearer $accessToken',
            'Content-Type': 'application/json; charset=utf-8',
          },
          body: jsonEncode({
            'name': name,
            'parents': [folderId],
          }),
        )
        .timeout(_shortTimeout);
    if (initiate.statusCode != HttpStatus.ok) {
      throw _errorOf(initiate, 'Could not start the Drive upload');
    }
    final sessionUri = initiate.headers['location'];
    if (sessionUri == null || sessionUri.isEmpty) {
      throw const DriveApiException('Drive did not answer an upload session');
    }

    final client = HttpClient()
      ..connectionTimeout = _shortTimeout
      ..autoUncompress = false;
    try {
      final request = await client.openUrl('PUT', Uri.parse(sessionUri));
      request.followRedirects = false;
      request.contentLength = size;
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      // A stalled upload must fail, not hang the push queue until the app
      // restarts: when no chunk has moved for two minutes the request is
      // aborted, the error reaches the upload queue's retry journal, and
      // the next attempt starts a fresh session.
      var lastChunk = _now();
      final watchdog = Timer.periodic(const Duration(seconds: 15), (_) {
        if (_now().difference(lastChunk) > const Duration(minutes: 2)) {
          request.abort();
        }
      });
      try {
        await request.addStream(
          _counting(file.openRead(), size, (sent, total) {
            lastChunk = _now();
            onProgress?.call(sent, total);
          }),
        );
      } catch (error) {
        request.abort();
        rethrow;
      } finally {
        watchdog.cancel();
      }
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok &&
          response.statusCode != HttpStatus.created) {
        throw _errorFromBody(
          body,
          response.statusCode,
          'The Drive upload failed',
        );
      }
      final json = _decodeJson(body, 'The Drive upload answer was invalid');
      final id = json['id'] as String?;
      if (id == null || id.isEmpty) {
        throw const DriveApiException('Drive did not answer a file id');
      }
      return DriveFileMeta(
        id: id,
        name: json['name'] as String? ?? name,
        size: _optionalBytes(json['size']) ?? size,
        mimeType: json['mimeType'] as String?,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Starts a resumable upload session for [name] inside [folderId] and
  /// returns the opaque session URI. The URI is a live credential: anyone
  /// holding it can append bytes to the upload, so callers journal it in
  /// the platform secure store, never in plain files.
  ///
  /// [contentLength] and [mimeType], when known, become the
  /// `X-Upload-Content-Length`/`X-Upload-Content-Type` hints Google uses
  /// to validate the transfer up front.
  Future<String> initiateResumableSession(
    String accessToken, {
    required String name,
    required String folderId,
    String mimeType = 'application/octet-stream',
    int? contentLength,
  }) async {
    final response = await _client
        .post(
          Uri.https('www.googleapis.com', '/upload/drive/v3/files', {
            'uploadType': 'resumable',
          }),
          headers: {
            'Authorization': 'Bearer $accessToken',
            'Content-Type': 'application/json; charset=utf-8',
            if (contentLength != null && contentLength > 0)
              'X-Upload-Content-Length': '$contentLength',
            'X-Upload-Content-Type': mimeType,
          },
          body: jsonEncode({
            'name': name,
            'parents': [folderId],
          }),
        )
        .timeout(_shortTimeout);
    if (response.statusCode != HttpStatus.ok) {
      throw _errorOf(response, 'Could not start the Drive upload');
    }
    final sessionUri = response.headers['location'];
    if (sessionUri == null || sessionUri.isEmpty) {
      throw const DriveApiException('Drive did not answer an upload session');
    }
    return sessionUri;
  }

  /// Sends [bytes] — one 256 KiB-multiple chunk except the last — to an
  /// open resumable session at [start], and reports what Drive confirmed.
  ///
  /// A per-chunk timeout bounds a stalled connection; errors keep
  /// Google's status: 401 answers a dead token, 404/410 an expired
  /// session, 5xx/429 a retryable failure.
  Future<DriveSessionStep> putSessionChunk(
    String accessToken, {
    required String sessionUri,
    required List<int> bytes,
    required int start,
    int? total,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = _shortTimeout
      ..autoUncompress = false;
    try {
      final request = await client.openUrl('PUT', Uri.parse(sessionUri));
      request.followRedirects = false;
      request.contentLength = bytes.length;
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      request.headers.set(
        'content-range',
        _contentRange(start, start + bytes.length - 1, total),
      );
      request.add(bytes);
      final response = await request.close().timeout(_chunkTimeout);
      // Awaited inside the try so the client stays open until the body
      // is fully read; the finally would close it too early otherwise.
      return await _sessionStepOf(response, 'The Drive upload chunk failed');
    } finally {
      client.close(force: true);
    }
  }

  /// Asks a resumable session how many bytes it already holds, without
  /// sending any: an empty `PUT` with `Content-Range: bytes */<total>`.
  /// A 308 answers through the `Range` header; 200/201 mean the session
  /// already finished and carry the file; 404/410 mean it is gone.
  Future<DriveSessionStep> querySessionStatus(
    String accessToken, {
    required String sessionUri,
    int? total,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = _shortTimeout
      ..autoUncompress = false;
    try {
      final request = await client.openUrl('PUT', Uri.parse(sessionUri));
      request.followRedirects = false;
      request.contentLength = 0;
      request.headers.set('content-range', 'bytes */${total ?? '*'}');
      final response = await request.close().timeout(_shortTimeout);
      // Awaited inside the try, like the chunk transfer above: the client
      // must live until the answer's body is read.
      return await _sessionStepOf(
        response,
        'The Drive upload session did not answer',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Turns a session PUT answer into a [DriveSessionStep]. 308 Resume
  /// Incomplete is the healthy in-between: the `Range` header counts the
  /// bytes Drive holds. 200/201 finish the file. Anything else keeps
  /// Google's status on the error, so the caller can tell a dead token
  /// (401) from an expired session (404/410) from a retryable failure.
  Future<DriveSessionStep> _sessionStepOf(
    HttpClientResponse response,
    String fallback,
  ) async {
    final body = await response.transform(utf8.decoder).join();
    final status = response.statusCode;
    if (status == _resumeIncomplete ||
        status == HttpStatus.ok ||
        status == HttpStatus.created) {
      final confirmed = _confirmedOfRange(
        response.headers.value(HttpHeaders.rangeHeader),
      );
      if (status == HttpStatus.ok || status == HttpStatus.created) {
        final json = _decodeJson(body, 'The Drive upload answer was invalid');
        final id = json['id'] as String?;
        if (id == null || id.isEmpty) {
          throw const DriveApiException('Drive did not answer a file id');
        }
        return DriveSessionStep(
          confirmed: confirmed,
          meta: DriveFileMeta(
            id: id,
            name: json['name'] as String? ?? '',
            size: _optionalBytes(json['size']),
            mimeType: json['mimeType'] as String?,
          ),
        );
      }
      return DriveSessionStep(confirmed: confirmed);
    }
    throw _errorFromBody(body, status, fallback);
  }

  /// `Range: bytes=0-1234` means 1235 confirmed bytes; absent or
  /// unparsable means none.
  static int _confirmedOfRange(String? range) {
    if (range == null) return 0;
    final match = RegExp(r'^bytes=0-(\d+)$').firstMatch(range.trim());
    if (match == null) return 0;
    return (int.tryParse(match.group(1)!) ?? -1) + 1;
  }

  static String _contentRange(int start, int end, int? total) =>
      'bytes $start-$end/${total ?? '*'}';

  void close() => _client.close();

  // ---------------------------------------------------------------- helpers

  /// Pre-flights [authorization] in-app, without a browser, so a
  /// misconfigured Google Cloud OAuth client fails fast with the precise
  /// reason instead of Google's "Access blocked — Error 400" page and a
  /// five-minute silent wait for a redirect that never comes.
  ///
  /// Google answers the authorization endpoint with a redirect to the
  /// sign-in pages when the request is acceptable, and with a redirect to
  /// `/signin/oauth/error?authError=<blob>` — or a plain 400 page — when it
  /// is not. Returns the reason to fail with, or null to go ahead with the
  /// browser. Best-effort: a network hiccup or an unrecognized answer never
  /// blocks the sign-in.
  Future<String?> _preflightRejected(Uri authorization) async {
    final client = HttpClient()..connectionTimeout = _shortTimeout;
    try {
      final request = await client.getUrl(authorization);
      request.followRedirects = false;
      final response = await request.close().timeout(_shortTimeout);
      final status = response.statusCode;
      if (status >= 300 && status < 400) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null || location.isEmpty) return null;
        final target = Uri.tryParse(location);
        // The oauth/error page is how Google routes a rejected request;
        // every other redirect heads into the sign-in flow, which is the
        // answer a working client gets.
        if (target != null && target.path.contains('oauth/error')) {
          final error = _decodeAuthError(target);
          return _authErrorText(error?.$1, error?.$2);
        }
        return null;
      }
      if (status == 400 || status == 401 || status == 403) {
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(_shortTimeout);
        return _authErrorText(_codeIn(body), null);
      }
      // Rate limits, server errors, surprises: the browser may still work.
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Splits Google's `authError` query blob — base64url of a tiny protobuf
  /// whose two fields are the error code and the human message — into its
  /// parts, e.g. `invalid_client` and "The OAuth client was not found.".
  static (String, String?)? _decodeAuthError(Uri errorPage) {
    final raw = errorPage.queryParameters['authError'];
    if (raw == null || raw.isEmpty) return null;
    var padded = raw;
    final remainder = padded.length % 4;
    if (remainder != 0) {
      padded = padded.padRight(padded.length + 4 - remainder, '=');
    }
    try {
      final text = utf8.decode(base64Url.decode(padded), allowMalformed: true);
      final code = _codeIn(text);
      if (code == null) return null;
      // The protobuf wedges a length-prefixed field header between the code
      // and the message, and tails with framing bytes; the message is the
      // printable text in between, with malformed framing dropped.
      final after = text
          .substring(text.indexOf(code) + code.length)
          .replaceAll(RegExp('[\x00-\x1f]'), ' ')
          .replaceAll('\uFFFD', '')
          .trim();
      final detail = after.length >= 12 ? after : null;
      return (code, detail);
    } catch (_) {
      return null;
    }
  }

  /// The first known Google error code appearing in [text], or null.
  static String? _codeIn(String text) {
    for (final code in _authErrorCodes) {
      if (text.contains(code)) return code;
    }
    return null;
  }

  /// An actionable message for Google rejecting the sign-in request. The
  /// request itself follows RFC 8252 to the letter, so the cause is always
  /// the OAuth client's setup in Google Cloud Console, never the app.
  static String _authErrorText(String? code, String? detail) {
    const create =
        'Create an OAuth client ID of type "Desktop app" in Google Cloud '
        'Console → APIs & Services → Credentials and paste that Client ID '
        'here (see the Client ID setup guide).';
    switch (code) {
      case 'invalid_client':
        return 'Google could not find this OAuth client ID — copy it again '
            'from Google Cloud Console, or $create';
      case 'redirect_uri_mismatch':
        return 'The OAuth client does not allow Mornye\'s 127.0.0.1 '
            'redirect. $create';
      case 'invalid_scope':
        return 'The Google Cloud project does not serve the Drive scope to '
            'this client. Enable the Google Drive API (APIs & Services → '
            'Library) and add your account as an OAuth consent-screen test '
            'user, then try again';
      case 'disabled_client':
        return 'Google disabled this OAuth client. $create';
      case 'invalid_request':
        return 'Google rejected the sign-in request (Error 400 '
            'invalid_request${detail == null ? '' : ': "$detail"'}). The '
            'usual cause is the OAuth client type: Android, iOS and Web '
            'application clients cannot use Mornye\'s loopback redirect. '
            '$create';
      default:
        return 'Google rejected the sign-in request'
            '${detail == null ? '' : ' ("$detail")'}. $create';
    }
  }

  Future<DriveTokens> _exchangeCode({
    required String code,
    required String verifier,
    required String redirectUri,
  }) async {
    final fields = {
      'client_id': clientId,
      'code': code,
      'code_verifier': verifier,
      'grant_type': 'authorization_code',
      'redirect_uri': redirectUri,
      if (clientSecret.isNotEmpty) 'client_secret': clientSecret,
    };
    // The exchange runs the instant the browser returns — on Android, right
    // after the process resumes from the consent flow it may have been
    // suspended for. A first attempt can starve on a socket that died while
    // the app was in the background, so transient network failures retry
    // twice before the sign-in is declared failed; Google-answered errors
    // (the client setup) never retry, and the authorization code stays
    // single-use either way.
    Object? lastError;
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        final response = await _postForm(
          _tokenEndpoint,
          fields,
          timeout: _exchangeTimeout,
        );
        final json = _jsonOf(response, 'Could not finish the Google sign-in');
        return _tokensOf(json, fallbackRefreshToken: null);
      } on DriveApiException {
        rethrow;
      } catch (error) {
        lastError = error;
        if (attempt < 3) {
          await Future<void>.delayed(Duration(seconds: 2 * attempt));
        }
      }
    }
    throw DriveApiException(
      'Could not reach Google to finish the sign-in — the device network '
      'failed during the token exchange ($lastError). Check the connection '
      'and try again',
      retryable: true,
    );
  }

  Future<({String? code, String? error})> _awaitCode(
    HttpServer server,
    String expectedState,
  ) async {
    final completer = Completer<({String? code, String? error})>();
    final subscription = server.listen((request) {
      unawaited(() async {
        void respond(int status, String title) {
          request.response.statusCode = status;
          request.response.headers.contentType = ContentType.html;
          request.response.write(
            '<!doctype html><meta charset="utf-8"><title>$title</title>'
            '<body style="font-family: system-ui, sans-serif; display: grid; '
            'place-items: center; height: 100vh; margin: 0">'
            '<p style="font-size: 17px; text-align: center">$title</p></body>',
          );
          unawaited(request.response.close());
        }

        if (completer.isCompleted) {
          respond(HttpStatus.ok, 'Mornye');
          return;
        }
        final params = request.uri.queryParameters;
        final state = params['state'];
        if (state != expectedState ||
            !(params.containsKey('code') || params.containsKey('error'))) {
          // A favicon or prefetch: not the OAuth redirect.
          respond(HttpStatus.notFound, 'Mornye');
          return;
        }
        completer.complete((code: params['code'], error: params['error']));
        respond(
          HttpStatus.ok,
          params['code'] != null
              ? 'Signed in to Google Drive &mdash; return to Mornye'
              : 'Not signed in',
        );
      }());
    });
    try {
      return await completer.future.timeout(
        _consentTimeout,
        onTimeout: () => throw const DriveApiException(
          'The Google sign-in did not finish in time. If the browser showed '
          '"Access blocked" or "Error 400", the OAuth client setup does not '
          'match — see the Client ID setup guide',
          retryable: true,
        ),
      );
    } finally {
      await subscription.cancel();
    }
  }

  Future<({String? code, String? error, List<String> pickedFileIds})>
  _awaitPickerCode(HttpServer server, String expectedState) async {
    final completer = Completer<
        ({String? code, String? error, List<String> pickedFileIds})>();
    final subscription = server.listen((request) {
      unawaited(() async {
        void respond(int status, String title) {
          request.response.statusCode = status;
          request.response.headers.contentType = ContentType.html;
          request.response.write(
            '<!doctype html><meta charset="utf-8"><title>$title</title>'
            '<body style="font-family: system-ui, sans-serif; display: grid; '
            'place-items: center; height: 100vh; margin: 0">'
            '<p style="font-size: 17px; text-align: center">$title</p></body>',
          );
          unawaited(request.response.close());
        }

        if (completer.isCompleted) {
          respond(HttpStatus.ok, 'Mornye');
          return;
        }
        final params = request.uri.queryParameters;
        if (params['state'] != expectedState ||
            !(params.containsKey('code') || params.containsKey('error'))) {
          respond(HttpStatus.notFound, 'Mornye');
          return;
        }
        final picked = (params['picked_file_ids'] ?? '')
            .split(',')
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toSet()
            .toList(growable: false);
        completer.complete((
          code: params['code'],
          error: params['error'],
          pickedFileIds: picked,
        ));
        respond(
          HttpStatus.ok,
          params['code'] != null
              ? 'Drive folders selected — return to Mornye'
              : 'Folder selection cancelled',
        );
      }());
    });
    try {
      return await completer.future.timeout(
        _consentTimeout,
        onTimeout: () => throw const DriveApiException(
          'Google folder selection did not finish in time. Return to Mornye and try again.',
          retryable: true,
        ),
      );
    } finally {
      await subscription.cancel();
    }
  }

  DriveTokens _tokensOf(
    Map<String, dynamic> json, {
    String? fallbackRefreshToken,
  }) {
    final accessToken = json['access_token'] as String?;
    final expiresIn = (json['expires_in'] as num?)?.toInt();
    if (accessToken == null || accessToken.isEmpty || expiresIn == null) {
      throw const DriveApiException('The Google sign-in answer was invalid');
    }
    return DriveTokens(
      accessToken: accessToken,
      refreshToken: (json['refresh_token'] as String?) ?? fallbackRefreshToken,
      expiresAt: _now().add(Duration(seconds: expiresIn)),
      scope: json['scope'] as String?,
    );
  }

  Future<http.Response> _postForm(
    Uri uri,
    Map<String, String> fields, {
    Duration timeout = _shortTimeout,
  }) async {
    final response = await _client.post(uri, body: fields).timeout(timeout);
    if (response.statusCode != HttpStatus.ok) {
      throw _errorOf(response, 'Google rejected the request');
    }
    return response;
  }

  Future<http.Response> _get(String accessToken, Uri uri) async {
    final response = await _client
        .get(uri, headers: {'Authorization': 'Bearer $accessToken'})
        .timeout(_shortTimeout);
    if (response.statusCode != HttpStatus.ok) {
      throw _errorOf(response, 'Drive did not answer');
    }
    return response;
  }

  Future<http.Response> _postJson(
    String accessToken,
    Uri uri,
    Map<String, dynamic> body,
  ) async {
    final response = await _client
        .post(
          uri,
          headers: {
            'Authorization': 'Bearer $accessToken',
            'Content-Type': 'application/json; charset=utf-8',
          },
          body: jsonEncode(body),
        )
        .timeout(_shortTimeout);
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.created) {
      throw _errorOf(response, 'Drive rejected the request');
    }
    return response;
  }

  Map<String, dynamic> _jsonOf(http.Response response, String fallback) {
    if (response.body.isEmpty) return const {};
    return _decodeJson(response.body, fallback);
  }

  Map<String, dynamic> _decodeJson(String body, String fallback) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    throw DriveApiException(fallback);
  }

  static DriveApiException _errorOf(http.Response response, String fallback) =>
      _errorFromBody(response.body, response.statusCode, fallback);

  static DriveApiException _errorFromBody(
    String body,
    int statusCode,
    String fallback,
  ) {
    final parsed = _parseGoogleError(body);
    return DriveApiException(
      parsed.message ?? fallback,
      statusCode: statusCode,
      retryable: statusCode >= 500 || statusCode == 429,
      reason: parsed.reason,
    );
  }

  /// Splits a Google error body into the human message and the machine
  /// reason. Two shapes exist: Drive answers
  /// `{"error": {"code", "message", "status", "errors": [{"reason"}]}}`
  /// and the token endpoint answers
  /// `{"error": "invalid_grant", "error_description": "…"}`.
  static ({String? message, String? reason}) _parseGoogleError(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map) return (message: null, reason: null);
      final error = json['error'];
      if (error is Map) {
        final message = _stringOf(error['message'] as String?);
        var reason = _stringOf(error['status'] as String?);
        final details = error['errors'];
        if (details is List && details.isNotEmpty && details.first is Map) {
          // The specific reason outranks the coarse status: the 401 "dead
          // token" and the 403 "API off in the project" share the same
          // PERMISSION_DENIED status while meaning opposite things.
          reason =
              _stringOf((details.first as Map)['reason'] as String?) ?? reason;
        }
        return (message: message, reason: reason);
      }
      if (error is String && error.trim().isNotEmpty) {
        // Prefer Google's human explanation over the bare error code: a
        // bare "invalid_request" hides "client_secret is missing.", which
        // is the one message the user can act on.
        final description = json['error_description'];
        final message = description is String && description.trim().isNotEmpty
            ? '$error — $description'
            : error;
        return (message: message, reason: error);
      }
    } catch (_) {}
    return (message: null, reason: null);
  }

  Stream<List<int>> _counting(
    Stream<List<int>> bytes,
    int total,
    void Function(int sent, int total)? onProgress,
  ) async* {
    if (onProgress == null) {
      yield* bytes;
      return;
    }
    var sent = 0;
    await for (final chunk in bytes) {
      sent += chunk.length;
      onProgress(sent, total);
      yield chunk;
    }
  }

  /// Quotes a value for a Drive `q` query: backslashes and apostrophes.
  static String _queryEscape(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  static String? _stringOf(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int? _optionalBytes(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static final Random _random = Random.secure();

  static String _randomHex() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  static String _codeVerifier() {
    const alphabet =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    return List.generate(
      96,
      (_) => alphabet[_random.nextInt(alphabet.length)],
    ).join();
  }
}
