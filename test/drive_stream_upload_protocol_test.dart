import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:mornye/services/download_stream_service.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_stream_upload.dart';
import 'package:mornye/services/drive/drive_upload_session.dart';
import 'package:mornye/services/drive_stream_upload_journal.dart';

/// A loopback stand-in for Google's resumable-upload endpoints: the same
/// 308/Range handshake, the same Content-Range arithmetic, the same
/// 200-with-metadata finish — so the streaming uploader is exercised
/// against the real protocol, not a stub of it.
class FakeDriveUploadServer {
  FakeDriveUploadServer();

  HttpServer? _server;
  final BytesBuilder _received = BytesBuilder(copy: false);
  int _confirmed = 0;
  int? _total;
  var _completions = 0;

  /// The next PUT answers this status once — expiry (404/410), a dead
  /// token (401), a retryable 500 — before healthy answers resume.
  int? failNextWith;

  /// Once the session holds this many confirmed bytes, every further data
  /// PUT answers 500: a connection that died mid-transfer.
  int? failEveryChunkAfter;

  final List<String> contentRanges = [];

  Uri get sessionUri => Uri.parse('http://127.0.0.1:${_server!.port}/session');

  Uint8List get receivedBytes => _received.toBytes();

  int get completions => _completions;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(_serve());
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _serve() async {
    final server = _server;
    if (server == null) return;
    await for (final request in server) {
      final range = request.headers.value('content-range') ?? '';
      contentRanges.add(range);
      final body = await request.fold(
        BytesBuilder(),
        (BytesBuilder builder, List<int> chunk) => builder..add(chunk),
      );
      final bytes = body.takeBytes();

      // A forced failure answers any PUT, status queries included: the
      // session is unreachable, whatever the client asks.
      final forced = failNextWith;
      if (forced != null) {
        failNextWith = null;
        request.response.statusCode = forced;
        if (forced == 401) {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'error': {
                'code': 401,
                'message': 'Invalid Credentials',
                'status': 'PERMISSION_DENIED',
                'errors': [
                  {'reason': 'authError'},
                ],
              },
            }),
          );
        }
        await request.response.close();
        continue;
      }
      // A healthy status query answers where the session stands.
      if (range.startsWith('bytes */')) {
        _answer(request, _total != null && _confirmed >= _total!);
        continue;
      }
      final dying = failEveryChunkAfter;
      if (dying != null && _confirmed >= dying) {
        request.response.statusCode = 500;
        await request.response.close();
        continue;
      }
      final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$').firstMatch(range);
      if (match == null) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        continue;
      }
      final start = int.parse(match.group(1)!);
      final totalStar = match.group(3);
      final total = totalStar == '*' ? null : int.parse(totalStar!);
      _total = total ?? _total;
      if (start != _confirmed) {
        // The protocol only appends at the confirmed offset.
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        continue;
      }
      _received.add(bytes);
      _confirmed += bytes.length;
      _answer(request, _total != null && _confirmed >= _total!);
    }
  }

  void _answer(HttpRequest request, bool complete) {
    if (complete) {
      _completions++;
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'id': 'fake-file-id',
          'name': 'song.flac',
          'size': _confirmed,
          'mimeType': 'audio/flac',
        }),
      );
    } else {
      request.response.statusCode = 308;
      if (_confirmed > 0) {
        request.response.headers.set('range', 'bytes=0-${_confirmed - 1}');
      }
    }
    unawaited(request.response.close());
  }
}

Uint8List _bytes(int length) {
  final data = Uint8List(length);
  for (var i = 0; i < length; i++) {
    data[i] = i % 251;
  }
  return data;
}

