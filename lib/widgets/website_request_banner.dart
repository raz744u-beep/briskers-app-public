import 'package:flutter/material.dart';

import '../core/briskers_i18n.dart';

class WebsiteRequestBanner extends StatelessWidget {
  const WebsiteRequestBanner({super.key, required this.child});

  static final action = ValueNotifier<VoidCallback?>(null);
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        ValueListenableBuilder<VoidCallback?>(
          valueListenable: action,
          builder: (context, open, _) {
            if (open == null) return const SizedBox.shrink();
            final colors = Theme.of(context).colorScheme;
            return Positioned(
              top: MediaQuery.paddingOf(context).top + 8,
              left: 12,
              right: 12,
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: -1.5, end: 0),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 250),
                curve: Curves.easeOutCubic,
                builder: (context, offset, banner) => FractionalTranslation(
                  translation: Offset(0, offset),
                  child: banner,
                ),
                child: Material(
                  elevation: 4,
                  borderRadius: BorderRadius.circular(14),
                  color: colors.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                    child: Row(
                      children: [
                        Icon(Icons.notifications_active_outlined,
                            color: colors.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              tr('websiteAppointmentAlertNew'),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: colors.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ),
                        FilledButton(
                          onPressed: open,
                          child: Text(tr('websiteAppointmentAlertView')),
                        ),
                        Semantics(
                          label: MaterialLocalizations.of(context).closeButtonTooltip,
                          child: IconButton(
                            onPressed: () => action.value = null,
                            icon: const Icon(Icons.close),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
