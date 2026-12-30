import 'dart:convert';
import 'dart:io';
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
    expect(
      page.entries.first.path,
      '${sharedFolderId}~Mornye/${albumFolderId}~Album/',
    );
    expect(
      page.entries.last.path,
      '${sharedFolderId}~Mornye/${trackId}~Track.flac',
    );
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

  test(
    'Drive media requests send recipient auth and ranges and refresh once',
    () async {
      final service = NetworkStorageService();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      final observed = <
        ({
          String? authorization,
          String? range,
          String path,
          String query,
        })
      >[];
      final subscription = server.listen((request) async {
        observed.add((
          authorization: request.headers.value(
            HttpHeaders.authorizationHeader,
          ),
          range: request.headers.value(HttpHeaders.rangeHeader),
          path: request.uri.path,
          query: request.uri.query,
        ));
        if (observed.length == 1) {
          request.response.statusCode = HttpStatus.unauthorized;
        } else {
          request.response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 4-7/10',
            )
            ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
            ..contentLength = 4
            ..add([4, 5, 6, 7]);
        }
        await request.response.close();
      });
      addTearDown(() async {
        await subscription.cancel();
        await server.close(force: true);
        await service.dispose();
        client.close(force: true);
      });

      service.driveAccessToken = ({bool force = false}) async =>
          force ? 'refreshed-recipient-token' : 'recipient-token';
      final response = await service.debugRequest(
        client: client,
        connection: const NetworkConnection(
          id: 'drive',
          name: 'Google Drive',
          protocol: NetworkProtocol.googleDrive,
          address: 'https://www.googleapis.com/',
          driveFolderId: 'shared_mornye_folder_123456789',
        ),
        method: 'GET',
        uri: Uri(
          scheme: 'http',
          host: InternetAddress.loopbackIPv4.address,
          port: server.port,
          pathSegments: [
            'drive',
            'v3',
            'files',
            'shared_audio_track_id_123456789',
          ],
          queryParameters: {'alt': 'media'},
        ),
        range: 'bytes=4-7',
      );

      expect(response.statusCode, HttpStatus.partialContent);
      expect(
        response.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 4-7/10',
      );
      expect(await response.expand((chunk) => chunk).toList(), [4, 5, 6, 7]);
      expect(observed, hasLength(2));
      expect(
        observed.map((request) => request.authorization),
        [
          'Bearer recipient-token',
          'Bearer refreshed-recipient-token',
        ],
      );
      expect(
        observed.map((request) => request.range),
        ['bytes=4-7', 'bytes=4-7'],
      );
      expect(
        observed.every(
          (request) =>
              request.path ==
                  '/drive/v3/files/shared_audio_track_id_123456789' &&
              request.query == 'alt=media',
        ),
        isTrue,
      );
    },
  );
}