Future<File> _stagedFile(Directory dir, Uint8List bytes) async {
  final file = File('${dir.path}/song.flac');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

/// A journal over a temp directory with an in-memory session store.
DriveStreamUploadJournal _journal(Directory dir) {
  final sessions = <String, String>{};
  return DriveStreamUploadJournal(
    directory: () async => dir,
    readSession: (id) async => sessions[id],
    writeSession: (id, uri) async => sessions[id] = uri,
    deleteSession: (id) async => sessions.remove(id),
  );
}

DriveStreamUploader _uploader(
  DriveApi api,
  DriveStreamUploadJournal journal, {
  int chunkSize = 256 * 1024,
}) => DriveStreamUploader(
  api: api,
  tokenProvider: ({bool force = false}) async =>
      force ? 'fresh-token' : 'token',
  folderId: 'folder-1',
  journal: journal,
  chunkSize: chunkSize,
  maxChunkAttempts: 3,
  retryPause: Duration.zero,
);

/// The initiate answers with the fake session; the folder lists empty.
DriveApi _apiFor(FakeDriveUploadServer server) => DriveApi(
  client: MockClient((request) async {
    if (request.url.path == '/upload/drive/v3/files') {
      return http.Response(
        '',
        200,
        headers: {'location': server.sessionUri.toString()},
      );
    }
    return http.Response('{"files": []}', 200);
  }),
);

void main() {
  test('streams the source in 256 KiB multiples and finishes', () async {
    final dir = await Directory.systemTemp.createTemp('drive_stream');
    addTearDown(() async => dir.delete(recursive: true));
    final server = FakeDriveUploadServer();
    await server.start();
    addTearDown(server.stop);

    // 2.5 chunks: two full 256 KiB chunks and a 100 KiB remainder.
    final bytes = _bytes(256 * 1024 * 2 + 100 * 1024);
    final file = await _stagedFile(dir, bytes);
    final journal = _journal(dir);
    final api = _apiFor(server);

    var progressCalls = 0;
    final outcome = await _uploader(api, journal).upload(
      itemId: 'item-1',
      openSource: (offset) => FileDownloadStreamSource(
        file,
        fileName: 'song.flac',
        startOffset: offset,
      ),
      fileName: 'song.flac',
      stagedPath: file.path,
      onProgress: (sent, total) => progressCalls++,
    );

    expect(outcome.meta.id, 'fake-file-id');
    expect(outcome.sent, bytes.length);
    expect(server.receivedBytes, bytes);
    expect(server.completions, 1);
    // Two full chunks (multiples of 256 KiB) plus the short final chunk.
    expect(server.contentRanges, [
      'bytes 0-${256 * 1024 - 1}/${bytes.length}',
      'bytes ${256 * 1024}-${256 * 1024 * 2 - 1}/${bytes.length}',
      'bytes ${256 * 1024 * 2}-${bytes.length - 1}/${bytes.length}',
    ]);
    expect(progressCalls, greaterThanOrEqualTo(3));
    expect(await journal.entry('item-1'), isNull);
  });

  test('reconciles a same-name same-size file without transferring', () async {
    final dir = await Directory.systemTemp.createTemp('drive_stream');
    addTearDown(() async => dir.delete(recursive: true));
    final bytes = _bytes(2048);
    final file = await _stagedFile(dir, bytes);
    final journal = _journal(dir);
    final server = FakeDriveUploadServer();
    await server.start();
    addTearDown(server.stop);

    final api = DriveApi(
      client: MockClient((request) async {
        if (request.url.path == '/drive/v3/files') {
          return http.Response(
            jsonEncode({
              'files': [
                {
                  'id': 'already-there',
                  'name': 'song.flac',
                  'size': bytes.length,
                },
              ],
            }),
            200,
          );
        }
        return http.Response('', 200);
      }),
    );

    final outcome = await _uploader(api, journal).upload(
      itemId: 'item-2',
      openSource: (offset) => FileDownloadStreamSource(
        file,
        fileName: 'song.flac',
        startOffset: offset,
      ),
      fileName: 'song.flac',
      stagedPath: file.path,
    );

    expect(outcome.meta.id, 'already-there');
    expect(server.receivedBytes.length, 0);
    expect(await journal.entry('item-2'), isNull);
  });

  test('a dead token mid-chunk refreshes once and continues', () async {
    final dir = await Directory.systemTemp.createTemp('drive_stream');
    addTearDown(() async => dir.delete(recursive: true));
    final bytes = _bytes(1024);
    final file = await _stagedFile(dir, bytes);
    final journal = _journal(dir);
    final server = FakeDriveUploadServer();
    await server.start();
    addTearDown(server.stop);
    server.failNextWith = 401;

    final outcome = await _uploader(_apiFor(server), journal).upload(
      itemId: 'item-3',
      openSource: (offset) => FileDownloadStreamSource(
        file,
        fileName: 'song.flac',
        startOffset: offset,
      ),
      fileName: 'song.flac',
      stagedPath: file.path,
    );

    expect(outcome.meta.id, 'fake-file-id');
    expect(server.receivedBytes, bytes);
    expect(server.completions, 1);
  });

  test(
    'an expired session fails the job, then a retry restarts clean',
    () async {
      final dir = await Directory.systemTemp.createTemp('drive_stream');
      addTearDown(() async => dir.delete(recursive: true));
      final bytes = _bytes(1024);
      final file = await _stagedFile(dir, bytes);
      final journal = _journal(dir);
      final server = FakeDriveUploadServer();
      await server.start();
      addTearDown(server.stop);
      server.failNextWith = 404;

      final uploader = _uploader(_apiFor(server), journal);

      await expectLater(
        uploader.upload(
          itemId: 'item-4',
          openSource: (offset) => FileDownloadStreamSource(
            file,
            fileName: 'song.flac',
            startOffset: offset,
          ),
          fileName: 'song.flac',
          stagedPath: file.path,
        ),
        throwsA(isA<DriveUploadSessionExpired>()),
      );
      final failed = await journal.entry('item-4');
      expect(failed, isNotNull);
      expect(failed!.status, 'failed');
      expect(failed.attempts, 1);

      // The retry: the journaled session's status probe is answered 404
      // too — the session is gone — so a fresh one starts and the transfer
      // completes.
      server.failNextWith = 404;
      final outcome = await uploader.upload(
        itemId: 'item-4',
        openSource: (offset) => FileDownloadStreamSource(
          file,
          fileName: 'song.flac',
          startOffset: offset,
        ),
        fileName: 'song.flac',
        stagedPath: file.path,
      );
      expect(outcome.meta.id, 'fake-file-id');
      expect(server.receivedBytes, bytes);
      expect(await journal.entry('item-4'), isNull);
    },
  );

  test('a failing chunk journals the confirmed offset and resumes', () async {
    final dir = await Directory.systemTemp.createTemp('drive_stream');
    addTearDown(() async => dir.delete(recursive: true));
    final bytes = _bytes(256 * 1024 + 512);
    final file = await _stagedFile(dir, bytes);
    final journal = _journal(dir);
    final server = FakeDriveUploadServer();
    await server.start();
    addTearDown(server.stop);

    final uploader = _uploader(_apiFor(server), journal);

    // The first chunk lands (confirmed = 256 KiB); the connection then
    // dies — every further data PUT answers a retryable 500.
    server.failEveryChunkAfter = 256 * 1024;
    await expectLater(
      uploader.upload(
        itemId: 'item-5',
        openSource: (offset) => FileDownloadStreamSource(
          file,
          fileName: 'song.flac',
          startOffset: offset,
        ),
        fileName: 'song.flac',
        stagedPath: file.path,
      ),
      throwsA(isA<DriveApiException>()),
    );
    final interrupted = await journal.entry('item-5');
    expect(interrupted, isNotNull);
    expect(interrupted!.confirmedBytes, 256 * 1024);
    expect(interrupted.status, 'failed');

    // The connection heals: the next attempt probes the session, resumes
    // from Drive's confirmed offset and sends only the remaining bytes.
    server.failEveryChunkAfter = null;
    final outcome = await uploader.upload(
      itemId: 'item-5',
      openSource: (offset) => FileDownloadStreamSource(
        file,
        fileName: 'song.flac',
        startOffset: offset,
      ),
      fileName: 'song.flac',
      stagedPath: file.path,
    );
    expect(outcome.meta.id, 'fake-file-id');
    expect(server.receivedBytes, bytes);
    expect(
      server.contentRanges,
      contains('bytes ${256 * 1024}-${bytes.length - 1}/${bytes.length}'),
    );
    expect(await journal.entry('item-5'), isNull);
  });

  test('an empty staged file fails before any request', () async {
    final dir = await Directory.systemTemp.createTemp('drive_stream');
    addTearDown(() async => dir.delete(recursive: true));
    final file = await _stagedFile(dir, Uint8List(0));
    final journal = _journal(dir);
    final server = FakeDriveUploadServer();
    await server.start();
    addTearDown(server.stop);

    await expectLater(
      _uploader(_apiFor(server), journal).upload(
        itemId: 'item-6',
        openSource: (offset) => FileDownloadStreamSource(
          file,
          fileName: 'song.flac',
          startOffset: offset,
        ),
        fileName: 'song.flac',
        stagedPath: file.path,
      ),
      throwsA(isA<DriveApiException>()),
    );
    expect(server.contentRanges, isEmpty);
  });

  test('a 401 after a transient error still refreshes the token once', () async {
    final server = FakeDriveUploadServer();
    await server.start();
    addTearDown(server.stop);

    final statuses = [503, 401, 200];
    var call = 0;
    final refreshedCalls = <bool>[];
    final seqServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => seqServer.close(force: true));
    seqServer.listen((req) async {
      await req.drain<void>();
      final code = statuses[call++];
      req.response.statusCode = code;
      if (code == 200) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({'id': 'ok-id', 'name': 'a.flac', 'size': '4'}),
        );
      } else {
        req.response.write('{"error":{"message":"err $code"}}');
      }
      await req.response.close();
    });
    final seqSession = DriveUploadSession(
      api: _apiFor(server),
      tokenProvider: ({bool force = false}) async {
        if (force) refreshedCalls.add(true);
        return force ? 'fresh-token' : 'stale-token';
      },
      sessionUri: Uri.parse('http://127.0.0.1:${seqServer.port}/upload'),
      total: 4,
      retryPause: const Duration(milliseconds: 5),
    );
    final meta = await seqSession.append([1, 2, 3, 4]);
    expect(meta?.id, 'ok-id');
    expect(call, 3);
    expect(refreshedCalls, [true]);
  });

  test('a transient probe error preserves the journaled session URI', () async {
    final dir = await Directory.systemTemp.createTemp('drive_stream');
    addTearDown(() async => dir.delete(recursive: true));
    final file = await _stagedFile(dir, Uint8List(512 * 1024));
    final journal = _journal(dir);
    final server = FakeDriveUploadServer();
    await server.start();
    addTearDown(server.stop);

    await journal.writeSession('item-probe', server.sessionUri.toString());
    await journal.put(
      DriveStreamJournalEntry(
        id: 'item-probe',
        fileName: 'probe.flac',
        stagedPath: file.path,
        folderId: 'folder-1',
        status: 'uploading',
        confirmedBytes: 256 * 1024,
        attempts: 1,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        contentLength: file.lengthSync(),
      ),
    );

    server.failNextWith = 503;
    await expectLater(
      _uploader(_apiFor(server), journal).upload(
        itemId: 'item-probe',
        openSource: (offset) => FileDownloadStreamSource(
          file,
          fileName: 'probe.flac',
          startOffset: offset,
        ),
        fileName: 'probe.flac',
        stagedPath: file.path,
      ),
      throwsA(isA<DriveApiException>()),
    );
    // Session URI must remain intact so the next retry resumes instead of restarting.
    expect(
      await journal.readSession('item-probe'),
      server.sessionUri.toString(),
    );
  });
}
