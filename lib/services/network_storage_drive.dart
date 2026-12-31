part of 'network_storage_service.dart';

/// The Drive path model.
///
/// Every entry's path segment is `<fileId>~<fileName>`, joined with '/' from
/// the connection root, and a folder's path ends with '/'. The id — Drive ids
/// are `[A-Za-z0-9_-]` and never contain `~` — addresses the file through
/// [driveMediaTarget]; the name after the first `~` gives displays and
/// file-type hints. Segments extend their folder's path exactly as SMB and
/// WebDAV entries do, which is what the Library scanner (and its
/// "children extend the folder path" contract) requires.
///
/// Sources built by earlier versions are plain `<fileId>/<fileName>`;
/// [driveFileIdOf] and [driveEntryName] read both shapes.
final RegExp _driveIdPattern = RegExp(r'^[A-Za-z0-9_-]{15,}$');

/// The path segment/path of Drive file [id] named [name].
String driveEntryPath(String id, String name) => '$id~$name';

/// The managed Cloud Storage folder that is resolved and persisted by
/// [DriveService.ensureFolder].
const String driveManagedFolderName = 'Mornye';

/// Adds the configured managed Drive folder(s) to the browser's virtual Drive
/// root.
///
/// Configured folders can be shared by another account or live inside nested
/// folders, so they are not necessarily children of My Drive root. Their ids
/// are already known by the Drive service and can be browsed directly. Keep
/// all ordinary root entries, and avoid adding the same Drive object twice.
List<NetworkEntry> includeDriveManagedFolderAtRoot(
  List<NetworkEntry> entries,
  String? folderId, {
  String? folderName,
  Iterable<({String id, String name})> additionalFolders = const [],
}) {
  final result = [...entries];
  final seen = {for (final entry in result) driveFileIdOf(entry.path)};

  void addIfValid(String? rawId, String? rawName) {
    final id = rawId?.trim();
    if (id == null || !_driveIdPattern.hasMatch(id) || seen.contains(id)) {
      return;
    }
    final name = (rawName != null && rawName.trim().isNotEmpty)
        ? rawName.trim()
        : driveManagedFolderName;
    if (name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\')) {
      return;
    }
    seen.add(id);
    result.add(NetworkEntry('${driveEntryPath(id, name)}/', name, directory: true));
  }

  addIfValid(folderId, folderName);
  for (final extra in additionalFolders) {
    addIfValid(extra.id, extra.name);
  }
  return result;
}

/// The Drive file or folder id a `network://drive/...` path addresses.
///
/// New paths end with `<fileId>~<fileName>`; the marker split must yield a
/// plausible Drive id, which keeps legacy `<fileId>/<fileName>` paths whose
/// file name happens to contain `~` on their first segment. Legacy paths
/// without a marker fall back to their first segment, which by construction
/// is the id.
String? driveFileIdOf(String path) {
  final segments = path.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return null;
  final last = segments.last;
  final tilde = last.indexOf('~');
  if (tilde > 0 && _driveIdPattern.hasMatch(last.substring(0, tilde))) {
    return last.substring(0, tilde);
  }
  return segments.first;
}

/// The display file name of a Drive path: the text after the id marker, or
/// the last segment as-is for legacy `<fileId>/<fileName>` paths.
String driveEntryName(String path) {
  final segments = path.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return '';
  final last = segments.last;
  final tilde = last.indexOf('~');
  if (tilde > 0 && _driveIdPattern.hasMatch(last.substring(0, tilde))) {
    return last.substring(tilde + 1);
  }
  return last;
}

/// The Drive media URL of [path]: the file bytes, authenticated by the
/// connection's Bearer token and answering HTTP byte ranges, so the loopback
/// proxy can stream and seek through it exactly as it does for WebDAV and
/// Subsonic files.
Uri driveMediaTarget(String path) {
  final fileId = driveFileIdOf(path);
  if (fileId == null || fileId.isEmpty) {
    throw const FormatException('Invalid Google Drive path');
  }
  return Uri(
    scheme: 'https',
    host: 'www.googleapis.com',
    pathSegments: ['drive', 'v3', 'files', fileId],
    queryParameters: {'alt': 'media'},
  );
}

String _driveQueryEscape(String value) =>
    value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

/// The files-list request of one Drive folder page. [folderId] is `root`
/// for the account root, or a folder id for any subfolder.
Uri driveListQuery(String folderId, String? pageToken) =>
    Uri.https('www.googleapis.com', '/drive/v3/files', {
      'q': "'${_driveQueryEscape(folderId)}' in parents and trashed = false",
      'fields': 'nextPageToken, files(id, name, size, mimeType, modifiedTime)',
      'orderBy': 'folder,name_natural',
      'pageSize': '200',
      if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
    });

/// One page of Drive files as network entries rooted at [folder].
///
/// Directories are marked and end with '/', so the browser navigates them
/// and the Library scan descends into them. Google-native documents (Docs,
/// Sheets, shortcuts…) cannot stream as audio and are left out of the
/// listing entirely. Names the `network://` path rules cannot carry —
/// containing a separator or being `.`/`..` — are skipped rather than
/// failing the whole folder.
({List<NetworkEntry> entries, String? nextPageToken}) parseDriveListing(
  String folder,
  Uint8List bytes,
) {
  final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  if (decoded is! Map) {
    throw const HttpException('Google Drive listing is invalid');
  }
  final files = decoded['files'];
  final entries = [
    for (final raw in files is List ? files : const <Object?>[])
      if (raw is Map && raw['id'] is String && raw['name'] is String)
        if (_driveListable(raw))
          NetworkEntry(
            '$folder${raw['id']}~${raw['name']}'
            '${_isDriveFolder(raw) ? '/' : ''}',
            raw['name'] as String,
            directory: _isDriveFolder(raw),
            size: raw['size'] is String
                ? int.tryParse(raw['size'] as String)
                : raw['size'] is num
                ? (raw['size'] as num).toInt()
                : null,
            modifiedTime: _driveModifiedTime(raw['modifiedTime']),
          ),
  ];
  final next = decoded['nextPageToken'];
  return (
    entries: entries,
    nextPageToken: next is String && next.isNotEmpty ? next : null,
  );
}

bool _isDriveFolder(Map<dynamic, dynamic> raw) =>
    raw['mimeType'] == 'application/vnd.google-apps.folder';

/// Real files and folders only: Google-native documents cannot be streamed
/// as audio, and names the network path rules reject would otherwise fail
/// the whole listing downstream.
bool _driveListable(Map<dynamic, dynamic> raw) {
  final mimeType = raw['mimeType'];
  if (mimeType is String &&
      mimeType.startsWith('application/vnd.google-apps.') &&
      mimeType != 'application/vnd.google-apps.folder') {
    return false;
  }
  final name = raw['name'];
  return name is String &&
      name.isNotEmpty &&
      !name.contains('/') &&
      !name.contains('\\') &&
      !name.contains('\u0000') &&
      name != '.' &&
      name != '..';
}

int? _driveModifiedTime(Object? value) {
  if (value is! String || value.isEmpty) return null;
  try {
    return DateTime.parse(value).millisecondsSinceEpoch;
  } on FormatException {
    return null;
  }
}
