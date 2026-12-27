import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import 'device.dart' as device;
import 'settings.dart';

class SettingsDialog extends StatelessWidget {
  const SettingsDialog({
    super.key,
    required this.settings,
    required this.onFolder,
    required this.onDeleted,
  });

  final Settings settings;
  final ValueChanged<String> onFolder;

  /// Shows the deleted notes.
  final VoidCallback onDeleted;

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
