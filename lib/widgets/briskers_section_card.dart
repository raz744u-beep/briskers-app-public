import 'package:flutter/material.dart';

import '../core/briskers_colors.dart';

/// Shared Briskers section surface with a compact gradient header.
class BriskersSectionCard extends StatelessWidget {
  const BriskersSectionCard({
    super.key,
    required this.title,
    this.icon,
    required this.child,
    this.action,
    this.onToggle,
    this.expanded = true,
    this.margin = EdgeInsets.zero,
    this.titleMaxLines = 1,
    this.headerGradient = BriskersColors.blueHeader,
    this.headerForeground = Colors.white,
    this.surfaceColor = BriskersColors.surface,
    this.headerHeight = 56,
    this.titleFontSize = 16,
  });

  final String title;
  final IconData? icon;
  final Widget child;
  final Widget? action;
  final VoidCallback? onToggle;
  final bool expanded;
  final EdgeInsetsGeometry margin;
  final int titleMaxLines;
  final Gradient headerGradient;
  final Color headerForeground;
  final Color surfaceColor;
  final double headerHeight;
  final double titleFontSize;

  @override
  Widget build(BuildContext context) => Card(
    margin: margin,
    color: surfaceColor,
    surfaceTintColor: Colors.transparent,
    elevation: 1,
    shadowColor: BriskersColors.secondaryText.withValues(alpha: 0.18),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    clipBehavior: Clip.antiAlias,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: onToggle == null ? null : expanded,
          child: InkWell(
            onTap: onToggle,
            splashColor: headerForeground.withValues(alpha: 0.24),
            highlightColor: headerForeground.withValues(alpha: 0.10),
            child: Ink(
              decoration: BoxDecoration(gradient: headerGradient),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: headerHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) => Row(
                      children: [
                        if (icon != null) ...[
                          Icon(icon, color: headerForeground, size: 22),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Text(
                            title,
                            maxLines: titleMaxLines,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: headerForeground,
                              fontSize: titleFontSize,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (action != null) ...[
                          const SizedBox(width: 4),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth / 2,
                            ),
                            child: action!,
                          ),
                        ],
                        if (onToggle != null)
                          IconButton(
                            onPressed: onToggle,
                            tooltip:
                                '${expanded ? 'Collapse' : 'Expand'} $title',
                            color: headerForeground,
                            icon: Icon(
                              expanded ? Icons.expand_less : Icons.expand_more,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (expanded) child,
      ],
    ),
  );
}
