import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:mornye/models/download_destination.dart';
import 'package:mornye/services/download_stream_service.dart';

void main() {
  group('DownloadDestination resolution', () {
    test('device storage by default', () {
      expect(
        resolveDownloadDestination(
          networkDownloadFolder: '',
          driveDirectStreaming: false,
          driveConnected: true,
        ),
        DownloadDestination.device,
      );
    });

    test('network folder when Drive streaming is off', () {
      expect(
        resolveDownloadDestination(
          networkDownloadFolder: 'network://nas/Music',
          driveDirectStreaming: false,
          driveConnected: true,
        ),
        DownloadDestination.network,
      );
    });

    test('direct streaming wins over a network folder', () {
      expect(
        resolveDownloadDestination(
          networkDownloadFolder: 'network://nas/Music',
          driveDirectStreaming: true,
          driveConnected: true,
        ),
        DownloadDestination.googleDrive,
      );
    });

    test('a signed-out Drive account falls back to the folder', () {
      expect(
        resolveDownloadDestination(
          networkDownloadFolder: 'network://nas/Music',
          driveDirectStreaming: true,
          driveConnected: false,
        ),
        DownloadDestination.network,
      );
    });

    test('a signed-out Drive account with no folder stays local', () {
      expect(
        resolveDownloadDestination(
          networkDownloadFolder: '',
          driveDirectStreaming: true,
          driveConnected: false,
        ),
        DownloadDestination.device,
      );
    });
  });

  group('FileDownloadStreamSource', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('stream_source');
    });

    tearDown(() async => dir.delete(recursive: true));

    test('knows its length, name and audio mime', () async {
      final file = File('${dir.path}/song.flac');
      await file.writeAsBytes(List.filled(10, 1));
      final source = FileDownloadStreamSource(file, fileName: 'song.flac');
      expect(await source.contentLength, 10);
      expect(source.fileName, 'song.flac');
      expect(source.mimeType, 'audio/flac');
    });

    test('streams the full file from zero', () async {
      final bytes = Uint8List.fromList(List.generate(64, (i) => i));
      final file = File('${dir.path}/song.mp3');
      await file.writeAsBytes(bytes);
      final source = FileDownloadStreamSource(file, fileName: 'song.mp3');
      final collected = <int>[];
      await for (final chunk in source.stream) {
        collected.addAll(chunk);
      }
      expect(collected, bytes);
    });

    test('streams from the resume offset only', () async {
      final bytes = Uint8List.fromList(List.generate(64, (i) => i));
      final file = File('${dir.path}/song.m4a');
      await file.writeAsBytes(bytes);
      final source = FileDownloadStreamSource(
        file,
        fileName: 'song.m4a',
        startOffset: 20,
      );
      final collected = <int>[];
      await for (final chunk in source.stream) {
        collected.addAll(chunk);
      }
      expect(collected, bytes.sublist(20));
      // The declared total stays the file's full size: the Drive session
      // expects the transfer's total, not the bytes left to read.
      expect(await source.contentLength, 64);
    });
  });

  group('audio MIME mapping', () {
    test('maps common audio extensions', () {
      expect(audioMimeForFileName('a.flac'), 'audio/flac');
      expect(audioMimeForFileName('a.mp3'), 'audio/mpeg');
      expect(audioMimeForFileName('a.m4a'), 'audio/mp4');
      expect(audioMimeForFileName('a.mp4'), 'audio/mp4');
      expect(audioMimeForFileName('a.ogg'), 'audio/ogg');
      expect(audioMimeForFileName('a.opus'), 'audio/ogg');
      expect(audioMimeForFileName('a.wav'), 'audio/wav');
      expect(audioMimeForFileName('A.FLAC'), 'audio/flac');
    });

    test('unknown extensions fall back to a byte stream', () {
      expect(audioMimeForFileName('no-extension'), 'application/octet-stream');
      expect(audioMimeForFileName('a.xyz'), 'application/octet-stream');
    });
  });
}
