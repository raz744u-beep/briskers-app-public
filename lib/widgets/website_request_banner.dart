import 'package:flutter/material.dart';

import '../core/briskers_i18n.dart';

class WebsiteRequestBanner extends StatelessWidget {
  const WebsiteRequestBanner({super.key, required this.child});

  static final action = ValueNotifier<VoidCallback?>(null);
  static String titleKey = 'websiteAppointmentAlertNew';
  static VoidCallback? onDismiss;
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
            const amber = Color(0xFFFFC247);
            const ink = Color(0xFF282013);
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
                  elevation: 8,
                  borderRadius: BorderRadius.circular(18),
                  color: amber,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.notifications_active,
                          color: ink,
                          size: 30,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              tr(titleKey),
                              style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: ink,
                              ),
                            ),
                          ),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: ink,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            minimumSize: const Size(0, 48),
                          ),
                          onPressed: open,
                          child: Text(tr('websiteAppointmentAlertView')),
                        ),
                        Semantics(
                          label: MaterialLocalizations.of(
                            context,
                          ).closeButtonTooltip,
                          child: IconButton(
                            onPressed: () {
                              action.value = null;
                              onDismiss?.call();
                            },
                            icon: const Icon(Icons.close, color: ink),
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
