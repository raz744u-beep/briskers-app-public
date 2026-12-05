import 'package:flutter/material.dart';

import 'stale_keyboard_inset_guard.dart';

/// A single horizontal dock, reserving its own height above system navigation.
/// It never writes app state; the shell owns selection and route changes.
class BriskersModuleDock extends StatefulWidget {
  const BriskersModuleDock({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    this.onBadgeSelected,
    required this.destinations,
  });
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// Badge taps may open a separate review queue without delaying normal
  /// navigation to the module. Other badges retain standard navigation.
  final ValueChanged<int>? onBadgeSelected;
  final List<BriskersDockDestination> destinations;

  @override
  State<BriskersModuleDock> createState() => _BriskersModuleDockState();
}

class BriskersDockDestination {
  const BriskersDockDestination({
    required this.label,
    required this.icon,
    required this.color,
    this.count = 0,
  });
  final String label;
  final IconData icon;
  final Color color;
  final int count;
}

class _BriskersModuleDockState extends State<BriskersModuleDock> {
  static const _itemWidth = 83.0;
  static const _scrollDuration = Duration(milliseconds: 170);
  late final _controller = ScrollController(
    onAttach: _attach,
    onDetach: _detach,
  );
  final _arrows = ValueNotifier((left: false, right: false));
  bool _revealPending = true;
  bool _revealScheduled = false;
  bool _positioned = false;
  late bool _editingText;

  @override
  void initState() {
    super.initState();
    _editingText = StaleKeyboardInsetGuard.editableTextHasFocus;
    _controller.addListener(_syncArrows);
    FocusManager.instance.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant BriskersModuleDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.destinations.length != widget.destinations.length) {
      _revealPending = true;
      _scheduleReveal();
    }
  }

  void _onFocusChanged() {
    // A stale Android IME inset must not leave the entire module dock hidden
    // when keyboard focus has already returned to the route.
    if (mounted && StaleKeyboardInsetGuard.editableTextHasFocus != _editingText) {
      setState(() {});
    }
  }

  void _attach(ScrollPosition position) {
    position.isScrollingNotifier.addListener(_onScrollActivity);
    _scheduleReveal();
  }

  void _detach(ScrollPosition position) {
    position.isScrollingNotifier.removeListener(_onScrollActivity);
  }

  void _onScrollActivity() {
    if (_revealPending &&
        _controller.hasClients &&
        !_controller.position.isScrollingNotifier.value) {
      _scheduleReveal();
    }
  }

  void _scheduleReveal() {
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      _revealSelected();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _syncArrows() {
    if (!mounted ||
        !_controller.hasClients ||
        !_controller.position.hasContentDimensions) {
      return;
    }
    final position = _controller.position;
    _arrows.value = (
      left: position.pixels > 2,
      right: position.pixels < position.maxScrollExtent - 2,
    );
  }

  void _revealSelected() {
    if (!mounted || !_controller.hasClients) return;
    final position = _controller.position;
    if (!position.hasContentDimensions) return;
    _syncArrows();
    if (!_revealPending || position.isScrollingNotifier.value) return;
    _revealPending = false;
    final firstLayout = !_positioned;
    _positioned = true;
    if (widget.selectedIndex < 0 ||
        widget.selectedIndex >= widget.destinations.length) {
      return;
    }

    final viewport = position.viewportDimension;
    final offset = position.pixels;
    final start = widget.selectedIndex * _itemWidth;
    final end = start + _itemWidth;
    final target =
        (start < offset || viewport < _itemWidth
                ? start
                : end > offset + viewport
                ? end - viewport
                : offset)
            .clamp(0.0, position.maxScrollExtent);
    if ((target - offset).abs() < 0.5) return;

    // On a pushed route, start at its selected section without a second
    // animation across the dock while the route itself is transitioning.
    if (firstLayout) {
      position.jumpTo(target);
    } else {
      position.animateTo(
        target,
        duration: _scrollDuration,
        curve: Curves.easeOut,
      );
    }
  }

  Widget _arrow({required bool previous}) => SizedBox(
    width: 32,
    child: ValueListenableBuilder(
      valueListenable: _arrows,
      builder: (context, arrows, child) =>
          (previous ? arrows.left : arrows.right)
          ? IconButton(
              tooltip: previous ? 'Previous sections' : 'More sections',
              icon: Icon(previous ? Icons.chevron_left : Icons.chevron_right),
              constraints: const BoxConstraints(minWidth: 25, minHeight: 42),
              padding: EdgeInsets.zero,
              onPressed: () {
                if (!_controller.hasClients) return;
                final position = _controller.position;
                final target = (position.pixels + (previous ? -190 : 190))
                    .clamp(0.0, position.maxScrollExtent);
                position.animateTo(
                  target,
                  duration: _scrollDuration,
                  curve: Curves.easeOut,
                );
              },
            )
          : const SizedBox.shrink(),
    ),
  );

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusChanged);
    _controller.removeListener(_syncArrows);
    for (final position in _controller.positions) {
      _detach(position);
    }
    _controller.dispose();
    _arrows.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Do not interpret a nonzero inset ALONE as a visible keyboard.
    // Samsung may retain its last reported IME height after the text field
    // loses focus; that used to hide all app navigation until a restart.
    _editingText = StaleKeyboardInsetGuard.editableTextHasFocus;
    final hidden = MediaQuery.viewInsetsOf(context).bottom > 0 && _editingText;
    final dock = SafeArea(
      top: false,
      child: Container(
        height: 66,
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 4),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [
            BoxShadow(
              color: Color(0x25000000),
              blurRadius: 10,
              offset: Offset(0, -2),
            ),
          ],
        ),
        child: Row(
          children: [
            // Reserve the arrow space at both ends even when one is hidden.
            // Adding/removing arrow buttons during a swipe used to resize the
            // ListView viewport and change scroll extents mid-gesture.
            _arrow(previous: true),
            Expanded(
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  _scheduleReveal();
                  return false;
                },
                child: ListView.builder(
                  controller: _controller,
                  scrollDirection: Axis.horizontal,
                  itemExtent: _itemWidth,
                  itemCount: widget.destinations.length,
                  itemBuilder: (context, index) {
                    final item = widget.destinations[index];
                    final selected = index == widget.selectedIndex;
                    return InkWell(
                      key: ValueKey('dock-${item.label}'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => widget.onSelected(index),
                      child: Container(
                        margin: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? item.color.withValues(alpha: .13)
                              : null,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Badge(
                              isLabelVisible: item.count > 0,
                              backgroundColor: const Color(0xFF465468),
                              // Only the small NUMBER opens its review queue.
                              // Tapping the icon must open the full module instantly.
                              label:
                                  item.count > 0 &&
                                      widget.onBadgeSelected != null
                                  ? GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () =>
                                          widget.onBadgeSelected!(index),
                                      child: Text(
                                        item.count > 99
                                            ? '99+'
                                            : '${item.count}',
                                      ),
                                    )
                                  : Text(
                                      item.count > 99 ? '99+' : '${item.count}',
                                    ),
                              child: Icon(
                                item.icon,
                                color: item.color,
                                size: 25,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: selected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: item.color,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            _arrow(previous: false),
          ],
        ),
      ),
    );
    // Keep the viewport mounted during an IME transition so it can return
    // at the same scroll position when the keyboard closes.
    return Offstage(
      offstage: hidden,
      child: TickerMode(
        enabled: !hidden,
        child: ExcludeFocus(
          excluding: hidden,
          child: RepaintBoundary(child: dock),
        ),
      ),
    );
  }
}
