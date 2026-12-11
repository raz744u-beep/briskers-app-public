import 'package:flutter/material.dart';

class BriskersColors {
  const BriskersColors._();

  static const blueHeader = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [Color(0xFF31A9D9), Color(0xFF2075BC), Color(0xFF174B92)],
  );
  static const ownerAttentionSurface = Color(0xFFFFF1F2);
  static const ownerAttentionHeader = LinearGradient(
    colors: [Color(0xFFFFE4E7), Color(0xFFF8BCC5)],
  );
  static const ownerActivitySurface = Color(0xFFEFF6FF);
  static const ownerActivityHeader = LinearGradient(
    colors: [Color(0xFFDBEDFF), Color(0xFFB8D8F8)],
  );
  static const ownerFinanceSurface = Color(0xFFEFFAF3);
  static const ownerFinanceHeader = LinearGradient(
    colors: [Color(0xFFDAF2E3), Color(0xFFB5E1C9)],
  );
  static const ownerRecentHeader = LinearGradient(
    colors: [Color(0xFFF3F5FA), Color(0xFFD6DFEF)],
  );
  static const ownerDashboardLink = Color(0xFF374151);
  static const surface = Color(0xFFFFFFFF);
  static const text = Color(0xFF17202A);
  static const secondaryText = Color(0xFF667085);
  static const divider = Color(0xFFE2E8F0);

  static const confirm = Color(0xFF008F83);
  static const destructive = Color(0xFFB91C1C);

  // Selected curved tabs, in display order.
  static const tabBlue = Color(0xFF2479C6);
  static const tabGreen = Color(0xFF176B40);
  static const tabPurple = Color(0xFF6942A2);
  static const tabGray = Color(0xFF697586);

  // Main navigation.
  static const today = Color(0xFF3949AB);
  static const actionBlue = Color(0xFF3B82F6);
  static const customers = actionBlue;
  static const customersPage = Color(0xFFA34800);
  // Approved darker blue for Customer and Vehicle save actions; do not use
  // Material's generic primary color for these forms.
  static const customerSave = Color(0xFF18529A);
  static const schedule = appointments;
  static const jobs = Color(0xFF00897B);
  static const more = Color(0xFF607D8B);

  // Permanent workflow colors used throughout Briskers.
  static const appointments = Color(0xFF1976D2);
  static const estimates = Color(0xFF7E57C2);
  static const estimateAction = Color(0xFF6942A2);
  static const invoices = Color(0xFF2E7D32);
  static const vehicles = Color(0xFFEF6C00);
  static const notes = Color(0xFFD99A00);

  static const expenses = Color(0xFFEF4444);
  static const reports = Color(0xFF3949AB);
  static const chat = Color(0xFF00838F);
  static const settings = Color(0xFF5E35B1);
}

/// The optional appearance accent for the current navigation destination.
class BriskersPageAccent extends InheritedWidget {
  const BriskersPageAccent({
    super.key,
    required this.color,
    required super.child,
  });

  final Color? color;

  static Color? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BriskersPageAccent>()?.color;

  @override
  bool updateShouldNotify(BriskersPageAccent oldWidget) =>
      color != oldWidget.color;
}
