import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:mornye/controllers/clickable_metadata.dart' show pushPage;
import 'package:mornye/providers/drive_stream_download_provider.dart';
import 'package:mornye/providers/drive_upload_provider.dart';
import 'package:mornye/screens/drive/drive_folder_picker_screen.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_phone_cleanup.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/utils/string_utils.dart';
import 'package:mornye/widgets/app_alert_dialog.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/desktop/link_text_input_dialog.dart';
import 'package:mornye/widgets/settings_group.dart';

/// Settings → Cloud Storage: the Google Drive account, the client ID it
/// signs in with, Auto-push after download, the Drive folder, the upload
/// queue and how much Drive storage is left. Strings stay English until
/// the l10n follow-up lands (see docs/GOOGLE_DRIVE.md).
class CloudStorageScreen extends ConsumerStatefulWidget {
  const CloudStorageScreen({super.key});

  @override
  ConsumerState<CloudStorageScreen> createState() => _CloudStorageScreenState();
}

class _CloudStorageScreenState extends ConsumerState<CloudStorageScreen> {
  var _cloudTrackCount = 0;

  /// Whether the folder count ever came back from Drive. A failed listing
  /// keeps the last count but shows "counting" again — a hard-coded 0
  /// read like the folder losing its tracks.
  var _countKnown = false;

  /// Whether the latest count attempt failed. An unanswered listing must
  /// not sit on "counting tracks…" forever: the row says what happened
  /// and offers the retry, instead of looking like an empty folder.
  var _countFailed = false;
  var _counting = false;
  var _clearing = false;

  /// The Drive folder line: the real count from Drive, a retry line for a
  /// listing that did not answer, or the counting state in between.
  String get _folderCountLine {
    final path = DriveService.instance.folderPath;
    if (_countFailed && !_counting) {
      return '$path · could not count — tap refresh';
    }
    if (_countKnown) {
      return '$path · $_cloudTrackCount '
          '${_cloudTrackCount == 1 ? 'track' : 'tracks'}';
    }
    return '$path · counting tracks…';
  }

  Future<void> _openFolderPicker() async {
    final changed = await pushPage<bool>(
      context,
      (_) => const DriveFolderPickerScreen(),
    );
    if (changed == true && mounted) {
      setState(() {
        _countKnown = false;
        _countFailed = false;
      });
      unawaited(_refreshCount());
    }
  }

  Future<void> _switchSavedFolder(DriveSavedFolder folder) async {
    final drive = DriveService.instance;
    if (drive.folderId == folder.id) return;
    await drive.selectFolder(
      DriveFolderMeta(id: folder.id, name: folder.name, createdByMornye: true),
      displayPath: folder.path,
    );
    if (!mounted) return;
    setState(() {
      _countKnown = false;
      _countFailed = false;
    });
    unawaited(_refreshCount());
  }

  Future<void> _resetFolder() async {
    await DriveService.instance.resetToDefaultFolder();
    if (!mounted) return;
    setState(() {
      _countKnown = false;
      _countFailed = false;
    });
    unawaited(_refreshCount());
  }

  @override
  void initState() {
    super.initState();
    unawaited(DriveService.instance.initialize());
    unawaited(ref.read(driveUploadQueueProvider).refreshCounts());
    unawaited(_refreshCount());
    // Every finished push adds a file to the folder; refresh when the
    // queue goes quiet instead of on each progress tick.
    ref.listenManual(driveUploadQueueProvider, (_, _) {
      if (ref.read(driveUploadQueueProvider).current == null) {
        unawaited(_refreshCount());
      }
    });
  }

  Future<void> _refreshCount() async {
    // The folder's own Drive listing is the truth: what the account's
    // Mornye folder holds — uploads from here and files added from the
    // Drive side alike — not just the tracks this app pushed itself. The
    // count runs through ensureFolder, so a folder deleted on Drive is
    // re-found (or recreated) before it is listed; a failed listing
    // shows a retry line instead of pretending the folder is empty.
    if (_counting) return;
    _counting = true;
    try {
      final count = await DriveService.instance.folderTrackCount();
      if (mounted) {
        setState(() {
          _cloudTrackCount = count;
          _countKnown = true;
          _countFailed = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _countKnown = false;
          _countFailed = true;
        });
      }
    } finally {
      _counting = false;
    }
  }

