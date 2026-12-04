import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:mornye/providers/drive_upload_provider.dart';
import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/services/history_database.dart';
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

  @override
  void initState() {
    super.initState();
    unawaited(DriveService.instance.initialize());
    unawaited(ref.read(driveUploadQueueProvider).refreshCounts());
    unawaited(_refreshCount());
  }

  Future<void> _refreshCount() async {
    try {
      final count = await HistoryDatabase.instance.countCloudTracks();
      if (mounted) {
        setState(() => _cloudTrackCount = count);
      }
    } catch (_) {}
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
                      listenable: Listenable.merge([drive, uploads]),
                      builder: (context, _) => _group(context, drive, uploads),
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
                        'uploads write only into the Mornye folder. Finished '
                        'downloads upload while Auto-push is on, retried '
                        'across restarts. A track whose device copy is gone '
                        'plays straight from Drive through the same private '
                        'stream the NAS sources use; the Library filter '
                        'Cloud lists every track the account holds. Signing '
                        'out keeps the files and the cloud library.',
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
  ) {
    final connected = drive.connected;
    final account = drive.account;
    return SettingsGroup(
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
          enabled: connected,
          onChanged: connected
              ? (value) => unawaited(drive.setAutoPushToDrive(value))
              : null,
        ),
        if (connected) ...[
          SettingsItem(
            icon: Icons.folder_outlined,
            title: 'Drive folder',
            subtitle: 'Mornye · $_cloudTrackCount tracks',
          ),
          SettingsItem(
            icon: Icons.storage_outlined,
            title: 'Drive storage',
            subtitle: _storageLine(account),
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
              subtitle: '${uploads.pendingCount} waiting',
            ),
          if (uploads.failedCount > 0)
            SettingsItem(
              icon: Icons.refresh,
              title: 'Retry failed uploads',
              subtitle: uploads.lastError ?? 'The last upload failed',
              onTap: () => unawaited(uploads.retryFailed()),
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

  static String _progressLine(DriveUploadQueue uploads) {
    final progress = uploads.currentProgress;
    final name = uploads.current?.fileName;
    final title = name != null && name.trim().isNotEmpty ? name : 'A track';
    if (progress == null || progress.total <= 0) {
      return title;
    }
    final percent = (100 * progress.sent / progress.total).clamp(0, 100);
    return '$title · ${formatBytes(progress.sent)} / '
        '${formatBytes(progress.total)} (${percent.toStringAsFixed(0)}%)';
  }
}
