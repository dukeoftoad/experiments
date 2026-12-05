import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:mornye/models/download_destination.dart';
import 'package:mornye/models/download_item.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/drive_stream_download_provider.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/screens/drive/cloud_storage_screen.dart';
import 'package:mornye/screens/queue_tab.dart';
import 'package:mornye/screens/settings/files_settings_page.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/services/drive/drive_stream_recovery.dart';
import 'package:mornye/services/drive_stream_staging.dart';

/// A compile-and-wiring pass over the direct-streaming integration: every
/// file the feature touched loads, its types line up, and the new state is
/// visible where the UI and the queue read it.
void main() {
  test('the direct-streaming surface wires together', () {
    expect(DriveStreamStaging.instance, isNotNull);
    expect(DriveStreamRecovery.instance, isNotNull);
    expect(DriveService.instance.directStreamingDownloads, isFalse);

    // The queue item carries the destination it was enqueued with.
    final item = DownloadItem(
      id: 'wiring',
      track: Track(
        id: 't',
        name: 'Song',
        artistName: 'Artist',
        albumName: 'Album',
        duration: 180,
      ),
      service: 'tidal',
      createdAt: DateTime.now(),
      driveStream: true,
    );
    expect(item.driveStream, isTrue);
    expect(item.copyWith(driveStream: false).driveStream, isFalse);
    // The destination flag survives the queue's persistence round trip.
    final raw = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(item.toJson())) as Map,
    );
    final restored = DownloadItem.fromJson(raw);
    expect(restored.driveStream, isTrue);
    expect(
      DownloadItem.fromJson({...raw..remove('driveStream')}).driveStream,
      isFalse,
    );

    // The destination model's precedence.
    expect(
      resolveDownloadDestination(
        networkDownloadFolder: '',
        driveDirectStreaming: true,
        driveConnected: true,
      ),
      DownloadDestination.googleDrive,
    );

    // The screens and the provider the feature added or touched.
    expect(const CloudStorageScreen(), isA<CloudStorageScreen>());
    expect(const FilesSettingsPage(), isA<FilesSettingsPage>());
    expect(const QueueTab(), isA<QueueTab>());
    expect(driveStreamTransfersProvider, isNotNull);
    expect(downloadQueueProvider, isNotNull);
  });
}
