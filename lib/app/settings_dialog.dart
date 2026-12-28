import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../update/version.dart';
import '../vault/note_store.dart';
import 'device.dart' as device;
import 'settings.dart';
import 'update_bar.dart';

class SettingsDialog extends StatelessWidget {
  const SettingsDialog({
    super.key,
    required this.settings,
    required this.sync,
    required this.onUpdate,
    required this.onFolder,
    required this.onDeleted,
  });

  final Settings settings;
  final SyncControl? sync;
  final InstallUpdate onUpdate;
  final ValueChanged<String> onFolder;

  /// Shows the deleted notes.
  final VoidCallback onDeleted;

  void _look(String? folder) {
    settings.updateFolder = folder;
    sync?.setUpdateFolder(folder);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: ListenableBuilder(
          listenable: settings,
          builder: (context, _) => SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Settings', style: Type.heading.copyWith(color: p.ink)),
                const SizedBox(height: 20),
                const Text('Theme', style: Type.strong),
                const SizedBox(height: 8),
                SegmentedButton<ThemeMode>(
                  showSelectedIcon: false,
                  style: SegmentedButton.styleFrom(
                    textStyle: Type.body,
                    side: BorderSide(color: p.line),
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.all(Radius.circular(6)),
                    ),
                  ),
                  segments: const [
                    ButtonSegment(value: ThemeMode.system, label: Text('Auto')),
                    ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                    ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                  ],
                  selected: {settings.theme},
                  onSelectionChanged: (choice) => settings.theme = choice.single,
                ),
                if (Platform.isWindows) ...[
                  const SizedBox(height: 24),
                  const Text('Notes folder', style: Type.strong),
                  const SizedBox(height: 4),
                  SelectableText(settings.folder, style: Type.body.copyWith(color: p.quiet)),
                  const SizedBox(height: 4),
                  Text(
                    'Each note is a Markdown file here. Choosing another folder moves nothing.',
                    style: Type.small.copyWith(color: p.quiet),
                  ),
                  const SizedBox(height: 8),
                  FutureBuilder(
                    future: device.isEncrypted(settings.folder),
                    builder: (context, encrypted) => encrypted.data == null
                        ? const SizedBox.shrink()
                        : Text(
                            encrypted.data!
                                ? 'This drive is encrypted by Windows.'
                                : 'This drive is not encrypted. Whoever gets the disk can read the notes. '
                                    'Turn on device encryption in the Windows settings to prevent that.',
                            style: Type.small
                                .copyWith(color: encrypted.data! ? p.quiet : p.warning),
                          ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: () => chooseFolder(settings.folder, onFolder),
                    child: const Text('Choose folder'),
                  ),
                ],
                if (Platform.isWindows) ...[
                  const SizedBox(height: 24),
                  MergeSemantics(
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Keep running when closed', style: Type.strong),
                              const SizedBox(height: 4),
                              Text(
                                'Notes go on syncing. Tailleaf is then the leaf next to the clock, '
                                'where you can also quit it.',
                                style: Type.small.copyWith(color: p.quiet),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        Switch(value: settings.tray, onChanged: (on) => settings.tray = on),
                      ],
                    ),
                  ),
                ],
                if (sync case final sync?) ...[
                  const SizedBox(height: 24),
                  const Text('Updates', style: Type.strong),
                  const SizedBox(height: 4),
                  UpdateBar(
                    sync: sync,
                    onUpdate: onUpdate,
                    none: Text('You have version $appVersion. No newer one was found.',
                        style: Type.body.copyWith(color: p.quiet)),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    settings.updateFolder == null
                        ? 'New versions come from a paired computer.'
                        : 'New versions come from this folder, and paired devices get them from here:\n'
                            '${settings.updateFolder}',
                    style: Type.small.copyWith(color: p.quiet),
                  ),
                  if (Platform.isWindows) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: () => chooseFolder(settings.updateFolder ?? settings.folder, _look),
                          child: const Text('Choose folder for updates'),
                        ),
                        if (settings.updateFolder != null)
                          TextButton(onPressed: () => _look(null), child: const Text('Use no folder')),
                      ],
                    ),
                  ],
                ],
                const SizedBox(height: 24),
                OutlinedButton(onPressed: onDeleted, child: const Text('Show deleted notes')),
                const SizedBox(height: 24),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Done'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> chooseFolder(String current, ValueChanged<String> onFolder) async {
  final folder = await getDirectoryPath(
    initialDirectory: Directory(current).existsSync() ? current : null,
    confirmButtonText: 'Use this folder',
  );
  if (folder != null) onFolder(folder);
}
