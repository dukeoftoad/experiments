part of 'network_storage_service.dart';

/// The Drive media URL of [path] = `<fileId>/<fileName>`: the file bytes,
/// authenticated by the connection's Bearer token and answering HTTP byte
/// ranges, so the loopback proxy can stream and seek through it exactly as
/// it does for WebDAV and Subsonic files.
Uri driveMediaTarget(String path) {
  final fileId = path.split('/').first;
  return Uri(
    scheme: 'https',
    host: 'www.googleapis.com',
    pathSegments: ['drive', 'v3', 'files', fileId],
    queryParameters: {'alt': 'media'},
  );
}

/// The files-list request of one Drive folder page.
Uri driveListQuery(String folderId, String? pageToken) => Uri.https(
  'www.googleapis.com',
  '/drive/v3/files',
  {
    'q': "'$folderId' in parents and trashed = false",
    'fields': 'nextPageToken, files(id, name, size, mimeType, modifiedTime)',
    'pageSize': '200',
    if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
  },
);

/// One page of Drive files as network entries. An entry's path is
/// `<fileId>/<fileName>`: the id plays the file through the proxy, the
/// name gives the player its file-type hint.
({List<NetworkEntry> entries, String? nextPageToken}) parseDriveListing(
  Uint8List bytes,
) {
  final decoded = jsonDecode(
    utf8.decode(bytes, allowMalformed: true),
  );
  if (decoded is! Map) {
    throw const HttpException('Google Drive listing is invalid');
  }
  final files = decoded['files'];
  final entries = [
    for (final raw in files is List ? files : const <Object?>[])
      if (raw is Map && raw['id'] is String && raw['name'] is String)
        NetworkEntry(
          '${raw['id']}/${raw['name']}',
          raw['name'] as String,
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

int? _driveModifiedTime(Object? value) {
  if (value is! String || value.isEmpty) return null;
  try {
    return DateTime.parse(value).millisecondsSinceEpoch;
  } on FormatException {
    return null;
  }
}
