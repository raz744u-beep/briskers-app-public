import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';

/// The white report card used across Owner Reports.
class OwnerReportPanel extends StatelessWidget {
  const OwnerReportPanel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: BriskersColors.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: const Color(0xFFE1E8F4)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x11052749),
          blurRadius: 4,
          offset: Offset(0, 2),
        ),
      ],
    ),
    child: Material(color: Colors.transparent, child: child),
  );
}
