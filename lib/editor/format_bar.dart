import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import 'markdown_controller.dart';
import 'markdown_parser.dart';

/// Formatting for a keyboard without Ctrl. Sits right above it.
class FormatBar extends StatelessWidget {
  const FormatBar({super.key, required this.controller, this.onPicture});

  final MarkdownController controller;

  /// Lets the owner choose pictures for the note.
  final VoidCallback? onPicture;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Counts as part of the text, so touching it keeps the keyboard open.
    return TextFieldTapRegion(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: p.side,
          border: Border(top: BorderSide(color: p.line)),
        ),
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final kind = controller.lineKind;
            Widget button(String name, IconData icon, bool on, VoidCallback press) => Expanded(
                  child: IconButton(
                    onPressed: press,
                    isSelected: on,
                    tooltip: name,
                    color: on ? p.accent : p.quiet,
                    icon: Icon(icon, size: 22),
                  ),
                );
            return Row(
              children: [
                button('Heading', Icons.title, kind == LineKind.heading,
                    () => controller.toggleLines(LineKind.heading)),
                button('Bold', Icons.format_bold, controller.marks(Mark.bold),
                    () => controller.toggleMark(Mark.bold)),
                button('Italic', Icons.format_italic, controller.marks(Mark.italic),
                    () => controller.toggleMark(Mark.italic)),
                button('List', Icons.format_list_bulleted, kind == LineKind.bullet,
                    () => controller.toggleLines(LineKind.bullet)),
                button('Tick box', Icons.check_box_outlined, kind == LineKind.task,
                    () => controller.toggleLines(LineKind.task)),
                if (onPicture case final add?)
                  button('Add picture', Icons.image_outlined, false, add),
              ],
            );
          },
        ),
      ),
    );
  }
}
