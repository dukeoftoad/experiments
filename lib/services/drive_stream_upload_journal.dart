import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:mornye/services/secure_storage_options.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('DriveStreamJournal');

/// One direct-streaming transfer's durable state: what is uploading, where
/// its staged bytes are, and how far Drive itself has confirmed. The
/// session URI never appears here — it lives in the platform secure store,
/// because a resumable session URI is a live credential anyone holding it
/// can append bytes with.
class DriveStreamJournalEntry {
  const DriveStreamJournalEntry({
    required this.id,
    required this.fileName,
    required this.stagedPath,
    required this.folderId,
    required this.status,
    required this.confirmedBytes,
    required this.attempts,
    required this.createdAt,
    this.trackId = '',
    this.service = '',
    this.historyId,
    this.contentLength,
    this.lastError,
    this.updatedAt,
  });

  /// The download queue item the transfer belongs to.
  final String id;

  /// The name the file lands under in the Drive Mornye folder.
  final String fileName;

  /// The staged audio file feeding the upload.
  final String stagedPath;

  /// The Drive folder id the session uploads into.
  final String folderId;

  /// `pending`, `uploading`, `failed` or `completed`.
  final String status;

  /// Bytes Drive itself has confirmed — the resume offset.
  final int confirmedBytes;

  /// Failed attempts so far, with [lastError] carrying the latest reason.
  final int attempts;

  final DateTime createdAt;
  final DateTime? updatedAt;

  /// The provider track reference, kept for future re-download recovery.
  final String trackId;

  /// The download service (provider) the bytes came from.
  final String service;

  /// The history row the finished track belongs to (the queue item id).
  final String? historyId;

  /// The expected total bytes, when known.
  final int? contentLength;

  final String? lastError;

  bool get pending =>
      status == 'pending' || status == 'uploading' || status == 'failed';

  DriveStreamJournalEntry copyWith({
    String? fileName,
    String? stagedPath,
    String? folderId,
    String? status,
    int? confirmedBytes,
    int? attempts,
    String? trackId,
    String? service,
    Object? historyId = _unset,
    Object? contentLength = _unset,
    Object? lastError = _unset,
    DateTime? updatedAt,
  }) => DriveStreamJournalEntry(
    id: id,
    fileName: fileName ?? this.fileName,
    stagedPath: stagedPath ?? this.stagedPath,
    folderId: folderId ?? this.folderId,
    status: status ?? this.status,
    confirmedBytes: confirmedBytes ?? this.confirmedBytes,
    attempts: attempts ?? this.attempts,
    trackId: trackId ?? this.trackId,
    service: service ?? this.service,
    historyId: identical(historyId, _unset)
        ? this.historyId
        : historyId as String?,
    contentLength: identical(contentLength, _unset)
        ? this.contentLength
        : contentLength as int?,
    lastError: identical(lastError, _unset)
        ? this.lastError
        : lastError as String?,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'fileName': fileName,
    'stagedPath': stagedPath,
    'folderId': folderId,
    'status': status,
    'confirmedBytes': confirmedBytes,
    'attempts': attempts,
    'trackId': trackId,
    'service': service,
    if (historyId != null) 'historyId': historyId,
    if (contentLength != null) 'contentLength': contentLength,
    if (lastError != null) 'lastError': lastError,
    'createdAt': createdAt.millisecondsSinceEpoch,
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
  };

  static DriveStreamJournalEntry fromJson(Map<String, dynamic> json) =>
      DriveStreamJournalEntry(
        id: json['id'] as String,
        fileName: json['fileName'] as String? ?? '',
        stagedPath: json['stagedPath'] as String? ?? '',
        folderId: json['folderId'] as String? ?? '',
        status: json['status'] as String? ?? 'pending',
        confirmedBytes: (json['confirmedBytes'] as num?)?.toInt() ?? 0,
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
        trackId: json['trackId'] as String? ?? '',
        service: json['service'] as String? ?? '',
        historyId: json['historyId'] as String?,
        contentLength: (json['contentLength'] as num?)?.toInt(),
        lastError: json['lastError'] as String?,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (json['createdAt'] as num?)?.toInt() ?? 0,
        ),
        updatedAt: json['updatedAt'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                (json['updatedAt'] as num).toInt(),
              ),
      );

  static const _unset = Object();
}

/// The durable journal of direct-streaming transfers: a plain JSON file of
/// metadata under the app support directory, plus the sensitive Drive
/// session URIs in the platform secure store. A crash mid-upload is
/// answered by the journal: the queue restarts its item, the uploader
/// asks the session how many bytes Drive holds, and the transfer
/// continues from that offset instead of starting over.
class DriveStreamUploadJournal {
  DriveStreamUploadJournal({
    Future<Directory> Function()? directory,
    Future<String?> Function(String id)? readSession,
    Future<void> Function(String id, String uri)? writeSession,
    Future<void> Function(String id)? deleteSession,
  }) : _directory = directory ?? getApplicationSupportDirectory,
       _readSession = readSession ?? _defaultReadSession,
       _writeSession = writeSession ?? _defaultWriteSession,
       _deleteSession = deleteSession ?? _defaultDeleteSession;

