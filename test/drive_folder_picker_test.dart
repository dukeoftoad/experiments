import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';

void main() {
  group('DriveApi folder APIs', () {
    test('listFolders queries root by default and parses createdBy', () async {
      final api = DriveApi(
        clientId: 'test-client',
        clientSecret: 'test-secret',
        client: MockClient((request) async {
          expect(request.url.path, '/drive/v3/files');
          expect(request.url.queryParameters['q'], contains("'root' in parents"));
          expect(request.headers['Authorization'], 'Bearer tok');
          return http.Response(
            jsonEncode({
              'files': [
                {
                  'id': 'f1',
                  'name': 'Mornye',
                  'appProperties': {'createdBy': 'mornye'},
                },
                {'id': 'f2', 'name': 'Music'},
              ],
            }),
            200,
          );
        }),
      );

      final folders = await api.listFolders('tok');
      expect(folders, hasLength(2));
      expect(folders[0].id, 'f1');
      expect(folders[0].name, 'Mornye');
      expect(folders[0].createdByMornye, isTrue);
      expect(folders[1].id, 'f2');
      expect(folders[1].name, 'Music');
      expect(folders[1].createdByMornye, isFalse);
    });

    test('createFolder includes parents when parentId is supplied', () async {
      Map<String, dynamic>? sent;
      final api = DriveApi(
        clientId: 'test-client',
        clientSecret: 'test-secret',
        client: MockClient((request) async {
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({'id': 'new-id'}), 200);
        }),
      );

      final id = await api.createFolder('tok', 'FLAC', parentId: 'parent-123');
      expect(id, 'new-id');
      expect(sent?['name'], 'FLAC');
      expect(sent?['parents'], ['parent-123']);
      expect((sent?['appProperties'] as Map?)?['createdBy'], 'mornye');
    });

    test('folderMeta returns null on 404 or trashed folder', () async {
      var call = 0;
      final api = DriveApi(
        clientId: 'test-client',
        clientSecret: 'test-secret',
        client: MockClient((request) async {
          call++;
          if (call == 1) {
            return http.Response('{"error":{"message":"Not found"}}', 404);
          }
          return http.Response(
            jsonEncode({
              'id': 'f-trash',
              'name': 'Old',
              'mimeType': 'application/vnd.google-apps.folder',
              'trashed': true,
            }),
            200,
          );
        }),
      );

      expect(await api.folderMeta('tok', 'missing'), isNull);
      expect(await api.folderMeta('tok', 'f-trash'), isNull);
    });
  });

  group('DriveSavedFolder', () {
    test('round-trips through JSON and rejects missing id', () {
      const folder = DriveSavedFolder(
        id: 'abc',
        name: 'FLAC',
        path: 'Music / FLAC',
      );
      final parsed = DriveSavedFolder.fromJson(folder.toJson());
      expect(parsed?.id, 'abc');
      expect(parsed?.name, 'FLAC');
      expect(parsed?.path, 'Music / FLAC');
      expect(DriveSavedFolder.fromJson({'name': 'NoId'}), isNull);
    });
  });
}