  /// The "clear my phone" flow: every local file whose Drive copy the
  /// account holds, verified one last time, then deleted — the tracks keep
  /// streaming from Drive, the phone keeps the space.
  Future<void> _clearPhone() async {
    if (_clearing) return;
    const cleanup = DrivePhoneCleanup();
    final DriveCleanupPlan plan;
    try {
      plan = await cleanup.plan();
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          content: const Text('Could not read the cloud upload list'),
        );
      }
      return;
    }
    if (!mounted) return;
    if (plan.targets.isEmpty) {
      await showAppDialog<void>(
        context: context,
        builder: (context) => AppAlertDialog(
          title: const Text('Clear my phone'),
          content: Text(
            plan.contentCopies > 0
                ? 'Nothing to clear yet. Files saved through Android\'s '
                      'storage access stay on the device; uploads to Drive '
                      'still count against its storage.'
                : 'Nothing to clear yet. Tracks appear here after they are '
                      'uploaded to Drive and their device copy is still '
                      'around.',
          ),
          actions: [
            AppDialogAction(
              filled: true,
              onPressed: () => Navigator.pop(context),
              child: const Text('Got it'),
            ),
          ],
        ),
      );
      return;
    }
    final confirmed = await showAppConfirmDialog(
      context,
      title: 'Clear my phone',
      message:
          'Delete ${plan.targets.length} local file(s) '
          '(${formatBytes(plan.totalBytes)}) whose copies are on Google '
          'Drive?\n\nThe tracks keep streaming from Drive, and anything '
          'Drive cannot confirm right now stays on the device.',
      confirmLabel: 'Clear',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      final result = await cleanup.clear(plan);
      await _refreshCount();
      if (!mounted) return;
      final kept = result.keptNoCloud + result.contentCopies;
      showAppSnackBar(
        context,
        content: Text(
          result.failed > 0
              ? 'Freed ${formatBytes(result.freedBytes)} · '
                    '${result.deleted} deleted, ${result.failed} failed'
              : 'Freed ${formatBytes(result.freedBytes)} · '
                    '${result.deleted} file(s) deleted'
                    '${kept > 0 ? ', $kept kept (not confirmed on Drive)' : ''}',
        ),
      );
    } catch (error) {
      if (mounted) {
        showAppSnackBar(
          context,
          content: Text('Could not clear the device: $error'),
        );
      }
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _connect() async {
    await DriveService.instance.connect();
    await _refreshCount();
    if (!mounted) return;
    final problem = DriveService.instance.problem;
    if (problem != null) {
      showAppSnackBar(context, content: Text(problem));
    }
  }

  /// Re-reads the account — the retry once the user has fixed what the
  /// problem said (enabling the Drive API in the Google Cloud project,
  /// typically) without signing in all over again.
  Future<void> _refreshAccount() async {
    await DriveService.instance.refreshQuota();
    if (!mounted) return;
    final problem = DriveService.instance.problem;
    if (problem != null) {
      showAppSnackBar(context, content: Text(problem));
    }
  }

  Future<void> _editClientId() async {
    final drive = DriveService.instance;
    final value = await showLinkTextInputDialog(
      context,
      title: 'Google OAuth Client ID',
      label: 'Client ID (Desktop app type)',
      confirmLabel: 'Save',
      initialValue: drive.effectiveClientId,
      hint: '123456789-abcdefg.apps.googleusercontent.com',
      keyboardType: TextInputType.url,
    );
    if (value == null) return;
    await drive.setClientId(value);
    if (mounted && !drive.clientIdConfigured) {
      showAppSnackBar(
        context,
        content: const Text(
          'Client ID saved. Create one in Google Cloud Console as a '
          '"Desktop app" — see the setup guide below.',
        ),
      );
    }
  }

  Future<void> _editClientSecret() async {
    final drive = DriveService.instance;
    final value = await showLinkTextInputDialog(
      context,
      title: 'Google OAuth Client Secret',
      label: 'Client Secret (same client as the ID)',
      confirmLabel: 'Save',
      initialValue: drive.effectiveClientSecret,
      hint: 'GOCSPX-…',
      maxLength: 120,
      keyboardType: TextInputType.url,
    );
    if (value == null) return;
    await drive.setClientSecret(value);
    if (mounted && value.trim().isEmpty) {
      showAppSnackBar(
        context,
        content: const Text(
          'Client Secret cleared. Google requires it to finish the sign-in.',
        ),
      );
    }
  }

  /// The one-time Google Cloud Console steps, on the device that needs
  /// them. The client TYPE is the part that trips people up: only a
  /// "Desktop app" client allows the loopback redirect Mornye signs in
  /// through, on every platform; Android, iOS and Web application clients
  /// are rejected by Google with "Error 400: invalid_request".
  Future<void> _showSetupGuide() async {
    await showAppDialog<void>(
      context: context,
      builder: (context) => AppAlertDialog(
        title: const Text('Client ID setup guide'),
        content: const SingleChildScrollView(
          child: Text(
            'One time, in Google Cloud Console (console.cloud.google.com):\n\n'
            '1. Create a project — any name works.\n'
            '2. APIs & Services → Library → "Google Drive API" → Enable — '
            'without this, sign-in succeeds but every Drive call is '
            'denied.\n'
            '3. APIs & Services → OAuth consent screen → External, and add '
            'your Google account as a test user (Google shows an '
            '"unverified app" warning you can expand and continue past).\n'
            '4. APIs & Services → Credentials → Create credentials → OAuth '
            'client ID → type "Desktop app".\n\n'
            'The type matters: Android, iOS and Web application clients '
            'cannot use Mornye\'s sign-in and Google answers "Access '
            'blocked — Error 400: invalid_request". A Desktop app client '
            'works on Android, iOS, macOS, Windows and Linux alike — no '
            'SHA-1 fingerprint, no redirect registration.\n\n'
            '5. Copy BOTH values the console shows for that client — the '
            'Client ID (ends in apps.googleusercontent.com) and the Client '
            'Secret (starts with GOCSPX-) — into the two entries above, '
            'then Connect Google Drive. Google requires the secret to '
            'finish the sign-in even for Desktop clients; it is an app '
            'identifier, not a password — the console shows it in the '
            'clear, so it is safe to paste here.\n\n'
            'Full guide: docs/GOOGLE_DRIVE.md.',
          ),
        ),
        actions: [
          AppDialogAction(
            filled: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final drive = DriveService.instance;
    final uploads = ref.watch(driveUploadQueueProvider);
    final transfers = ref.watch(driveStreamTransfersProvider);
    return MornyeSettingsTheme(
      child: Scaffold(
        body: CustomScrollView(
          slivers: [
            AppSliverHeader.page(title: 'Cloud Storage'),
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 32),
              sliver: SliverMainAxisGroup(
                slivers: [
                  const SliverToBoxAdapter(
                    child: SettingsSectionHeader(title: 'Google Drive'),
                  ),
                  SliverToBoxAdapter(
                    child: ListenableBuilder(
                      listenable: Listenable.merge([drive, uploads, transfers]),
                      builder: (context, _) =>
                          _group(context, drive, uploads, transfers),
                    ),
                  ),
                  const SliverToBoxAdapter(
                    child: SettingsSectionHeader(title: 'How it works'),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                      child: Text(
                        'Browsing, Library scans and streaming read every '
                        'file of your Drive (a read-only permission); '
                        'uploads write only into the Mornye folder. Upload '
                        'any Library selection from the track menus, and '
                        'finished downloads upload while Auto-push is on — '
                        'every push waits in a queue that survives app '
                        'restarts and retries from the entries above. '
                        'Direct streaming sends new downloads straight '
                        'into Drive instead: the transfer uploads through '
                        'a resumable session in 8 MiB chunks, an '
                        'interruption continues from the bytes Drive '
                        'already confirmed, the staged copy is deleted '
                        'the moment the upload lands, and the track '
                        'streams from Drive — no local audio file is '
                        'kept. Clear my phone deletes local copies whose '
                        'Drive copy verifies, so the tracks keep '
                        'streaming from Drive while the space comes back. '
                        'Signing out keeps the files and the cloud '
                        'library.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _group(
    BuildContext context,
    DriveService drive,
    DriveUploadQueue uploads,
    DriveStreamTransfers transfers,
  ) {
    final connected = drive.connected;
    final account = drive.account;
    final quotaBanner = _quotaWarningBanner(context, account);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (quotaBanner != null) ...[
          quotaBanner,
          const SizedBox(height: 12),
        ],
        SettingsGroup(
          children: [
        if (!connected)
          SettingsItem(
            icon: Icons.cloud_outlined,
            title: 'Connect Google Drive',
            subtitle: drive.problem ?? 'Stream your downloads from any device',
            showDivider: true,
            trailing: drive.busy
                ? const AppLoadingIndicator(size: 18, strokeWidth: 2)
                : null,
            onTap: () => unawaited(_connect()),
          ),
        if (connected)
          SettingsItem(
            icon: Icons.check_circle_outline,
            title: drive.accountEmail?.trim().isNotEmpty == true
                ? drive.accountEmail!
                : 'Google Drive',
            subtitle: drive.busy
                ? 'Connecting…'
                : (drive.problem ?? 'Connected'),
            showDivider: true,
            trailing: drive.busy
                ? const AppLoadingIndicator(size: 18, strokeWidth: 2)
                : null,
            // A signed-in-but-denied account: tap to re-check once the
            // reported problem (the Drive API is off in the Google Cloud
            // project, say) has been fixed on Google's side.
            onTap: drive.problem != null
                ? () => unawaited(_refreshAccount())
                : null,
          ),
        SettingsItem(
          icon: Icons.vpn_key_outlined,
          title: 'Google OAuth Client ID',
          subtitle: drive.effectiveClientId.isNotEmpty
              ? drive.effectiveClientId
              : drive.clientIdConfigured
              ? 'Built-in client ID in use'
              : 'Not set — open the setup guide below',
          onTap: () => unawaited(_editClientId()),
        ),
        SettingsItem(
          icon: Icons.password_outlined,
          title: 'Google OAuth Client Secret',
          subtitle: drive.effectiveClientSecret.isNotEmpty
              ? _maskedSecret(drive.effectiveClientSecret)
              : 'Copy it beside the Client ID — Google requires both',
          onTap: () => unawaited(_editClientSecret()),
        ),
        SettingsItem(
          icon: Icons.menu_book_outlined,
          title: 'Client ID setup guide',
          subtitle: 'Create the OAuth client as a "Desktop app" type',
          showDivider: connected,
          onTap: () => unawaited(_showSetupGuide()),
        ),
        SettingsSwitchItem(
          icon: Icons.cloud_upload_outlined,
          title: 'Auto-push after download',
          subtitle: 'Uploads each finished download to Drive',
          value: drive.autoPushToDrive,
          enabled: connected && !drive.directStreamingDownloads,
          onChanged: connected && !drive.directStreamingDownloads
              ? (value) => unawaited(drive.setAutoPushToDrive(value))
              : null,
        ),
        SettingsSwitchItem(
          icon: Icons.cloud_sync_outlined,
          title: 'Direct streaming downloads',
          subtitle: drive.directStreamingDownloads
              ? 'New downloads go straight to Drive — nothing kept on the '
                    'phone'
              : 'Stream each new download into Drive instead of saving it '
                    'locally',
          value: drive.directStreamingDownloads,
          enabled: connected,
          onChanged: connected
              ? (value) => unawaited(_setDirectStreaming(drive, value))
              : null,
        ),
        if (connected) ...[
          SettingsItem(
            icon: Icons.folder_outlined,
            title: 'Drive folder',
            subtitle: _folderCountLine,
            trailing: IconButton(
              icon: const Icon(Icons.refresh, size: 20),
              tooltip: 'Refresh track count',
              onPressed: _counting ? null : () => unawaited(_refreshCount()),
            ),
            onTap: () => unawaited(_openFolderPicker()),
          ),
          if (drive.hasCustomFolder)
            SettingsItem(
              icon: Icons.restore_outlined,
              title: 'Reset to default folder',
              subtitle: 'Switch new uploads back to $driveFolderName',
              onTap: () => unawaited(_resetFolder()),
            ),
          if (drive.savedFolders.length > 1)
            for (final saved in drive.savedFolders)
              if (saved.id != drive.folderId)
                SettingsItem(
                  icon: Icons.history_outlined,
                  title: saved.name,
                  subtitle: '${saved.path} · tap to switch',
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Remove from saved list',
                    onPressed: () =>
                        unawaited(drive.removeSavedFolder(saved.id)),
                  ),
                  onTap: () => unawaited(_switchSavedFolder(saved)),
                ),
          SettingsItem(
            icon: Icons.storage_outlined,
            title: 'Drive storage',
            subtitle: _storageLine(account),
          ),
          if (transfers.active.isNotEmpty)
            SettingsItem(
              icon: Icons.cloud_sync,
              title: 'Streaming to Drive',
              subtitle: _driveStreamLine(transfers),
              showDivider: transfers.failedCount > 0,
            ),
          if (transfers.failedCount > 0)
            SettingsItem(
              icon: Icons.refresh,
              title: 'Interrupted direct transfers',
              subtitle:
                  transfers.lastError ??
                  'The last direct streaming transfer was interrupted',
            ),
          if (uploads.current != null)
            SettingsItem(
              icon: Icons.sync,
              title: 'Uploading',
              subtitle: _progressLine(uploads),
              showDivider: uploads.failedCount > 0,
            ),
          if (uploads.pendingCount > 0 && uploads.current == null)
            SettingsItem(
              icon: Icons.schedule,
              title: 'Upload queue',
              subtitle: uploads.nextFileName != null
                  ? '${uploads.pendingCount} waiting — next: '
                        '${uploads.nextFileName} — tap to try again now'
                  : '${uploads.pendingCount} waiting — tap to try again now',
              onTap: () => unawaited(uploads.retryFailed()),
            ),
          if (uploads.failedCount > 0)
            SettingsItem(
              icon: Icons.refresh,
              title: 'Retry failed uploads',
              subtitle: uploads.lastError ?? 'The last upload failed',
              onTap: () => unawaited(uploads.retryFailed()),
            ),
          SettingsItem(
            icon: Icons.phone_android_outlined,
            title: 'Clear my phone',
            subtitle: _cloudTrackCount > 0
                ? 'Delete local copies that are on Drive'
                : 'Free space once tracks are uploaded',
            showDivider: true,
            trailing: _clearing
                ? const AppLoadingIndicator(size: 18, strokeWidth: 2)
                : null,
            onTap: _clearing ? null : () => unawaited(_clearPhone()),
          ),
          SettingsItem(
            icon: Icons.link_off,
            title: 'Disconnect',
            subtitle: 'Keeps the Drive files and the cloud library',
            showDivider: false,
            onTap: () => unawaited(drive.disconnect()),
          ),
        ],
      ],
        ),
      ],
    );
  }

  Widget? _quotaWarningBanner(BuildContext context, DriveAccount? account) {
    final used = account?.storageUsed;
    final limit = account?.storageLimit;
    if (used == null || limit == null || limit <= 0) return null;
    final ratio = used / limit;
    if (ratio < 0.90) return null;
    final critical = ratio >= 0.95;
    final remaining = limit - used > 0 ? limit - used : 0;
    final scheme = Theme.of(context).colorScheme;
    final bg = critical
        ? scheme.errorContainer
        : scheme.tertiaryContainer;
    final fg = critical
        ? scheme.onErrorContainer
        : scheme.onTertiaryContainer;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            critical ? Icons.error_outline : Icons.warning_amber_rounded,
            color: fg,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              critical
                  ? 'Google Drive is almost full (${(ratio * 100).toStringAsFixed(1)}% used — '
                        '${formatBytes(remaining)} left). Free space before '
                        'uploading more FLAC tracks.'
                  : 'Google Drive storage is running low '
                        '(${(ratio * 100).toStringAsFixed(1)}% used — '
                        '${formatBytes(remaining)} left).',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }

  static String _maskedSecret(String secret) {
    if (secret.length < 12) return '••••••';
    return '${secret.substring(0, 6)}••••${secret.substring(secret.length - 4)}';
  }

  static String _storageLine(DriveAccount? account) {
    final used = account?.storageUsed;
    final limit = account?.storageLimit;
    if (used == null) return '—';
    if (limit == null || limit <= 0) {
      return '${formatBytes(used)} used';
    }
    final percent = (100 * used / limit).clamp(0, 100).toStringAsFixed(1);
    return '${formatBytes(used)} of ${formatBytes(limit)} · $percent%';
  }

  /// Enabling direct streaming takes over the download destination —
  /// a confirmation first, because downloads that always went to the
  /// phone's storage start landing in Drive instead.
  Future<void> _setDirectStreaming(DriveService drive, bool value) async {
    if (!value) {
      await drive.setDirectStreamingDownloads(false);
      return;
    }
    final proceed = await showAppConfirmDialog(
      context,
      title: 'Stream downloads to Google Drive?',
      message:
          'New downloads transfer straight into the Mornye folder on '
          'Drive — the audio is never kept on this device, plays back '
          'from the cloud, and an interrupted transfer continues from '
          'where Drive confirmed the bytes. Existing downloads and the '
          'local download folder are untouched.',
      confirmLabel: 'Stream to Drive',
      cancelLabel: 'Not now',
    );
    if (!proceed || !mounted) return;
    await drive.setDirectStreamingDownloads(true);
  }

  static String _formatSpeedEta(double? bytesPerSec, Duration? eta) {
    if (bytesPerSec == null || bytesPerSec <= 0) return '';
    final speed = '${formatBytes(bytesPerSec.round())}/s';
    if (eta == null) return ' · $speed';
    final totalSecs = eta.inSeconds;
    final etaText = totalSecs >= 60
        ? '${totalSecs ~/ 60}m ${totalSecs % 60}s left'
        : '${totalSecs}s left';
    return ' · $speed · $etaText';
  }

  static String _driveStreamLine(DriveStreamTransfers transfers) {
    final active = transfers.active.entries.toList();
    if (active.isEmpty) return 'No transfer';
    final firstEntry = active.first;
    final first = firstEntry.value;
    final prefix = active.length > 1 ? '${active.length} transfers — ' : '';
    if (first.total <= 0) {
      return '$prefix${first.fileName}';
    }
    final percent = (100 * first.sent / first.total).clamp(0, 100);
    final rate = _formatSpeedEta(
      transfers.speedFor(firstEntry.key),
      transfers.etaFor(firstEntry.key),
    );
    return '$prefix${first.fileName} • ${formatBytes(first.sent)} / '
        '${formatBytes(first.total)} (${percent.toStringAsFixed(0)}%)$rate';
  }

  static String _progressLine(DriveUploadQueue uploads) {
    final progress = uploads.currentProgress;
    final name = uploads.current?.fileName;
    final title = name != null && name.trim().isNotEmpty ? name : 'A track';
    if (progress == null || progress.total <= 0) {
      return title;
    }
    final percent = (100 * progress.sent / progress.total).clamp(0, 100);
    final rate = _formatSpeedEta(uploads.currentBytesPerSecond, uploads.currentEta);
    return '$title · ${formatBytes(progress.sent)} / '
        '${formatBytes(progress.total)} (${percent.toStringAsFixed(0)}%)$rate';
  }
}
