import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_toggle.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';

/// Library Category Tab Editor Modal (doc/03 §3.1 — fixes legacy Bug B7:
/// strictly enforces >= 1 visible tab and auto-switches active tab if hidden).
class WindChimeTabEditorModal extends ConsumerWidget {
  const WindChimeTabEditorModal({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(uiPrefsProvider);
    final nav = ref.watch(shellNavigationProvider);
    final glass = WindChimeGlassTheme.of(context);
    final size = MediaQuery.sizeOf(context);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            color: Colors.black.withValues(alpha: 0.30),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 44),
            child: GestureDetector(
              onTap: () {},
              child: WindChimeGlassContainer(
                width: (size.width * 0.90).clamp(280.0, 480.0),
                height: (size.height * 0.78).clamp(360.0, 660.0),
                borderRadius: BorderRadius.circular(25),
                padding: const EdgeInsets.all(18),
                surfaceTint: glass.isLightCover
                    ? Colors.white.withValues(alpha: 0.34)
                    : Colors.black.withValues(alpha: 0.30),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Text(
                          '分类栏顺序与显示',
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                          ),
                        ),
                        const Spacer(),
                        WindChimeTactileButton(
                          useGlassContainer: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          minTouchSize: 40,
                          borderRadius: BorderRadius.circular(18),
                          onTap: () => ref
                              .read(shellNavigationProvider.notifier)
                              .closeModal(),
                          builder: (_, fg, _) => Text(
                            '完成',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: fg,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '拖动右侧手柄可排序，至少保留 1 个可见分类',
                        style: TextStyle(
                          fontSize: 12,
                          color: glass.foregroundMutedColor,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: WindChimeFeatherMask(
                        preset: WindChimeFeatherPreset.vertical25,
                        child: ReorderableListView.builder(
                          buildDefaultDragHandles: false,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: prefs.tabs.length,
                          onReorderItem: (oldIndex, newIndex) {
                            unawaited(
                              ref
                                  .read(uiPrefsProvider.notifier)
                                  .reorderLibraryTabs(oldIndex, newIndex),
                            );
                          },
                          itemBuilder: (context, index) {
                            final entry = prefs.tabs[index];
                            return Padding(
                              key: ValueKey<LibraryTabId>(entry.id),
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: WindChimeGlassContainer(
                                height: 52,
                                borderRadius: BorderRadius.circular(18),
                                padding: const EdgeInsets.only(
                                  left: 16,
                                  right: 8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        entry.id.label,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: glass.foregroundStrongColor,
                                        ),
                                      ),
                                    ),
                                    WindChimeGlassToggle(
                                      value: entry.enabled,
                                      width: 46,
                                      height: 26,
                                      onChanged: (nextEnabled) async {
                                        final ok = await ref
                                            .read(uiPrefsProvider.notifier)
                                            .toggleLibraryTab(
                                              entry.id,
                                              nextEnabled,
                                            );
                                        if (!ok) {
                                          ref
                                              .read(toastProvider.notifier)
                                              .show('至少保留一个可见分类哦');
                                          return;
                                        }
                                        // If active tab was hidden, switch smoothly to first visible tab (B7 fix!)
                                        if (!nextEnabled &&
                                            nav.activeLibraryTab == entry.id) {
                                          final visible = ref
                                              .read(uiPrefsProvider)
                                              .visibleTabs;
                                          if (visible.isNotEmpty) {
                                            ref
                                                .read(
                                                  shellNavigationProvider
                                                      .notifier,
                                                )
                                                .selectLibraryTab(
                                                  visible.first,
                                                );
                                          }
                                        }
                                      },
                                    ),
                                    ReorderableDragStartListener(
                                      index: index,
                                      child: SizedBox(
                                        width: 44,
                                        height: 44,
                                        child: Icon(
                                          Icons.drag_handle_rounded,
                                          size: 20,
                                          color: glass.foregroundMutedColor,
                                        ),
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
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