  static final DriveStreamUploadJournal instance = DriveStreamUploadJournal();

  static const _sessionKeyPrefix = 'drive_stream_session_v1_';

  static final FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: secureStorageAndroidOptions,
    mOptions: secureStorageMacOsOptions,
  );

  static Future<String?> _defaultReadSession(String id) =>
      _storage.read(key: _sessionKeyPrefix + id);

  static Future<void> _defaultWriteSession(String id, String uri) =>
      _storage.write(key: _sessionKeyPrefix + id, value: uri);

  static Future<void> _defaultDeleteSession(String id) =>
      _storage.delete(key: _sessionKeyPrefix + id);

  final Future<Directory> Function() _directory;
  final Future<String?> Function(String id) _readSession;
  final Future<void> Function(String id, String uri) _writeSession;
  final Future<void> Function(String id) _deleteSession;

  Map<String, DriveStreamJournalEntry>? _entries;

  /// The journal's file, shared root with the transfer staging workdirs.
  Future<File> journalFile() async =>
      File(p.join((await _directory()).path, 'drive_stream', 'journal.json'));

  /// The recorded state of a transfer, or null when none exists.
  Future<DriveStreamJournalEntry?> entry(String id) async {
    await _ensureLoaded();
    return _entries![id];
  }

  /// Every pending (pending/uploading/failed) transfer, oldest first.
  Future<List<DriveStreamJournalEntry>> pendingEntries() async {
    await _ensureLoaded();
    final pending = _entries!.values.where((entry) => entry.pending).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return pending;
  }

  /// The failed transfers surfaced on the Cloud Storage page.
  Future<List<DriveStreamJournalEntry>> failedEntries() async {
    await _ensureLoaded();
    final failed =
        _entries!.values.where((entry) => entry.status == 'failed').toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return failed;
  }

  /// Records (or replaces) a transfer's state.
  Future<void> put(DriveStreamJournalEntry entry) async {
    await _ensureLoaded();
    _entries![entry.id] = entry;
    await _flush();
  }

  /// Updates a recorded transfer's state in place.
  Future<DriveStreamJournalEntry?> update(
    String id, {
    String? status,
    int? confirmedBytes,
    int? attempts,
    String? lastError,
  }) async {
    await _ensureLoaded();
    final existing = _entries![id];
    if (existing == null) return null;
    final next = existing.copyWith(
      status: status,
      confirmedBytes: confirmedBytes,
      attempts: attempts,
      lastError: lastError,
      updatedAt: DateTime.now(),
    );
    _entries![id] = next;
    await _flush();
    return next;
  }

  /// A finished transfer leaves the journal and takes its session with it.
  Future<void> remove(String id) async {
    await _ensureLoaded();
    if (_entries!.remove(id) != null) {
      await _flush();
    }
    try {
      await _deleteSession(id);
    } catch (error) {
      _log.w('Could not drop the Drive stream session: $error');
    }
  }

  /// The journaled session URI, or null — the resume handle.
  Future<String?> readSession(String id) async {
    try {
      final uri = await _readSession(id);
      return uri == null || uri.trim().isEmpty ? null : uri;
    } catch (error) {
      _log.w('Could not read the Drive stream session: $error');
      return null;
    }
  }

  Future<void> writeSession(String id, String uri) async {
    try {
      await _writeSession(id, uri);
    } catch (error) {
      _log.w('Could not journal the Drive stream session: $error');
    }
  }

  /// Everything, reset (sign-out or test teardown).
  Future<void> clear() async {
    _entries?.clear();
    await _flush();
  }

  Future<void> _ensureLoaded() async {
    if (_entries != null) return;
    _entries = {};
    try {
      final file = await journalFile();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      for (final raw in decoded.values) {
        if (raw is Map) {
          final entry = DriveStreamJournalEntry.fromJson(
            Map<String, dynamic>.from(raw),
          );
          if (entry.id.isNotEmpty && entry.stagedPath.isNotEmpty) {
            _entries![entry.id] = entry;
          }
        }
      }
    } catch (error) {
      _log.w('Could not read the Drive stream journal: $error');
    }
  }

  Future<void> _flush() async {
    try {
      final file = await journalFile();
      await file.parent.create(recursive: true);
      final payload = jsonEncode({
        for (final entry in (_entries ?? const {}).values) entry.id: entry,
      });
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(payload, flush: true);
      await temp.rename(file.path);
    } catch (error) {
      _log.w('Could not save the Drive stream journal: $error');
    }
  }
}

/// Stable work directory for one transfer's staged file, mirroring the
/// network staging layout: `<app support>/drive_stream/<sha256(id)>`.
Future<Directory> driveStreamWorkDirectory(
  String id, {
  Future<Directory> Function()? directory,
}) async {
  final base = directory ?? getApplicationSupportDirectory;
  return Directory(
    p.join(
      (await base()).path,
      'drive_stream',
      sha256.convert(utf8.encode(id)).toString(),
    ),
  ).create(recursive: true);
}
