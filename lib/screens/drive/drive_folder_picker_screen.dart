import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:mornye/services/drive/drive_api.dart';
import 'package:mornye/services/drive/drive_service.dart';
import 'package:mornye/widgets/app_loading_indicator.dart';
import 'package:mornye/widgets/app_sliver_header.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/desktop/link_text_input_dialog.dart';
import 'package:mornye/widgets/settings_group.dart';

class _FolderCrumb {
  const _FolderCrumb({this.meta, required this.label});

  /// Null for Drive root (`My Drive`).
  final DriveFolderMeta? meta;
  final String label;
}

/// In-app Google Drive folder browser for choosing or creating the active
/// upload folder while respecting `drive.file` + `drive.readonly` scopes:
/// any folder can be browsed, Mornye-managed folders can be selected directly,
/// and new Mornye-managed folders can be created at any location.
class DriveFolderPickerScreen extends StatefulWidget {
  const DriveFolderPickerScreen({super.key});

  @override
  State<DriveFolderPickerScreen> createState() =>
      _DriveFolderPickerScreenState();
}

class _DriveFolderPickerScreenState extends State<DriveFolderPickerScreen> {
  final List<_FolderCrumb> _stack = const [
    _FolderCrumb(label: 'My Drive'),
  ].toList();

  List<DriveFolderMeta> _folders = const [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  _FolderCrumb get _current => _stack.last;

  String get _currentPath => _stack
      .skip(1)
      .map((crumb) => crumb.label)
      .where((label) => label.isNotEmpty)
      .join(' / ');

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final folders = await DriveService.instance.listFolders(
        parentId: _current.meta?.id,
      );
      if (!mounted) return;
      setState(() {
        _folders = folders;
        _loading = false;
      });
    } on DriveApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load Drive folders — $error';
        _loading = false;
      });
    }
  }

  void _openFolder(DriveFolderMeta folder) {
    setState(() {
      _stack.add(_FolderCrumb(meta: folder, label: folder.name));
    });
    unawaited(_load());
  }

  void _jumpTo(int index) {
    if (index < 0 || index >= _stack.length - 1) return;
    setState(() {
      _stack.removeRange(index + 1, _stack.length);
    });
    unawaited(_load());
  }

  Future<void> _selectFolder(DriveFolderMeta folder, String path) async {
    setState(() => _busy = true);
    try {
      await DriveService.instance.selectFolder(folder, displayPath: path);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on DriveApiException catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnackBar(context, content: Text(error.message));
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnackBar(
        context,
        content: Text('Could not select folder — $error'),
      );
    }
  }

  Future<void> _createFolderHere() async {
    final name = await showLinkTextInputDialog(
      context,
      title: 'New Google Drive folder',
      label: 'Folder name',
      confirmLabel: 'Create & use',
      initialValue: driveFolderName,
      hint: 'Mornye',
    );
    if (name == null || name.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      await DriveService.instance.createAndSelectFolder(
        name,
        parentId: _current.meta?.id,
        parentPath: _currentPath,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on DriveApiException catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnackBar(context, content: Text(error.message));
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      showAppSnackBar(
        context,
        content: Text('Could not create folder — $error'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeId = DriveService.instance.folderId;
    final currentMeta = _current.meta;
    final canSelectCurrent = currentMeta != null && currentMeta.createdByMornye;
    final theme = Theme.of(context);

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          const AppSliverHeader.page(title: 'Choose Drive folder'),
          SliverToBoxAdapter(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  for (var i = 0; i < _stack.length; i++) ...[
                    if (i > 0)
                      Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ActionChip(
                      label: Text(_stack[i].label),
                      onPressed: _busy || i == _stack.length - 1
                          ? null
                          : () => _jumpTo(i),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: AppLoadingIndicator()),
            )
          else if (_error != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 12),
                      FilledButton.tonal(
                        onPressed: () => unawaited(_load()),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (_folders.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'No subfolders here yet. Create a folder below to store '
                    'new uploads here.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            )
          else
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SettingsGroup(
                  children: [
                    for (var i = 0; i < _folders.length; i++)
                      _folderRow(_folders[i], activeId, i < _folders.length - 1),
                  ],
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
              child: Text(
                'Google Drive allows uploads only into folders Mornye creates '
                '(drive.file scope). Existing folders remain browsable, and '
                'you can create a new upload folder inside any of them. '
                'Previously uploaded tracks keep streaming from their old '
                'folders.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              if (canSelectCurrent) ...[
                Expanded(
                  child: FilledButton(
                    onPressed: _busy
                        ? null
                        : () => unawaited(
                            _selectFolder(currentMeta, _currentPath),
                          ),
                    child: const Text('Use this folder'),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: canSelectCurrent
                    ? FilledButton.tonalIcon(
                        onPressed: _busy
                            ? null
                            : () => unawaited(_createFolderHere()),
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: const Text('New subfolder'),
                      )
                    : FilledButton.icon(
                        onPressed: _busy
                            ? null
                            : () => unawaited(_createFolderHere()),
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: const Text('Create folder here'),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _folderRow(DriveFolderMeta folder, String? activeId, bool divider) {
    final isActive = folder.id == activeId;
    final path = _currentPath.isEmpty
        ? folder.name
        : '$_currentPath / ${folder.name}';
    final subtitle = isActive
        ? 'Active upload folder'
        : folder.createdByMornye
        ? 'Mornye folder — tap to open'
        : 'Tap to open';
    return SettingsItem(
      icon: isActive
          ? Icons.folder_special_outlined
          : folder.createdByMornye
          ? Icons.folder_outlined
          : Icons.folder_open_outlined,
      title: folder.name,
      subtitle: subtitle,
      showDivider: divider,
      trailing: folder.createdByMornye && !isActive
          ? TextButton(
              onPressed: _busy ? null : () => unawaited(_selectFolder(folder, path)),
              child: const Text('Use'),
            )
          : null,
      onTap: _busy ? null : () => _openFolder(folder),
    );
  }
}
