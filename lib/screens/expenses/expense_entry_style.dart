import 'package:flutter/material.dart';

abstract final class ExpenseEntryStyle {
  static const expense = Color(0xFFCB2839);
  static const income = Color(0xFF18734A);
  static const quick = Color(0xFF08695D);
  static const quickSurface = Color(0xFFE1F5ED);
  static const scan = Color(0xFF175993);
  static const canvas = Color(0xFFF3F6FB);

  static Color tint(Color accent, Color surface, [double opacity = .10]) =>
      Color.alphaBlend(accent.withValues(alpha: opacity), surface);

  static Color ink(Color accent, ColorScheme colors) =>
      colors.brightness == Brightness.dark
      ? Color.lerp(accent, colors.onSurface, .55)!
      : accent;

  static OutlineInputBorder fieldBorder(ColorScheme colors) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: colors.outlineVariant),
      );

  static InputDecorationThemeData fields(ColorScheme colors, Color accent) {
    final border = fieldBorder(colors);
    return InputDecorationThemeData(
      filled: true,
      fillColor: colors.surface,
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: BorderSide(color: ink(accent, colors), width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    );
  }
}

class ExpenseSheetHeader extends StatelessWidget {
  const ExpenseSheetHeader({
    super.key,
    required this.title,
    required this.icon,
    required this.closeTooltip,
  });

  final String title;
  final IconData icon;
  final String closeTooltip;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const accent = ExpenseEntryStyle.expense;
    final foreground = ExpenseEntryStyle.ink(accent, colors);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            ExpenseEntryStyle.tint(accent, colors.surface, .05),
            ExpenseEntryStyle.tint(accent, colors.surface, .14),
          ],
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ListTile(
        leading: CircleAvatar(
          radius: 16,
          backgroundColor: ExpenseEntryStyle.tint(accent, colors.surface, .17),
          foregroundColor: foreground,
          child: Icon(icon, size: 18),
        ),
        title: Text(
          title,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        trailing: IconButton(
          tooltip: closeTooltip,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
        ),
      ),
    );
  }
}
