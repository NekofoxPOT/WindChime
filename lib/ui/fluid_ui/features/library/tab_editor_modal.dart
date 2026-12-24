import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_toggle.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';

/// 1:1 original `files_detail..css` & `files/js/event_listener.js:435-514` List Options Editor
/// (`ref2_list_options.png`) rendered inside the in-place morphing `#files_detail` glass panel:
///
/// - Header: `32×32` circular glass back chevron + `列表选项` title.
/// - Rows: `[Left 52×28 Toggle]` — `[Name]` — `[Right 2-Dot Drag Handle]`.
/// - **Zero-jump In-Place FLIP Swap**: NO floating `ReorderableListView` proxy! Every item is
///   keyed by `ValueKey(entry.id)` inside an `AnimatedPositioned` (`250ms jelly`) stack;
///   dragging the right 2-dot handle vertically swaps items live with `150ms` cooldown + haptic!
class WindChimeTabEditorContent extends ConsumerStatefulWidget {
  const WindChimeTabEditorContent({
    super.key,
    required this.onBack,
  });

  final VoidCallback onBack;

  @override
  ConsumerState<WindChimeTabEditorContent> createState() =>
      _WindChimeTabEditorContentState();
}

class _WindChimeTabEditorContentState
    extends ConsumerState<WindChimeTabEditorContent> {
  static const double _rowHeight = 52.0;
  static const double _rowGap = 8.0;
  static const double _rowPitch = _rowHeight + _rowGap;

  final ScrollController _scrollController = ScrollController();
  LibraryTabId? _draggingTabId;
  double _dragStartGlobalY = 0.0;
  int _dragStartIndex = 0;
  DateTime _lastSwapTime = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onDragStart(LibraryTabId id, int index, PointerDownEvent e) {
    WindChimeHaptics.impact();
    setState(() {
      _draggingTabId = id;
      _dragStartGlobalY = e.position.dy;
      _dragStartIndex = index;
    });
  }

  void _onDragMove(PointerMoveEvent e) {
    final activeId = _draggingTabId;
    if (activeId == null) return;
    final now = DateTime.now();
    // Exact original `files/js/event_listener.js:495`: 150ms cooldown prevents ping-pong flicker!
    if (now.difference(_lastSwapTime).inMilliseconds < 150) return;

    final tabs = ref.read(uiPrefsProvider).tabs;
    final currentIndex = tabs.indexWhere((t) => t.id == activeId);
    if (currentIndex < 0) return;

    final dy = e.position.dy - _dragStartGlobalY;
    final targetIndex = (_dragStartIndex + (dy / _rowPitch).round()).clamp(
      0,
      tabs.length - 1,
    );
    if (targetIndex != currentIndex) {
      _lastSwapTime = now;
      WindChimeHaptics.tick();
      // Single-step swap toward targetIndex keeps FLIP motion smooth and natural
      final stepTarget = targetIndex > currentIndex
          ? currentIndex + 1
          : currentIndex - 1;
      unawaited(
        ref
            .read(uiPrefsProvider.notifier)
            .reorderLibraryTabs(currentIndex, stepTarget),
      );
    }
  }

  void _onDragEnd() {
    if (_draggingTabId == null) return;
    setState(() => _draggingTabId = null);
  }

  @override
  Widget build(BuildContext context) {
    final tabs = ref.watch(uiPrefsProvider.select((s) => s.tabs));
    final activeLibraryTab = ref.watch(
      shellNavigationProvider.select((s) => s.activeLibraryTab),
    );
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final totalHeight = tabs.length * _rowPitch + 16.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 16, 6, 14),
      child: Column(
        children: [
          // Header (`files_detail..css:104-121`): 32×32 circular back button + `列表选项`
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                WindChimeTactileButton(
                  useGlassContainer: true,
                  width: 34,
                  height: 34,
                  minTouchSize: 36,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(17),
                  pressedScale: WindChimeMotion.scaleButtonPress,
                  semanticLabel: l10n.backToMenu,
                  onTap: () {
                    WindChimeHaptics.tap();
                    widget.onBack();
                  },
                  builder: (_, fg, _) => WindChimeIcon(
                    WindChimeIconData.chevronBack,
                    size: 18,
                    color: fg,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  l10n.listOptions,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // In-Place FLIP Reorderable List (`files_detail..css:123-169`)
          // Each row sits inside 8px horizontal inset (`left: 8, right: 8`) so scaling
          // the active dragged row up (`1.025×`) NEVER clips against the scroll viewport!
          Expanded(
            child: WindChimeFeatherMask(
              preset: WindChimeFeatherPreset.vertical25,
              child: SingleChildScrollView(
                controller: _scrollController,
                physics: _draggingTabId != null
                    ? const NeverScrollableScrollPhysics()
                    : const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(
                  height: totalHeight,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      for (int index = 0; index < tabs.length; index++)
                        if (tabs[index].id != _draggingTabId)
                          _buildFlipRow(
                            entry: tabs[index],
                            index: index,
                            isDragging: false,
                            activeLibraryTab: activeLibraryTab,
                            glass: glass,
                            l10n: l10n,
                          ),
                      // Paint the actively dragged/scaled row LAST so it floats cleanly on top
                      for (int index = 0; index < tabs.length; index++)
                        if (tabs[index].id == _draggingTabId)
                          _buildFlipRow(
                            entry: tabs[index],
                            index: index,
                            isDragging: true,
                            activeLibraryTab: activeLibraryTab,
                            glass: glass,
                            l10n: l10n,
                          ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFlipRow({
    required LibraryTabEntry entry,
    required int index,
    required bool isDragging,
    required LibraryTabId activeLibraryTab,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
  }) {
    final bool highlightRow = isDragging && glass.buttonHighlightEnabled;
    final Color labelTargetColor = highlightRow
        ? glass.accentColor
        : glass.foregroundStrongColor;
    final Color handleTargetColor = highlightRow
        ? glass.accentColor
        : glass.foregroundColor;

    return AnimatedPositioned(
      key: ValueKey<LibraryTabId>(entry.id),
      duration: WindChimeMotion.medium,
      curve: WindChimeMotion.jelly,
      top: index * _rowPitch,
      left: 10,
      right: 10,
      height: _rowHeight,
      child: AnimatedOpacity(
        opacity: entry.enabled ? 1.0 : 0.40,
        duration: const Duration(milliseconds: 200),
        curve: Curves.ease,
        child: AnimatedScale(
          scale: isDragging ? 1.025 : 1.0,
          duration: WindChimeMotion.fast,
          curve: WindChimeMotion.jelly,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.ease,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(25),
              boxShadow: highlightRow
                  ? [
                      BoxShadow(
                        color: glass.accentColor.withValues(alpha: 0.28),
                        blurRadius: 7,
                        spreadRadius: 0.5,
                      ),
                    ]
                  : const [],
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: BorderRadius.circular(25),
              border: Border.all(
                color: highlightRow
                    ? glass.accentColor.withValues(alpha: 0.80)
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: WindChimeGlassContainer(
              height: _rowHeight,
              borderRadius: BorderRadius.circular(25),
              surfaceTint: highlightRow
                  ? glass.accentColor.withValues(alpha: 0.14)
                  : null,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  // Left: 52×28 Glass Toggle (`files_detail..css:172-204`, smooth 300ms ease color!)
                  WindChimeGlassToggle(
                    value: entry.enabled,
                    width: 52,
                    height: 28,
                    onChanged: (nextEnabled) async {
                      WindChimeHaptics.tap();
                      final ok = await ref
                          .read(uiPrefsProvider.notifier)
                          .toggleLibraryTab(entry.id, nextEnabled);
                      if (!ok) {
                        ref
                            .read(toastProvider.notifier)
                            .show(l10n.keepAtLeastOneTab);
                        return;
                      }
                      if (!nextEnabled && activeLibraryTab == entry.id) {
                        final visible = ref.read(uiPrefsProvider).visibleTabs;
                        if (visible.isNotEmpty) {
                          ref
                              .read(shellNavigationProvider.notifier)
                              .selectLibraryTab(visible.first);
                        }
                      }
                    },
                  ),
                  const SizedBox(width: 12),
                  // Middle: Category label (highlights in accent color while dragged!)
                  Expanded(
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.ease,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: labelTargetColor,
                      ),
                      child: Text(l10n.libraryTabLabel(entry.id)),
                    ),
                  ),
                  // Right: 2-Dot Drag Handle for in-place FLIP swap
                  Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) => _onDragStart(entry.id, index, e),
                    onPointerMove: _onDragMove,
                    onPointerUp: (_) => _onDragEnd(),
                    onPointerCancel: (_) => _onDragEnd(),
                    child: SizedBox(
                      width: 36,
                      height: 44,
                      child: Center(
                        child: TweenAnimationBuilder<Color?>(
                          tween: ColorTween(end: handleTargetColor),
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.ease,
                          builder: (_, color, _) => WindChimeIcon(
                            WindChimeIconData.dragHandle,
                            size: 22,
                            color: color ?? handleTargetColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
