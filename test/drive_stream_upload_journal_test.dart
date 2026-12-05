import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mornye/services/drive_stream_upload_journal.dart';

void main() {
  late Directory dir;
  final sessions = <String, String>{};

  DriveStreamUploadJournal journal() => DriveStreamUploadJournal(
    directory: () async => dir,
    readSession: (id) async => sessions[id],
    writeSession: (id, uri) async => sessions[id] = uri,
    deleteSession: (id) async => sessions.remove(id),
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('drive_journal');
    sessions.clear();
  });

  tearDown(() async => dir.delete(recursive: true));

  test('records, updates and removes entries durably', () async {
    final j = journal();
    await j.put(
      DriveStreamJournalEntry(
        id: 'a',
        fileName: 'one.flac',
        stagedPath: '${dir.path}/one.flac',
        folderId: 'folder',
        status: 'uploading',
        confirmedBytes: 1024,
        attempts: 0,
        trackId: 'tidal:123',
        service: 'tidal',
        historyId: 'a',
        contentLength: 4096,
        createdAt: DateTime.fromMillisecondsSinceEpoch(100),
      ),
    );
    await j.writeSession('a', 'https://upload/session-a');

    // A fresh instance reads the same state from disk.
    final reloaded = journal();
    final entry = await reloaded.entry('a');
    expect(entry, isNotNull);
    expect(entry!.fileName, 'one.flac');
    expect(entry.confirmedBytes, 1024);
    expect(entry.status, 'uploading');
    expect(entry.pending, isTrue);
    expect(await reloaded.readSession('a'), 'https://upload/session-a');

    final updated = await reloaded.update(
      'a',
      status: 'failed',
      confirmedBytes: 2048,
      attempts: 2,
      lastError: 'connection reset',
    );
    expect(updated!.status, 'failed');
    expect(updated.confirmedBytes, 2048);
    expect(updated.attempts, 2);
    expect(updated.lastError, 'connection reset');
    expect(updated.createdAt, DateTime.fromMillisecondsSinceEpoch(100));

    expect((await reloaded.failedEntries()).map((e) => e.id), ['a']);

    await reloaded.remove('a');
    expect(await reloaded.entry('a'), isNull);
    expect(await reloaded.readSession('a'), isNull);
    expect(sessions.containsKey('a'), isFalse);

    // The on-disk file is plain JSON metadata; the session URI never
    // appears in it — it belongs to the secure store alone.
    final raw = await File(
      '${dir.path}/drive_stream/journal.json',
    ).readAsString();
    expect(raw.contains('session-a'), isFalse);
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    expect(decoded, isEmpty);
  });

  test('pending entries order oldest first', () async {
    final j = journal();
    for (final (id, at) in const [('late', 300), ('early', 100)]) {
      await j.put(
        DriveStreamJournalEntry(
          id: id,
          fileName: '$id.flac',
          stagedPath: '$dir/$id.flac',
          folderId: 'folder',
          status: 'pending',
          confirmedBytes: 0,
          attempts: 0,
          createdAt: DateTime.fromMillisecondsSinceEpoch(at),
        ),
      );
    }
    final pending = await j.pendingEntries();
    expect(pending.map((e) => e.id).toList(), ['early', 'late']);
  });

  test('round-trips through JSON with nullable fields intact', () {
    final entry = DriveStreamJournalEntry(
      id: 'x',
      fileName: 'x.flac',
      stagedPath: '/tmp/x.flac',
      folderId: 'f',
      status: 'pending',
      confirmedBytes: 7,
      attempts: 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(5),
    );
    final restored = DriveStreamJournalEntry.fromJson(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(entry.toJson())) as Map),
    );
    expect(restored.id, 'x');
    expect(restored.historyId, isNull);
    expect(restored.contentLength, isNull);
    expect(restored.lastError, isNull);
    expect(restored.updatedAt, isNull);
    expect(restored.confirmedBytes, 7);
  });
}
