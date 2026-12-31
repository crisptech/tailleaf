import 'package:material_ui/material_ui.dart';

import '../editor/markdown_controller.dart';

/// Every colour in the app. A test checks that each text colour has a contrast of
/// at least 4.5:1 on each surface it is used on.
@immutable
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.page,
    required this.side,
    required this.field,
    required this.hover,
    required this.selected,
    required this.line,
    required this.ink,
    required this.quiet,
    required this.accent,
    required this.onAccent,
    required this.warning,
    required this.selection,
  });

  static const light = Palette(
    page: Color(0xFFFFFFFF),
    side: Color(0xFFF1F4F1),
    field: Color(0xFFE4E9E4),
    hover: Color(0xFFE8EDE8),
    selected: Color(0xFFD5E5DB),
    line: Color(0xFFDCE2DC),
    ink: Color(0xFF17201B),
    quiet: Color(0xFF515E56),
    accent: Color(0xFF17694F),
    onAccent: Color(0xFFFFFFFF),
    warning: Color(0xFFA33A1E),
    selection: Color(0xFFBFE0D0),
  );

  static const dark = Palette(
    page: Color(0xFF141816),
    side: Color(0xFF1B211E),
    field: Color(0xFF28302C),
    hover: Color(0xFF232A26),
    selected: Color(0xFF2B4438),
    line: Color(0xFF2C3530),
    ink: Color(0xFFE4EAE6),
    quiet: Color(0xFFA3B1A8),
    accent: Color(0xFF74CDAB),
    onAccent: Color(0xFF08251A),
    warning: Color(0xFFF09A7C),
    selection: Color(0xFF2F5C4A),
  );

  /// The editor.
  final Color page;

  /// The note list.
  final Color side;
  final Color field;
  final Color hover;
  final Color selected;
  final Color line;

  /// Around what lies above the page.
  Color get edge => Color.lerp(line, quiet, 0.35)!;
  final Color ink;
  final Color quiet;
  final Color accent;
  final Color onAccent;
  final Color warning;

  /// Behind selected text.
  final Color selection;

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => other == null || t < 0.5 ? this : other;
}

/// Text sizes. There are only these four outside the editor.
abstract final class Type {
  static const heading = TextStyle(fontSize: 20, height: 1.3, fontWeight: FontWeight.w600);
  static const body = TextStyle(fontSize: 14, height: 1.4);
  static const strong = TextStyle(fontSize: 14, height: 1.4, fontWeight: FontWeight.w600);
  static const small = TextStyle(fontSize: 12.5, height: 1.4);
  static const editor = TextStyle(fontSize: 16, height: 1.6);
}

ThemeData themeFor(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final p = dark ? Palette.dark : Palette.light;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: p.accent,
    onPrimary: p.onAccent,
    secondary: p.accent,
    onSecondary: p.onAccent,
    error: p.warning,
    onError: p.page,
    surface: p.page,
    onSurface: p.ink,
    onSurfaceVariant: p.quiet,
    outline: p.line,
    outlineVariant: p.line,
    surfaceTint: Colors.transparent,
    secondaryContainer: p.selected,
    onSecondaryContainer: p.ink,
    inverseSurface: p.ink,
    onInverseSurface: p.page,
    inversePrimary: dark ? Palette.light.accent : Palette.dark.accent,
  );
  const corner = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(6)));
  // Where the Tab key is.
  WidgetStateProperty<BorderSide?> ring(Color color, [BorderSide? otherwise]) =>
      WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.focused)
          ? BorderSide(color: color, width: 2)
          : otherwise);
  final base = ThemeData(
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.page,
    canvasColor: p.page,
    dividerColor: p.line,
    splashFactory: NoSplash.splashFactory,
    visualDensity: VisualDensity.standard,
    fontFamilyFallback: const ['Segoe UI', 'Roboto', 'Segoe UI Emoji'],
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.accent,
      selectionColor: p.selection,
      selectionHandleColor: p.accent,
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      decoration: ShapeDecoration(color: p.ink, shape: corner),
      textStyle: Type.small.copyWith(color: p.page),
    ),
    iconTheme: IconThemeData(color: p.quiet, size: 20),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: corner, textStyle: Type.strong)
          .copyWith(side: ring(p.ink)),
    ),
    iconButtonTheme: IconButtonThemeData(style: ButtonStyle(side: ring(p.accent))),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: corner,
        textStyle: Type.strong,
        foregroundColor: p.ink,
      ).copyWith(side: ring(p.accent, BorderSide(color: p.line))),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: corner, textStyle: Type.strong)
          .copyWith(side: ring(p.accent)),
    ),
    dialogTheme: DialogThemeData(
      // A shadow does not show on a dark page, so there they are lighter and have an edge.
      backgroundColor: dark ? p.side : p.page,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(10)),
        side: dark ? BorderSide(color: p.edge) : BorderSide.none,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(color: dark ? p.field : p.page, shape: corner),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? p.onAccent : p.quiet),
      trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? Colors.transparent : p.quiet),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.ink,
      contentTextStyle: Type.body.copyWith(color: p.page),
      actionTextColor: dark ? Palette.light.accent : Palette.dark.accent,
      shape: corner,
    ),
    extensions: [
      p,
      MarkdownStyles(
        marker: p.quiet,
        accent: p.accent,
        quote: p.quiet,
        codeBackground: p.side,
        onAccent: p.onAccent,
        line: p.line,
      ),
    ],
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: p.ink, displayColor: p.ink),
  );
}
