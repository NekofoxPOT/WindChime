import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/windchime_haptics.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_toggle.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';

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
      WindChimeHaptics.selectionClick();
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
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      child: Column(
        children: [
          // Header (`files_detail..css:104-121`): 32×32 circular back button + `列表选项`
          Row(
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
                onTap: widget.onBack,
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
          const SizedBox(height: 14),

          // In-Place FLIP Reorderable List (`files_detail..css:123-169`)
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
                    children: [
                      for (int index = 0; index < tabs.length; index++)
                        _buildFlipRow(
                          entry: tabs[index],
                          index: index,
                          isDragging: _draggingTabId == tabs[index].id,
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
    return AnimatedPositioned(
      key: ValueKey<LibraryTabId>(entry.id),
      duration: WindChimeMotion.medium,
      curve: WindChimeMotion.jelly,
      top: index * _rowPitch,
      left: 0,
      right: 0,
      height: _rowHeight,
      child: AnimatedOpacity(
        opacity: entry.enabled ? 1.0 : 0.40,
        duration: const Duration(milliseconds: 200),
        curve: Curves.ease,
        child: AnimatedScale(
          scale: isDragging ? 1.02 : 1.0,
          duration: WindChimeMotion.fast,
          curve: WindChimeMotion.jelly,
          child: WindChimeGlassContainer(
            height: _rowHeight,
            borderRadius: BorderRadius.circular(25),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                // Left: 52×28 Glass Toggle (`files_detail..css:172-204`, smooth 300ms ease color!)
                WindChimeGlassToggle(
                  value: entry.enabled,
                  width: 52,
                  height: 28,
                  onChanged: (nextEnabled) async {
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
                // Middle: Category label
                Expanded(
                  child: Text(
                    l10n.libraryTabLabel(entry.id),
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: glass.foregroundStrongColor,
                    ),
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
                      child: WindChimeIcon(
                        WindChimeIconData.dragHandle,
                        size: 22,
                        color: glass.foregroundColor,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
