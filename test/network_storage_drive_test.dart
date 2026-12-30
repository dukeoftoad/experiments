import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/network_storage_service.dart';

void main() {
  test('Drive folder listing queries the actual shared parent id', () {
    const sharedFolderId = 'shared_mornye_folder_123456789';

    final uri = driveListQuery(sharedFolderId, null);

    expect(
      uri.queryParameters['q'],
      "'$sharedFolderId' in parents and trashed = false",
    );
    expect(uri.queryParameters['pageSize'], '200');
  });

  test('Drive listing preserves child folder and audio file ids', () {
    const sharedFolderId = 'shared_mornye_folder_123456789';
    const albumFolderId = 'shared_album_folder_123456789';
    const trackId = 'shared_audio_track_id_123456789';
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'files': [
            {
              'id': albumFolderId,
              'name': 'Album',
              'mimeType': 'application/vnd.google-apps.folder',
            },
            {
              'id': trackId,
              'name': 'Track.flac',
              'mimeType': 'audio/flac',
              'size': '1234',
              'modifiedTime': '2026-12-30T10:00:00.000Z',
            },
            {
              'id': 'workspace_doc_id_123456789',
              'name': 'Notes',
              'mimeType': 'application/vnd.google-apps.document',
            },
          ],
          'nextPageToken': 'next-page',
        }),
      ),
    );

    final page = parseDriveListing(
      '${sharedFolderId}~Mornye/',
      bytes,
    );

    expect(page.nextPageToken, 'next-page');
    expect(page.entries, hasLength(2));
    expect(page.entries.first.directory, isTrue);
    expect(page.entries.first.path,
        '${sharedFolderId}~Mornye/${albumFolderId}~Album/');
    expect(page.entries.last.path,
        '${sharedFolderId}~Mornye/${trackId}~Track.flac');
    expect(driveFileIdOf(page.entries.last.path), trackId);
    expect(page.entries.last.audio, isTrue);
    expect(page.entries.last.size, 1234);
  });

  test('Drive media URL targets the real shared audio file id', () {
    const trackId = 'shared_audio_track_id_123456789';

    final uri = driveMediaTarget(
      '${trackId}~Track #1.flac',
    );

    expect(
      uri.pathSegments,
      ['drive', 'v3', 'files', trackId],
    );
    expect(uri.queryParameters['alt'], 'media');
  });

  test('Drive media URL rejects a path without a valid file id', () {
    expect(
      () => driveMediaTarget(''),
      throwsFormatException,
    );
  });
}
