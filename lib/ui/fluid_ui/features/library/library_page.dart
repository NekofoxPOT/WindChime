import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_scrollbar.dart';
import 'package:windchime/ui/fluid_ui/widgets/marquee_text.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/ui/shared/playlist_cover_collage.dart';
import 'package:windchime/ui/fluid_ui/features/library/library_search_card.dart';
import 'package:windchime/ui/fluid_ui/features/library/playlist_overlays.dart';
import 'package:windchime/ui/fluid_ui/features/library/tab_editor_modal.dart';
import 'package:windchime/ui/fluid_ui/features/library/track_detail_modal.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 2: 1:1 Native Local Music Library reproducing `files/` + W23 upgrades:
///
/// - Search button shielded for upcoming redesign; `外部歌曲` & `音乐目录` removed.
/// - Top-right 4-dot button morphs **in-place** (`300ms jelly`) with staggered choreography:
///   4-dot icon slides right and disappears FIRST, then Stage 1 options (`列表选项` + `快速扫描`)
///   spring in smoothly; tapping `列表选项` expands Stage 2 FLIP reorder editor.
/// - While scanning (`sync.scanning`), a sleek circular spinner appears directly to the left
///   of the 4-dot detail button.
/// - Category bar (`.choice_bar`): double-layered press bounce (`0.95`) with pure `active_color`
///   highlight & `30px` horizontal feather.
/// - Independent horizontal multi-card `PageView.builder` ordered identically to `visibleTabs`:
///   switching categories glides horizontally across each category's own live glass card with
///   zero premature content swap!
class WindChimeLibraryPage extends ConsumerStatefulWidget {
  const WindChimeLibraryPage({super.key});

  @override
  ConsumerState<WindChimeLibraryPage> createState() =>
      _WindChimeLibraryPageState();
}

class _WindChimeLibraryPageState extends ConsumerState<WindChimeLibraryPage> {
  late final PageController _tabPageController;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  bool _choiceBarPressed = false;
  bool _fourDotPressed = false;
  bool _searchPressed = false;

  // Keeps fullscreen blur backdrop mounted during 300ms ease fade-out
  bool _menuBackdropMounted = false;
  Timer? _menuBackdropTimer;

  // Staggered `#files_detail` choreography: 4-dot slides right & vanishes FIRST,
  // THEN Stage 1 action buttons spring into view (referencing Player volume bar).
  bool _wasMorphOpen = false;
  bool _stage1ContentVisible = false;
  Timer? _stage1DelayTimer;

  @override
  void initState() {
    super.initState();
    final tabs = ref.read(uiPrefsProvider).visibleTabs;
    final nav = ref.read(shellNavigationProvider);
    final initialTabIdx = tabs.indexOf(nav.activeLibraryTab);
    // Page 0 is ALWAYS reserved for dedicated Search ("负一屏"); normal tabs start at index 1.
    _tabPageController = PageController(
      initialPage: nav.librarySearchOpen
          ? 0
          : ((initialTabIdx >= 0 ? initialTabIdx : 0) + 1),
    );
  }

  @override
  void dispose() {
    _menuBackdropTimer?.cancel();
    _stage1DelayTimer?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _tabPageController.dispose();
    super.dispose();
  }

  void _syncMenuBackdrop(bool open) {
    if (open) {
      _menuBackdropTimer?.cancel();
      _menuBackdropTimer = null;
      _menuBackdropMounted = true;
    } else if (_menuBackdropMounted && _menuBackdropTimer == null) {
      _menuBackdropTimer = Timer(WindChimeMotion.standard, () {
        _menuBackdropTimer = null;
        if (!mounted) return;
        setState(() => _menuBackdropMounted = false);
      });
    }
  }

  void _syncMenuStagger(bool isStage1, bool isStage2) {
    final isMorphOpen = isStage1 || isStage2;
    _syncMenuBackdrop(isMorphOpen);

    if (isStage1 && !_wasMorphOpen) {
      // Opening from collapsed 4-dot: slide 4-dot right off-edge FIRST, then reveal options
      _stage1DelayTimer?.cancel();
      _stage1ContentVisible = false;
      _stage1DelayTimer = Timer(const Duration(milliseconds: 145), () {
        _stage1DelayTimer = null;
        if (!mounted) return;
        if (ref.read(shellNavigationProvider).activeModal ==
            ActiveModalKind.libraryMenu) {
          setState(() => _stage1ContentVisible = true);
        }
      });
    } else if (isStage1 && _wasMorphOpen) {
      // Returning from Stage 2 (Tab Editor) back to Stage 1 -> show options immediately
      _stage1DelayTimer?.cancel();
      _stage1DelayTimer = null;
      _stage1ContentVisible = true;
    } else if (!isStage1) {
      _stage1DelayTimer?.cancel();
      _stage1DelayTimer = null;
      _stage1ContentVisible = false;
    }
    _wasMorphOpen = isMorphOpen;
  }

  void _moveTabPageController(int targetIdx, {required bool animate}) {
    if (targetIdx < 0) return;
    void perform() {
      if (!mounted || !_tabPageController.hasClients) return;
      if (!animate) {
        _tabPageController.jumpToPage(targetIdx);
      } else {
        final currentPage =
            _tabPageController.page ??
            _tabPageController.initialPage.toDouble();
        final deltaPages = (targetIdx - currentPage).abs();
        unawaited(
          _tabPageController.animateToPage(
            targetIdx,
            duration: WindChimeMotion.boundedSlideDuration(deltaPages),
            curve: WindChimeMotion.boundedSlideCurve(deltaPages),
          ),
        );
      }
    }

    if (_tabPageController.hasClients) {
      perform();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => perform());
    }
  }

  Future<void> _triggerQuickScan() async {
    ref.read(shellNavigationProvider.notifier).closeModal();
    final sync = ref.read(librarySyncProvider);
    if (sync.scanning) return;
    final l10n = ref.read(windChimeL10nProvider);
    WindChimeHaptics.impact();
    try {
      await rust_lib.startScan(fullRescan: false);
    } catch (e) {
      ref
          .read(toastProvider.notifier)
          .show(l10n.scanStartFailedToast(l10n.formatError(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeLibraryTab = ref.watch(
      shellNavigationProvider.select((s) => s.activeLibraryTab),
    );
    final librarySearchOpen = ref.watch(
      shellNavigationProvider.select((s) => s.librarySearchOpen),
    );
    final activeModal = ref.watch(
      shellNavigationProvider.select((s) => s.activeModal),
    );
    final visibleTabs = ref.watch(
      uiPrefsProvider.select((s) => s.visibleTabs),
    );
    final isScanning = ref.watch(
      librarySyncProvider.select((s) => s.scanning),
    );
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    // Sync Page-0 search slide & keyboard focus cleanly whenever librarySearchOpen flips
    ref.listen<bool>(
      shellNavigationProvider.select((s) => s.librarySearchOpen),
      (_, isOpen) {
        if (isOpen) {
          _moveTabPageController(0, animate: true);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                ref.read(shellNavigationProvider).librarySearchOpen) {
              _searchFocusNode.requestFocus();
            }
          });
        } else {
          _searchFocusNode.unfocus();
          if (_searchController.text.isNotEmpty) {
            _searchController.clear();
          }
          final tabs = ref.read(uiPrefsProvider).visibleTabs;
          final idx = tabs.indexOf(
            ref.read(shellNavigationProvider).activeLibraryTab,
          );
          _moveTabPageController((idx >= 0 ? idx : 0) + 1, animate: true);
        }
      },
    );

    // Sync horizontal PageView smoothly when activeLibraryTab changes (offset +1 for Page 0 search)
    ref.listen<LibraryTabId>(
      shellNavigationProvider.select((s) => s.activeLibraryTab),
      (_, nextTab) {
        if (ref.read(shellNavigationProvider).librarySearchOpen) return;
        final tabs = ref.read(uiPrefsProvider).visibleTabs;
        final idx = tabs.indexOf(nextTab);
        final onLibraryPage =
            ref.read(shellNavigationProvider).activePage ==
            ShellPageIndex.library;
        _moveTabPageController((idx >= 0 ? idx : 0) + 1, animate: onLibraryPage);
      },
    );

    // Keep PageView locked onto active tab when user reorders/toggles tabs in Tab Editor
    ref.listen<List<LibraryTabId>>(
      uiPrefsProvider.select((s) => s.visibleTabs),
      (_, nextTabs) {
        if (nextTabs.isEmpty) return;
        if (ref.read(shellNavigationProvider).librarySearchOpen) return;
        final active = ref.read(shellNavigationProvider).activeLibraryTab;
        final idx = nextTabs.indexOf(active);
        if (idx < 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            ref
                .read(shellNavigationProvider.notifier)
                .selectLibraryTab(nextTabs.first);
            _moveTabPageController(1, animate: false);
          });
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _moveTabPageController(idx + 1, animate: false);
          });
        }
      },
    );

    final media = MediaQuery.of(context);
    final screenW = media.size.width;
    final screenH = media.size.height;
    final contentWidth = (screenW * 0.90).clamp(280.0, 520.0);
    final sideMargin = ((screenW - contentWidth) * 0.5).clamp(
      12.0,
      double.infinity,
    );
    final headerTop = media.padding.top + 22.0;

    final bool isMenuStage1 = activeModal == ActiveModalKind.libraryMenu;
    final bool isMenuStage2 = activeModal == ActiveModalKind.tabEditor;
    final bool isMorphOpen = isMenuStage1 || isMenuStage2;
    _syncMenuStagger(isMenuStage1, isMenuStage2);

    // Exact `#files_detail` 3-stage morph geometry
    final double stage1Width = (screenW * 0.68).clamp(220.0, 290.0);
    final double searchTitleReserve = l10n.isEn ? 78.0 : 124.0;
    final double expandedSearchWidth =
        (contentWidth - 58.0 - searchTitleReserve).clamp(140.0, 380.0);
    final double morphRight = isMenuStage2
        ? sideMargin
        : (isMenuStage1 ? (screenW - stage1Width) * 0.5 : sideMargin);
    final double morphTop = isMenuStage2
        ? (media.padding.top + screenH * 0.06)
        : (isMenuStage1 ? screenH * 0.25 : headerTop - 6.0);
    final double morphWidth = isMenuStage2
        ? contentWidth
        : (isMenuStage1 ? stage1Width : 50.0);
    final double morphHeight = isMenuStage2
        ? (screenH * 0.66).clamp(320.0, 620.0)
        : (isMenuStage1 ? 114.0 : 50.0);
    final double morphRadius = isMenuStage2 ? 25.0 : (isMenuStage1 ? 22.0 : 25.0);

    return Stack(
      fit: StackFit.expand,
      children: [
        // Main Library Column: centered header + category bar, full-width horizontal multi-card PageView
        Padding(
          padding: EdgeInsets.only(top: headerTop),
          child: Column(
            children: [
              // Header Row (`文件浏览` left; spinner + 4-dot float top-right!)
              SizedBox(
                width: contentWidth,
                height: 38,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    l10n.libraryHeaderTitle,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                      color: glass.foregroundStrongColor,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 22),

              // Category Bar (`.choice_bar`: 90% × 50px, double-layered 0.95 press bounce)
              SizedBox(
                width: contentWidth,
                child: Listener(
                  onPointerDown: (_) =>
                      setState(() => _choiceBarPressed = true),
                  onPointerUp: (_) => setState(() => _choiceBarPressed = false),
                  onPointerCancel: (_) =>
                      setState(() => _choiceBarPressed = false),
                  child: AnimatedScale(
                    scale: _choiceBarPressed
                        ? WindChimeMotion.scaleContainerPress
                        : 1.0,
                    duration: WindChimeMotion.fast,
                    curve: Curves.ease,
                    child: WindChimeGlassContainer(
                      forceBackdropBlur: true,
                      backdropSigma: 10,
                      height: 50,
                      borderRadius: BorderRadius.circular(25),
                      child: WindChimeFeatherMask(
                        preset: WindChimeFeatherPreset.horizontalChoiceBar,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: visibleTabs.length,
                          separatorBuilder: (_, _) => Center(
                            child: Container(
                              width: 2,
                              height: 20,
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              decoration: BoxDecoration(
                                color: glass.dividerColor,
                                borderRadius: BorderRadius.circular(1),
                              ),
                            ),
                          ),
                          itemBuilder: (context, index) {
                            final tab = visibleTabs[index];
                            final selected =
                                !librarySearchOpen && activeLibraryTab == tab;
                            return _ChoiceTabItem(
                              label: l10n.libraryTabLabel(tab),
                              selected: selected,
                              glass: glass,
                              onTap: () {
                                WindChimeHaptics.tap();
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .selectLibraryTab(tab);
                              },
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 18),

              // Horizontal Multi-Card Carousel: every visible category owns an independent
              // glass card ordered identically to `visibleTabs`, gliding horizontally on tab
              // tap just like the bottom nav PageView (zero premature content swap!).
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(bottom: media.padding.bottom + 140),
                  child: PageView.builder(
                    controller: _tabPageController,
                    physics: const NeverScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
                    itemCount: visibleTabs.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Padding(
                          padding: EdgeInsets.symmetric(horizontal: sideMargin),
                          child: const WindChimeLibrarySearchCard(
                            key: ValueKey<String>('library_page_0_search'),
                          ),
                        );
                      }
                      final tab = visibleTabs[index - 1];
                      return Padding(
                        padding: EdgeInsets.symmetric(horizontal: sideMargin),
                        child: _LibraryTabCard(
                          key: ValueKey<LibraryTabId>(tab),
                          tab: tab,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),

        // Spinning Scan Indicator directly to the LEFT of the Search button (`sync.scanning`)
        Positioned(
          right: sideMargin + 116.0,
          top: headerTop,
          width: 38,
          height: 38,
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: (isMorphOpen || librarySearchOpen) ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 160),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                switchInCurve: WindChimeMotion.jelly,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, anim) => FadeTransition(
                  opacity: anim,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.6, end: 1.0).animate(anim),
                    child: child,
                  ),
                ),
                child: isScanning
                    ? WindChimeGlassContainer(
                        key: const ValueKey<String>('library_scan_spinner'),
                        width: 38,
                        height: 38,
                        borderRadius: BorderRadius.circular(19),
                        alignment: Alignment.center,
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: glass.accentColor,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(
                        key: ValueKey<String>('library_scan_idle'),
                      ),
              ),
            ),
          ),
        ),

        // W35 #5: Morphing Search Button / Capsule directly to the LEFT of the 4-dot detail button.
        // Expands leftward like the Player volume capsule while switching Library to Page 0 ("负一屏").
        AnimatedPositioned(
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          right: sideMargin + 58.0,
          top: headerTop - 6.0,
          width: librarySearchOpen ? expandedSearchWidth : 50.0,
          height: 50.0,
          child: IgnorePointer(
            ignoring: isMorphOpen,
            child: AnimatedOpacity(
              opacity: isMorphOpen ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 160),
              child: AnimatedScale(
                scale: (!librarySearchOpen && _searchPressed)
                    ? WindChimeMotion.scaleButtonPress
                    : 1.0,
                duration: _searchPressed
                    ? const Duration(milliseconds: 110)
                    : WindChimeMotion.standard,
                curve: _searchPressed
                    ? Curves.easeOutCubic
                    : WindChimeMotion.jelly,
                child: WindChimeGlassContainer(
                  forceBackdropBlur: true,
                  backdropSigma: 10,
                  borderRadius: BorderRadius.circular(25),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(25),
                    child: librarySearchOpen
                        ? OverflowBox(
                            alignment: Alignment.centerRight,
                            minWidth: expandedSearchWidth,
                            maxWidth: expandedSearchWidth,
                            minHeight: 50.0,
                            maxHeight: 50.0,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              child: Row(
                                children: [
                                  WindChimeIcon(
                                    WindChimeIconData.search,
                                    size: 18,
                                    color: glass.accentColor,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: TextField(
                                      key: const ValueKey<String>(
                                        'library_search_input',
                                      ),
                                      controller: _searchController,
                                      focusNode: _searchFocusNode,
                                      textInputAction: TextInputAction.search,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        color: glass.foregroundStrongColor,
                                      ),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        border: InputBorder.none,
                                        hintText: l10n.searchInputHint,
                                        hintStyle: TextStyle(
                                          fontSize: 12.5,
                                          color: glass.foregroundMutedColor,
                                        ),
                                      ),
                                      onChanged: (val) => ref
                                          .read(
                                            shellNavigationProvider.notifier,
                                          )
                                          .setLibrarySearchQuery(val),
                                    ),
                                  ),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      WindChimeHaptics.tap();
                                      if (_searchController.text.isNotEmpty) {
                                        _searchController.clear();
                                        ref
                                            .read(
                                              shellNavigationProvider.notifier,
                                            )
                                            .setLibrarySearchQuery('');
                                      } else {
                                        ref
                                            .read(
                                              shellNavigationProvider.notifier,
                                            )
                                            .setLibrarySearchOpen(false);
                                      }
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: WindChimeIcon(
                                        WindChimeIconData.close,
                                        size: 17,
                                        color: glass.foregroundMutedColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : Semantics(
                            key: const ValueKey<String>('library_search_button'),
                            container: true,
                            button: true,
                            label: l10n.searchLibrarySemantic,
                            child: Listener(
                              behavior: HitTestBehavior.opaque,
                              onPointerDown: (_) =>
                                  setState(() => _searchPressed = true),
                              onPointerUp: (_) {
                                setState(() => _searchPressed = false);
                                WindChimeHaptics.tap();
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .setLibrarySearchOpen(true);
                              },
                              onPointerCancel: (_) =>
                                  setState(() => _searchPressed = false),
                              child: Center(
                                child: WindChimeIcon(
                                  WindChimeIconData.search,
                                  size: 21,
                                  color: glass.foregroundStrongColor,
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),

        // Fullscreen Backdrop behind in-place morphing `#files_detail` menu:
        // Genuine progressive Gaussian blur (`0 <-> 10px`, `300ms ease`).
        if (_menuBackdropMounted)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !isMorphOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () =>
                    ref.read(shellNavigationProvider.notifier).closeModal(),
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0.0, end: isMorphOpen ? 1.0 : 0.0),
                  duration: WindChimeMotion.standard,
                  curve: Curves.ease,
                  builder: (context, t, _) {
                    final sigma = (t * 10.0).clamp(0.0, 10.0);
                    if (sigma <= 0.05) {
                      return const ColoredBox(color: Colors.transparent);
                    }
                    return BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: 0.02 * t),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),

        // 1:1 Staggered In-Place Morphing `#files_detail` Container:
        // Collapsed 50×50 4-dot circle -> 4-dot slides right & exits -> Stage 1 (`列表选项` + `快速扫描`)
        // -> Stage 2 FLIP Editor!
        AnimatedPositioned(
          duration: WindChimeMotion.standard,
          curve: WindChimeMotion.jelly,
          right: morphRight,
          top: morphTop,
          width: morphWidth,
          height: morphHeight,
          child: AnimatedScale(
            scale: (!isMorphOpen && _fourDotPressed)
                ? WindChimeMotion.scaleButtonPress
                : 1.0,
            duration: _fourDotPressed
                ? const Duration(milliseconds: 110)
                : WindChimeMotion.standard,
            curve: _fourDotPressed
                ? Curves.easeOutCubic
                : WindChimeMotion.jelly,
            child: WindChimeGlassContainer(
              forceBackdropBlur: true,
              backdropSigma: 10,
              borderRadius: BorderRadius.circular(morphRadius),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(morphRadius),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Stage 0: 4-dot icon slides right off-edge (`0 -> -50`) & fades out FIRST!
                    AnimatedPositioned(
                      duration: isMorphOpen
                          ? const Duration(milliseconds: 170)
                          : WindChimeMotion.standard,
                      curve: isMorphOpen
                          ? Curves.easeInCubic
                          : WindChimeMotion.jelly,
                      right: isMorphOpen ? -50.0 : 0.0,
                      top: 0,
                      width: 50,
                      height: 50,
                      child: IgnorePointer(
                        ignoring: isMorphOpen,
                        child: AnimatedOpacity(
                          opacity: isMorphOpen ? 0.0 : 1.0,
                          duration: isMorphOpen
                              ? const Duration(milliseconds: 120)
                              : const Duration(milliseconds: 200),
                          curve: Curves.easeOut,
                          child: Semantics(
                            container: true,
                            button: true,
                            label: l10n.libraryTabSettings,
                            child: Listener(
                              behavior: HitTestBehavior.opaque,
                              onPointerDown: (_) =>
                                  setState(() => _fourDotPressed = true),
                              onPointerUp: (_) {
                                setState(() => _fourDotPressed = false);
                                WindChimeHaptics.tap();
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .openModal(ActiveModalKind.libraryMenu);
                              },
                              onPointerCancel: (_) =>
                                  setState(() => _fourDotPressed = false),
                              child: Center(
                                child: TweenAnimationBuilder<Color?>(
                                  tween: ColorTween(
                                    end:
                                        (_fourDotPressed &&
                                            glass.buttonHighlightEnabled)
                                        ? glass.accentColor
                                        : glass.foregroundStrongColor,
                                  ),
                                  duration: WindChimeMotion.standard,
                                  curve: Curves.ease,
                                  builder: (_, color, _) => WindChimeIcon(
                                    WindChimeIconData.fourDots,
                                    size: 26,
                                    color: color ?? glass.foregroundStrongColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Stage 1: Small Menu (`列表选项` + `快速扫描`) revealed AFTER 4-dot finishes sliding right!
                    if (isMenuStage1)
                      IgnorePointer(
                        ignoring: !_stage1ContentVisible,
                        child: AnimatedOpacity(
                          opacity: _stage1ContentVisible ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 210),
                          curve: Curves.easeOut,
                          child: AnimatedSlide(
                            offset: _stage1ContentVisible
                                ? Offset.zero
                                : const Offset(-0.08, 0.0),
                            duration: const Duration(milliseconds: 240),
                            curve: WindChimeMotion.jelly,
                            child: AnimatedScale(
                              scale: _stage1ContentVisible ? 1.0 : 0.88,
                              duration: const Duration(milliseconds: 240),
                              curve: WindChimeMotion.jelly,
                              child: Center(
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceEvenly,
                                  children: [
                                    _buildDetailMenuOption(
                                      glass: glass,
                                      customIcon: WindChimeIconData.listOptions,
                                      label: l10n.listOptions,
                                      onTap: () {
                                        WindChimeHaptics.tap();
                                        ref
                                            .read(
                                              shellNavigationProvider.notifier,
                                            )
                                            .openModal(
                                              ActiveModalKind.tabEditor,
                                            );
                                      },
                                    ),
                                    _buildDetailMenuOption(
                                      glass: glass,
                                      materialIcon: Icons.bolt_rounded,
                                      label: l10n.quickScan,
                                      onTap: () =>
                                          unawaited(_triggerQuickScan()),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Stage 2: List Options FLIP Reorder Editor
                    if (isMenuStage2)
                      WindChimeTabEditorContent(
                        onBack: () => ref
                            .read(shellNavigationProvider.notifier)
                            .openModal(ActiveModalKind.libraryMenu),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDetailMenuOption({
    required WindChimeGlassTheme glass,
    WindChimeIconData? customIcon,
    IconData? materialIcon,
    required String label,
    required VoidCallback onTap,
  }) {
    return WindChimeTactileButton(
      pressedScale: WindChimeMotion.scaleButtonPress,
      onTap: onTap,
      builder: (_, fg, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          WindChimeGlassContainer(
            width: 44,
            height: 44,
            borderRadius: BorderRadius.circular(22),
            alignment: Alignment.center,
            child: customIcon != null
                ? WindChimeIcon(customIcon, size: 22, color: fg)
                : Icon(materialIcon, size: 22, color: fg),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

/// Self-contained glass card for one Library category tab (`playlists`, `folders`,
/// `favorites`, `all`, `artists`, `albums`, `albumArtists`, `genres`, `hiRes`, `dsd`).
///
/// Keeps its own loaded content, scroll offset, embedded top path bar, rimless scrollbar,
/// and card-scoped track detail overlay so horizontal category switching glides smoothly
/// between genuine independent cards without premature content swaps!
class _LibraryTabCard extends ConsumerStatefulWidget {
  const _LibraryTabCard({super.key, required this.tab});

  final LibraryTabId tab;

  @override
  ConsumerState<_LibraryTabCard> createState() => _LibraryTabCardState();
}

class _LibraryTabCardState extends ConsumerState<_LibraryTabCard>
    with AutomaticKeepAliveClientMixin {
  static const double _trackRowExtent = 65.0; // 62px height + 3px margin-bottom
  static const double _groupRowExtent = 62.5; // 50px height + 12.5px margin-bottom
  static const int _pageSize = 200;

  final ScrollController _scrollController = ScrollController();

  LibraryDrillDown? _effectiveDrill;
  int _loadEpoch = 0;
  String _lastLoadKey = '';
  bool _loading = false;
  String? _error;

  List<TrackSummaryDto> _tracks = const [];
  int _totalTrackCount = 0;
  bool _hasMoreTracks = false;

  List<GroupSummaryDto> _groups = const [];
  List<PlaylistSummaryDto> _playlists = const [];
  final GlobalKey _cardStackKey = GlobalKey();
  final GlobalKey _createPlaylistSlotKey = GlobalKey();
  bool _createPlaylistOverlayRendered = false;
  Rect? _createPlaylistOriginRect;
  FolderListingDto? _folderListing;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final nav = ref.read(shellNavigationProvider);
    if (nav.activeLibraryTab == widget.tab) {
      _effectiveDrill = nav.libraryDrillDown;
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  bool _hasEmbeddedPathHeader(LibraryDrillDown? drill) {
    if (drill != null) return true;
    return widget.tab == LibraryTabId.folders ||
        widget.tab == LibraryTabId.playlists ||
        widget.tab == LibraryTabId.artists ||
        widget.tab == LibraryTabId.albums ||
        widget.tab == LibraryTabId.albumArtists ||
        widget.tab == LibraryTabId.genres;
  }

  String _computeLoadKey(
    LibraryDrillDown? drill,
    LibrarySyncState sync,
    bool engineReady,
  ) {
    return [
      engineReady,
      widget.tab.key,
      drill?.groupId ?? '',
      drill?.folderStack.join('|') ?? '',
      sync.tracksRevision,
      sync.favoritesRevision,
      sync.playlistsRevision,
      sync.rootsRevision,
    ].join('::');
  }

  Future<void> _loadView({
    required LibraryDrillDown? drill,
    bool append = false,
  }) async {
    final bootstrap = ref.read(engineBootstrapProvider);
    if (!bootstrap.ready) return;

    final int epoch = ++_loadEpoch;
    if (!append) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final tab = widget.tab;

      // 1. Folder browser mode with breadcrumbs & `.m3u` listings (plus infinite pagination)
      if (tab == LibraryTabId.folders && drill?.groupId == null) {
        final currentDir = (drill != null && drill.folderStack.isNotEmpty)
            ? drill.folderStack.last
            : null;
        if (append && currentDir != null) {
          final page = await rust_lib.queryTracks(
            filter: TrackFilterDto.byFolder(dirPath: currentDir),
            page: PageRequestDto(offset: _tracks.length, limit: _pageSize),
          );
          if (!mounted || epoch != _loadEpoch) return;
          setState(() {
            _tracks = [..._tracks, ...page.items];
            _totalTrackCount = page.totalCount;
            _hasMoreTracks = page.hasMore;
            _loading = false;
          });
          return;
        }
        final listing = await rust_lib.listFolderEntries(dirPath: currentDir);
        if (!mounted || epoch != _loadEpoch) return;
        setState(() {
          _folderListing = listing;
          _tracks = listing.tracks;
          _totalTrackCount = listing.tracks.length;
          _hasMoreTracks = currentDir != null && listing.tracks.length >= 500;
          _groups = const [];
          _loading = false;
        });
        return;
      }

      // 2. Playlists tab (W34 #7: split internal vs external playlists)
      if (tab == LibraryTabId.playlists && drill == null) {
        final playlists = await rust_lib.listPlaylists();
        if (!mounted || epoch != _loadEpoch) return;
        setState(() {
          _playlists = playlists;
          _groups = const [];
          _tracks = const [];
          _folderListing = null;
          _totalTrackCount = playlists.length;
          _hasMoreTracks = false;
          _loading = false;
        });
        return;
      }

      // 3. First-level group tabs (Artist / Album / AlbumArtist / Genre)
      final groupKind = _groupKindForTab(tab);
      if (groupKind != null && drill == null) {
        final page = await rust_lib.queryGroups(
          kind: groupKind,
          page: const PageRequestDto(offset: 0, limit: 500),
        );
        if (!mounted || epoch != _loadEpoch) return;
        setState(() {
          _groups = page.items;
          _tracks = const [];
          _folderListing = null;
          _totalTrackCount = page.totalCount;
          _hasMoreTracks = false;
          _loading = false;
        });
        return;
      }

      // 3. Flat or drilled-down track list
      final filter = _trackFilterFor(tab, drill);
      final offset = append ? _tracks.length : 0;
      final page = await rust_lib.queryTracks(
        filter: filter,
        page: PageRequestDto(offset: offset, limit: _pageSize),
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _tracks = append ? [..._tracks, ...page.items] : page.items;
        _totalTrackCount = page.totalCount;
        _hasMoreTracks = page.hasMore;
        _groups = const [];
        _folderListing = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  GroupKindDto? _groupKindForTab(LibraryTabId tab) {
    return switch (tab) {
      LibraryTabId.artists => GroupKindDto.artist,
      LibraryTabId.albums => GroupKindDto.album,
      LibraryTabId.albumArtists => GroupKindDto.albumArtist,
      LibraryTabId.genres => GroupKindDto.genre,
      LibraryTabId.playlists => GroupKindDto.playlist,
      _ => null,
    };
  }

  TrackFilterDto _trackFilterFor(LibraryTabId tab, LibraryDrillDown? drill) {
    if (drill != null && drill.groupId != null) {
      return switch (drill.tab) {
        LibraryTabId.artists => TrackFilterDto.byArtist(
          artistId: int.tryParse(drill.groupId!) ?? 0,
        ),
        LibraryTabId.albums => TrackFilterDto.byAlbum(
          albumName: drill.groupId!,
        ),
        LibraryTabId.albumArtists => TrackFilterDto.byAlbumArtist(
          albumArtist: drill.groupId!,
        ),
        LibraryTabId.genres => TrackFilterDto.byGenre(genre: drill.groupId!),
        LibraryTabId.playlists => TrackFilterDto.byPlaylist(
          playlistId: int.tryParse(drill.groupId!) ?? 0,
        ),
        _ => const TrackFilterDto.all(),
      };
    }
    return switch (tab) {
      LibraryTabId.favorites => const TrackFilterDto.favorites(),
      LibraryTabId.hiRes => const TrackFilterDto.hiRes(),
      LibraryTabId.dsd => const TrackFilterDto.dsd(),
      _ => const TrackFilterDto.all(),
    };
  }

  /// Builds the COMPLETE playback queue directly inside Rust SQLite (supporting
  /// 1k / 10k / 1M+ tracks & `.m3u` playlists with zero 200-item truncation!).
  Future<void> _playTrackFromCurrentView({
    required LibraryDrillDown? drill,
    required TrackSummaryDto track,
    required List<TrackSummaryDto> fallbackList,
    required int fallbackIndex,
  }) async {
    WindChimeHaptics.tap();
    final tab = widget.tab;
    if (tab == LibraryTabId.folders && drill?.groupId == null) {
      final dirPath =
          _folderListing?.currentPath ??
          (drill != null && drill.folderStack.isNotEmpty
              ? drill.folderStack.last
              : null);
      if (dirPath != null && dirPath.isNotEmpty) {
        await rust_pb.setQueueFromFilter(
          filter: TrackFilterDto.byFolder(dirPath: dirPath),
          startTrackId: track.id,
        );
        return;
      }
      if (fallbackList.isNotEmpty) {
        final ids = Int64List.fromList(fallbackList.map((t) => t.id).toList());
        await rust_pb.setQueueAndPlay(
          trackIds: ids,
          startIndex: fallbackIndex,
        );
      }
      return;
    }

    final filter = _trackFilterFor(tab, drill);
    await rust_pb.setQueueFromFilter(filter: filter, startTrackId: track.id);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    final activeTab = ref.watch(
      shellNavigationProvider.select((s) => s.activeLibraryTab),
    );
    final bool isActiveTab = activeTab == widget.tab;
    final liveDrill = ref.watch(
      shellNavigationProvider.select((s) => s.libraryDrillDown),
    );
    // Freeze departing card's drill-down state while it slides off-screen so content NEVER mutates mid-glide!
    if (isActiveTab) {
      _effectiveDrill = liveDrill;
    }
    final drill = _effectiveDrill;

    final detailTrackId = ref.watch(
      shellNavigationProvider.select(
        (s) => s.activeModal == ActiveModalKind.trackDetail &&
                !s.librarySearchOpen &&
                s.activeLibraryTab == widget.tab
            ? s.detailTrackId
            : null,
      ),
    );

    final sync = ref.watch(librarySyncProvider);
    final engineReady = ref.watch(
      engineBootstrapProvider.select((s) => s.ready),
    );
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    final nextKey = _computeLoadKey(drill, sync, engineReady);
    if (engineReady && nextKey != _lastLoadKey) {
      _lastLoadKey = nextKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadView(drill: drill));
      });
    }

    return RepaintBoundary(
      child: WindChimeGlassContainer(
        borderRadius: BorderRadius.circular(25),
        child: Stack(
          key: _cardStackKey,
          fit: StackFit.expand,
          children: [
            Column(
              children: [
                if (_hasEmbeddedPathHeader(drill))
                  _buildEmbeddedPathHeader(drill, glass, l10n),
                Expanded(
                  child: WindChimeGlassScrollbar(
                    controller: _scrollController,
                    rightInset: 4.0,
                    topInset: 14,
                    bottomInset: 18,
                    thumbWidth: 10.0,
                    hitWidth: 20.0,
                    minThumbHeight: 48,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: _buildMainContent(
                        drill: drill,
                        glass: glass,
                        l10n: l10n,
                        bottomPad: 20,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // Scoped Card-Only Blurred Minimalist Track Detail (`ref2_track_detail_real.png`)
            WindChimeTrackDetailCardOverlay(
              trackId: detailTrackId,
              onClose: () =>
                  ref.read(shellNavigationProvider.notifier).closeModal(),
            ),
            // W34 #7 / W42 / W43: Create / Import Playlist pill-to-card morph overlay
            // Driven by ShellNavigationState so Android Back gesture dismisses cleanly!
            if (widget.tab == LibraryTabId.playlists)
              Consumer(
                builder: (context, ref, _) {
                  final visible = ref.watch(
                    shellNavigationProvider.select(
                      (s) => s.activeModal == ActiveModalKind.createPlaylist,
                    ),
                  );
                  return WindChimeCreatePlaylistOverlay(
                    visible: visible,
                    originRect: _createPlaylistOriginRect,
                    onRenderedChanged: (rendered) {
                      if (mounted &&
                          _createPlaylistOverlayRendered != rendered) {
                        setState(
                          () => _createPlaylistOverlayRendered = rendered,
                        );
                      }
                    },
                    onClose: () =>
                        ref.read(shellNavigationProvider.notifier).closeModal(),
                    onCreatedOrImported: () =>
                        unawaited(_loadView(drill: drill)),
                  );
                },
              ),
            // W34 #7 / W43: Internal Playlist options overlay (Export / Rename / Delete)
            if (widget.tab == LibraryTabId.playlists)
              Consumer(
                builder: (context, ref, _) {
                  final selected = ref.watch(
                    shellNavigationProvider.select(
                      (s) => s.activeModal == ActiveModalKind.playlistDetail
                          ? s.selectedPlaylist
                          : null,
                    ),
                  );
                  return WindChimePlaylistDetailOverlay(
                    playlist: selected,
                    onClose: () =>
                        ref.read(shellNavigationProvider.notifier).closeModal(),
                    onMutated: () => unawaited(_loadView(drill: drill)),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Embedded in-card top path / breadcrumb header for Folder, Playlist, Album,
  /// Artist, AlbumArtist, and Genre views — present at BOTH root and sub-item levels
  /// for visual continuity and zero vertical layout jump!
  Widget _buildEmbeddedPathHeader(
    LibraryDrillDown? drill,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    final tab = widget.tab;
    if (tab == LibraryTabId.folders && drill?.groupId == null) {
      final stack = drill?.folderStack ?? const <String>[];
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: SizedBox(
              height: 32,
              child: Row(
                children: [
                  if (stack.isNotEmpty) ...[
                    WindChimeTactileButton(
                      useGlassContainer: true,
                      width: 30,
                      height: 30,
                      minTouchSize: 34,
                      circularHitTest: true,
                      borderRadius: BorderRadius.circular(15),
                      pressedScale: WindChimeMotion.scaleButtonPress,
                      semanticLabel: l10n.returnParentDir,
                      onTap: () => ref
                          .read(shellNavigationProvider.notifier)
                          .consumeBack(),
                      builder: (_, fg, _) => WindChimeIcon(
                        WindChimeIconData.chevronBack,
                        size: 16,
                        color: fg,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: WindChimeFeatherMask(
                      preset: WindChimeFeatherPreset.horizontal8,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        children: [
                          _crumbChip(
                            label: l10n.musicRootDir,
                            active: stack.isEmpty,
                            glass: glass,
                            onTap: () => ref
                                .read(shellNavigationProvider.notifier)
                                .jumpFolderBreadcrumb(-1),
                          ),
                          for (var i = 0; i < stack.length; i++) ...[
                            Center(
                              child: Icon(
                                Icons.chevron_right_rounded,
                                size: 15,
                                color: glass.foregroundMutedColor,
                              ),
                            ),
                            _crumbChip(
                              label: stack[i]
                                      .split(RegExp(r'[/\\]'))
                                      .where((s) => s.isNotEmpty)
                                      .lastOrNull ??
                                  stack[i],
                              active: i == stack.length - 1,
                              glass: glass,
                              onTap: () => ref
                                  .read(shellNavigationProvider.notifier)
                                  .jumpFolderBreadcrumb(i),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(horizontal: 18),
            color: glass.dividerColor,
          ),
        ],
      );
    }

    // Root-level path indicator for drillable group tabs (Playlists / Artists / Albums / Album Artists / Genres)
    if (drill == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: SizedBox(
              height: 32,
              child: Row(
                children: [
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.libraryTabLabel(tab),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                  ),
                  if (!_loading)
                    Text(
                      l10n.groupCountLabel(_totalTrackCount),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: glass.foregroundMutedColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Container(
            height: 1,
            margin: const EdgeInsets.symmetric(horizontal: 18),
            color: glass.dividerColor,
          ),
        ],
      );
    }

    final parentLabel = l10n.libraryTabLabel(drill.tab);
    final drillTitle = l10n.localizeGroupTitle(drill.tab, drill.title);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: SizedBox(
            height: 32,
            child: Row(
              children: [
                WindChimeTactileButton(
                  useGlassContainer: true,
                  width: 30,
                  height: 30,
                  minTouchSize: 34,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(15),
                  pressedScale: WindChimeMotion.scaleButtonPress,
                  semanticLabel: l10n.returnToTab(parentLabel),
                  onTap: () =>
                      ref.read(shellNavigationProvider.notifier).consumeBack(),
                  builder: (_, fg, _) => WindChimeIcon(
                    WindChimeIconData.chevronBack,
                    size: 16,
                    color: fg,
                  ),
                ),
                const SizedBox(width: 10),
                GestureDetector(
                  onTap: () =>
                      ref.read(shellNavigationProvider.notifier).consumeBack(),
                  child: Text(
                    parentLabel,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: glass.foregroundMutedColor,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 15,
                  color: glass.foregroundMutedColor,
                ),
                Expanded(
                  child: Text(
                    drillTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: glass.foregroundStrongColor,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.trackCountLabel(_totalTrackCount),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: glass.foregroundMutedColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        Container(
          height: 1,
          margin: const EdgeInsets.symmetric(horizontal: 18),
          color: glass.dividerColor,
        ),
      ],
    );
  }

  Widget _crumbChip({
    required String label,
    required bool active,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active
                  ? glass.foregroundStrongColor
                  : glass.foregroundMutedColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMainContent({
    required LibraryDrillDown? drill,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required double bottomPad,
  }) {
    final tab = widget.tab;

    if (_loading &&
        _tracks.isEmpty &&
        _groups.isEmpty &&
        _playlists.isEmpty &&
        _folderListing == null) {
      return Center(child: CircularProgressIndicator(color: glass.accentColor));
    }
    if (_error != null) {
      return Center(
        child: Text(
          l10n.libraryLoadFailed(_error!),
          textAlign: TextAlign.center,
          style: TextStyle(color: glass.foregroundColor),
        ),
      );
    }

    // Folder View (subfolders + `.m3u` playlists + paginated direct tracks)
    if (tab == LibraryTabId.folders &&
        drill?.groupId == null &&
        _folderListing != null) {
      final listing = _folderListing!;
      final empty =
          listing.folders.isEmpty &&
          listing.playlists.isEmpty &&
          _tracks.isEmpty;
      if (empty) {
        return _buildEmptyLibraryPrompt(tab, drill, glass, l10n);
      }
      return NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (_hasMoreTracks &&
              !_loading &&
              notification.metrics.pixels >=
                  notification.metrics.maxScrollExtent - 320) {
            unawaited(_loadView(drill: drill, append: true));
          }
          return false;
        },
        child: WindChimeFeatherMask(
          preset: WindChimeFeatherPreset.vertical25,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 10)),
              if (listing.folders.isNotEmpty)
                SliverFixedExtentList.builder(
                  itemExtent: _groupRowExtent,
                  itemCount: listing.folders.length,
                  itemBuilder: (context, index) =>
                      _buildFolderRow(listing.folders[index], glass),
                ),
              if (listing.playlists.isNotEmpty)
                SliverFixedExtentList.builder(
                  itemExtent: _groupRowExtent,
                  itemCount: listing.playlists.length,
                  itemBuilder: (context, index) =>
                      _buildFolderPlaylistRow(listing.playlists[index], glass),
                ),
              if (_tracks.isNotEmpty)
                SliverFixedExtentList.builder(
                  itemExtent: _trackRowExtent,
                  itemCount: _tracks.length,
                  itemBuilder: (context, index) {
                    final track = _tracks[index];
                    return _LibraryTrackRow(
                      track: track,
                      artistLabel: l10n.localizeArtist(track.artistDisplay),
                      detailSemanticLabel: l10n.trackDetailsLabel,
                      onTapPlay: () => unawaited(
                        _playTrackFromCurrentView(
                          drill: drill,
                          track: track,
                          fallbackList: _tracks,
                          fallbackIndex: index,
                        ),
                      ),
                      onTapDetail: () => ref
                          .read(shellNavigationProvider.notifier)
                          .openTrackDetail(track.id),
                    );
                  },
                ),
              SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
            ],
          ),
        ),
      );
    }

    // W34 #7: Dual-zone Playlists tab (Internal + External "来自 xxx" + pinned bottom Create button)
    if (tab == LibraryTabId.playlists && drill == null) {
      return _buildDualZonePlaylistsView(glass, l10n, bottomPad);
    }

    // Grouped Dimension View (Artist / Album / AlbumArtist / Genre)
    if (_groups.isNotEmpty) {
      return WindChimeFeatherMask(
        preset: WindChimeFeatherPreset.vertical25,
        child: CustomScrollView(
          controller: _scrollController,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.only(top: 10, bottom: bottomPad),
              sliver: SliverFixedExtentList.builder(
                itemExtent: _groupRowExtent,
                itemCount: _groups.length,
                itemBuilder: (context, index) {
                  final g = _groups[index];
                  return _buildGroupRow(g, tab, glass, l10n);
                },
              ),
            ),
          ],
        ),
      );
    }

    if (_tracks.isEmpty) {
      return _buildEmptyLibraryPrompt(tab, drill, glass, l10n);
    }

    // Virtualized Flat Track List (`SliverFixedExtentList`, NO per-row glass borders!)
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (_hasMoreTracks &&
            !_loading &&
            notification.metrics.pixels >=
                notification.metrics.maxScrollExtent - 320) {
          unawaited(_loadView(drill: drill, append: true));
        }
        return false;
      },
      child: WindChimeFeatherMask(
        preset: WindChimeFeatherPreset.vertical25,
        child: CustomScrollView(
          key: PageStorageKey<String>(
            'tracks_${tab.key}_${drill?.groupId ?? "root"}',
          ),
          controller: _scrollController,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.only(
                top: drill != null ? 10 : 16,
                bottom: bottomPad,
              ),
              sliver: SliverFixedExtentList.builder(
                itemExtent: _trackRowExtent,
                itemCount: _tracks.length,
                itemBuilder: (context, index) {
                  final track = _tracks[index];
                  return _LibraryTrackRow(
                    track: track,
                    artistLabel: l10n.localizeArtist(track.artistDisplay),
                    detailSemanticLabel: l10n.trackDetailsLabel,
                    onTapPlay: () => unawaited(
                      _playTrackFromCurrentView(
                        drill: drill,
                        track: track,
                        fallbackList: _tracks,
                        fallbackIndex: index,
                      ),
                    ),
                    onTapDetail: () => ref
                        .read(shellNavigationProvider.notifier)
                        .openTrackDetail(track.id),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyLibraryPrompt(
    LibraryTabId tab,
    LibraryDrillDown? drill,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    final bool isDrilled =
        drill != null &&
        (drill.groupId != null || drill.folderStack.isNotEmpty);

    late final String title;
    late final String hint;
    late final bool showAddFolderAction;

    if (tab == LibraryTabId.favorites) {
      title = l10n.noFavoritesTitle;
      hint = l10n.noFavoritesHint;
      showAddFolderAction = false;
    } else if (tab == LibraryTabId.playlists) {
      title = isDrilled ? l10n.emptyPlaylistTitle : l10n.noPlaylistsTitle;
      hint = isDrilled ? l10n.emptyPlaylistHint : l10n.noPlaylistsHint;
      showAddFolderAction = false;
    } else if (tab == LibraryTabId.hiRes) {
      title = l10n.noHiResTitle;
      hint = l10n.noHiResHint;
      showAddFolderAction = false;
    } else if (tab == LibraryTabId.dsd) {
      title = l10n.noDsdTitle;
      hint = l10n.noDsdHint;
      showAddFolderAction = false;
    } else if (isDrilled) {
      title = l10n.noTracksTitle;
      hint = l10n.emptyGroupHint;
      showAddFolderAction = false;
    } else {
      title = l10n.noTracksTitle;
      hint = l10n.noTracksHint;
      showAddFolderAction = true;
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: glass.foregroundStrongColor,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: glass.foregroundMutedColor,
              ),
            ),
            if (showAddFolderAction) ...[
              const SizedBox(height: 18),
              WindChimeTactileButton(
                useGlassContainer: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                borderRadius: BorderRadius.circular(22),
                onTap: () {
                  ref
                      .read(shellNavigationProvider.notifier)
                      .setPage(ShellPageIndex.settings);
                  ref
                      .read(shellNavigationProvider.notifier)
                      .openSettingsSubPage(SettingsSubPage.folderManager);
                },
                builder: (_, fg, _) => Text(
                  l10n.goToAddFolders,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDualZonePlaylistsView(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final internal = _playlists
        .where((p) => p.kind == PlaylistKindDto.internal)
        .toList(growable: false);
    final external = _playlists
        .where((p) => p.kind == PlaylistKindDto.external_)
        .toList(growable: false);

    // W42: Floating frosted glass button layered OVER the full-height scrolling list
    // (matches reference screenshot so playlist rows glide & blur beneath the pill!).
    return Stack(
      fit: StackFit.expand,
      children: [
        (internal.isEmpty && external.isEmpty)
            ? _buildEmptyLibraryPrompt(LibraryTabId.playlists, null, glass, l10n)
            : WindChimeFeatherMask(
                preset: WindChimeFeatherPreset.vertical25,
                child: CustomScrollView(
                  controller: _scrollController,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: [
                    const SliverToBoxAdapter(child: SizedBox(height: 10)),
                    if (internal.isNotEmpty) ...[
                      SliverToBoxAdapter(
                        child: _playlistSectionHeader(
                          l10n.internalPlaylistsSection,
                          glass,
                        ),
                      ),
                      SliverFixedExtentList.builder(
                        itemExtent: _groupRowExtent,
                        itemCount: internal.length,
                        itemBuilder: (context, index) => _buildPlaylistRow(
                          internal[index],
                          glass,
                          l10n,
                        ),
                      ),
                    ],
                    if (external.isNotEmpty) ...[
                      SliverToBoxAdapter(
                        child: _playlistSectionHeader(
                          l10n.externalPlaylistsSection,
                          glass,
                        ),
                      ),
                      SliverFixedExtentList.builder(
                        itemExtent: _groupRowExtent,
                        itemCount: external.length,
                        itemBuilder: (context, index) => _buildPlaylistRow(
                          external[index],
                          glass,
                          l10n,
                        ),
                      ),
                    ],
                    // Generous clearance so the bottom playlist row can scroll above the floating pill
                    const SliverToBoxAdapter(child: SizedBox(height: 86)),
                  ],
                ),
              ),

        // Floating frosted liquid-glass pill (`+ 创建播放列表`) hovering above the list flow.
        // Key sits on the UNSCALED outer slot (outside WindChimeTactileButton's 0.95 press
        // scale!) so measured originRect has 0.0px displacement, and backdrop blur is turned
        // OFF while morphed out to prevent double-BackdropFilter Impeller artifacts!
        Positioned(
          left: 0,
          right: 0,
          bottom: bottomPad.clamp(14.0, 20.0),
          child: Center(
            child: KeyedSubtree(
              key: _createPlaylistSlotKey,
              child: Visibility(
                visible: !_createPlaylistOverlayRendered,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: WindChimeTactileButton(
                  key: const ValueKey<String>('create_playlist_button'),
                  height: 48,
                  minTouchSize: 48,
                  borderRadius: BorderRadius.circular(24),
                  pressedScale: 0.95,
                  onTap: () {
                    WindChimeHaptics.tap();
                    Rect? originRect;
                    final slotBox =
                        _createPlaylistSlotKey.currentContext
                            ?.findRenderObject() as RenderBox?;
                    final stackBox =
                        _cardStackKey.currentContext?.findRenderObject()
                            as RenderBox?;
                    if (slotBox != null &&
                        stackBox != null &&
                        slotBox.hasSize &&
                        stackBox.hasSize) {
                      originRect =
                          slotBox.localToGlobal(
                            Offset.zero,
                            ancestor: stackBox,
                          ) &
                          slotBox.size;
                    }
                    setState(() {
                      _createPlaylistOriginRect = originRect;
                      _createPlaylistOverlayRendered = true;
                    });
                    ref
                        .read(shellNavigationProvider.notifier)
                        .openCreatePlaylistModal();
                  },
                  builder: (_, fg, _) => WindChimeGlassContainer(
                    height: 48,
                    forceBackdropBlur: !_createPlaylistOverlayRendered,
                    backdropSigma: 10,
                    padding: const EdgeInsets.fromLTRB(7, 0, 20, 0),
                    borderRadius: BorderRadius.circular(24),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        WindChimeGlassContainer(
                          width: 34,
                          height: 34,
                          borderRadius: BorderRadius.circular(17),
                          alignment: Alignment.center,
                          child: WindChimeIcon(
                            WindChimeIconData.plus,
                            size: 15,
                            color: fg,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          l10n.createPlaylistBtn,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: fg,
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
      ],
    );
  }

  Widget _playlistSectionHeader(String title, WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
          color: glass.foregroundMutedColor,
        ),
      ),
    );
  }

  Widget _buildPlaylistRow(
    PlaylistSummaryDto pl,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    final bool isInternal = pl.kind == PlaylistKindDto.internal;
    final String? fromLabel = (!isInternal &&
            pl.sourceLabel != null &&
            pl.sourceLabel!.isNotEmpty)
        ? l10n.playlistFromSource(pl.sourceLabel!)
        : null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
      child: SizedBox(
        height: 50,
        child: Row(
          children: [
            // Main open-playlist tap zone strictly isolated from trailing 3-dot detail button!
            Expanded(
              child: _FlatPressRow(
                height: 50,
                onTap: () => ref
                    .read(shellNavigationProvider.notifier)
                    .pushLibraryGroup(
                      LibraryTabId.playlists,
                      pl.id.toString(),
                      pl.name,
                    ),
                child: Padding(
                  padding: const EdgeInsets.only(left: 10, right: 6),
                  child: Row(
                    children: [
                      WindChimePlaylistCoverCollage(
                        coverPaths: pl.coverPaths,
                        size: 36,
                        borderRadius: 18,
                        circularThreeTile: true,
                        dividerColor: glass.isLightCover
                            ? const Color.fromRGBO(0, 0, 0, 0.14)
                            : const Color.fromRGBO(255, 255, 255, 0.22),
                        fallback: Container(
                          color: isInternal
                              ? glass.accentColor.withValues(alpha: 0.28)
                              : (glass.isLightCover
                                    ? const Color.fromRGBO(115, 115, 120, 0.85)
                                    : const Color.fromRGBO(255, 255, 255, 0.25)),
                          alignment: Alignment.center,
                          child: WindChimeIcon(
                            WindChimeIconData.queue,
                            size: 16,
                            color: isInternal
                                ? glass.accentColor
                                : Colors.white.withValues(alpha: 0.92),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12.5),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              pl.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                              ),
                            ),
                            if (fromLabel != null)
                              Text(
                                fromLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: glass.foregroundMutedColor,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Text(
                        '${pl.trackCount}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: glass.foregroundMutedColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (isInternal)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: WindChimeTactileButton(
                  key: ValueKey<String>('playlist_detail_${pl.id}'),
                  useGlassContainer: true,
                  width: 30,
                  height: 30,
                  minTouchSize: 34,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(15),
                  pressedScale: 0.90,
                  semanticLabel: l10n.playlistDetailSemantic,
                  onTap: () {
                    WindChimeHaptics.tap();
                    ref
                        .read(shellNavigationProvider.notifier)
                        .openPlaylistDetailModal(pl);
                  },
                  builder: (_, fg, _) => Icon(
                    Icons.more_horiz_rounded,
                    size: 16,
                    color: fg,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupRow(
    GroupSummaryDto group,
    LibraryTabId tab,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    final bool isPlaylist = tab == LibraryTabId.playlists;
    final displayTitle = l10n.localizeGroupTitle(tab, group.title);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
      child: _FlatPressRow(
        height: 50,
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushLibraryGroup(tab, group.id, group.title),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              if (group.thumbCoverPath != null &&
                  group.thumbCoverPath!.isNotEmpty &&
                  !isPlaylist)
                WindChimeCoverImage(
                  coverPath: group.thumbCoverPath,
                  size: 28,
                  borderRadius: BorderRadius.circular(14),
                  cacheDimension: 96,
                )
              else
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: glass.isLightCover
                        ? const Color.fromRGBO(115, 115, 120, 0.85)
                        : const Color.fromRGBO(255, 255, 255, 0.25),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: switch (tab) {
                    LibraryTabId.playlists => WindChimeIcon(
                      WindChimeIconData.queue,
                      size: 14,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                    LibraryTabId.artists || LibraryTabId.albumArtists => Icon(
                      Icons.person_rounded,
                      size: 15,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                    LibraryTabId.albums => Icon(
                      Icons.album_rounded,
                      size: 15,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                    LibraryTabId.genres => Icon(
                      Icons.music_note_rounded,
                      size: 15,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                    _ => WindChimeIcon(
                      WindChimeIconData.folder,
                      size: 14,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                  },
                ),
              const SizedBox(width: 12.5),
              Expanded(
                child: Text(
                  displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
              Text(
                '${group.trackCount}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: glass.foregroundMutedColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFolderRow(FolderEntryDto folder, WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
      child: _FlatPressRow(
        height: 50,
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushFolderPath(folder.path, folder.name),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: glass.isLightCover
                      ? const Color.fromRGBO(115, 115, 120, 0.85)
                      : const Color.fromRGBO(255, 255, 255, 0.25),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: WindChimeIcon(
                  WindChimeIconData.folder,
                  size: 14,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
              ),
              const SizedBox(width: 12.5),
              Expanded(
                child: Text(
                  folder.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
              Text(
                '${folder.trackCount}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.foregroundMutedColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFolderPlaylistRow(
    FolderPlaylistDto playlist,
    WindChimeGlassTheme glass,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.5),
      child: _FlatPressRow(
        height: 50,
        onTap: () => ref
            .read(shellNavigationProvider.notifier)
            .pushLibraryGroup(
              LibraryTabId.playlists,
              playlist.playlistId.toString(),
              playlist.name,
            ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: glass.isLightCover
                      ? const Color.fromRGBO(115, 115, 120, 0.85)
                      : const Color.fromRGBO(255, 255, 255, 0.25),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: WindChimeIcon(
                  WindChimeIconData.queue,
                  size: 14,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
              ),
              const SizedBox(width: 12.5),
              Expanded(
                child: Text(
                  playlist.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
              Text(
                '${playlist.trackCount}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.foregroundMutedColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Individual `.choice_bar_item` with tactile `scale(0.95)` (`200ms ease`) press bounce
/// and pure `active_color` (`300ms ease`) highlight (`choice_bar.css:67-93`).
class _ChoiceTabItem extends StatefulWidget {
  const _ChoiceTabItem({
    required this.label,
    required this.selected,
    required this.glass,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final WindChimeGlassTheme glass;
  final VoidCallback onTap;

  @override
  State<_ChoiceTabItem> createState() => _ChoiceTabItemState();
}

class _ChoiceTabItemState extends State<_ChoiceTabItem> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final targetColor = widget.selected
        ? widget.glass.accentColor
        : widget.glass.foregroundStrongColor;

    return Center(
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? WindChimeMotion.scaleContainerPress : 1.0,
            duration: const Duration(milliseconds: 200),
            curve: Curves.ease,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.ease,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: widget.selected
                    ? widget.glass.activeChipSurfaceColor
                    : Colors.transparent,
              ),
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: targetColor),
                duration: WindChimeMotion.standard,
                curve: Curves.ease,
                builder: (_, color, _) => Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 14.2,
                    fontWeight: FontWeight.w600,
                    color: color ?? targetColor,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lightweight borderless press-scaled row (`scale(0.95)`, `250ms jelly`) for Library
/// folders, playlists, and groups — zero per-row glass box overhead!
class _FlatPressRow extends StatefulWidget {
  const _FlatPressRow({
    required this.height,
    required this.onTap,
    required this.child,
  });

  final double height;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_FlatPressRow> createState() => _FlatPressRowState();
}

class _FlatPressRowState extends State<_FlatPressRow> {
  bool _pressed = false;
  Offset? _downPos;

  void _onDown(PointerDownEvent e) {
    final scrollPos = Scrollable.maybeOf(context)?.position;
    if (scrollPos != null && scrollPos.isScrollingNotifier.value) {
      _downPos = null;
      return;
    }
    _downPos = e.position;
    if (!_pressed) setState(() => _pressed = true);
  }

  void _onMove(PointerMoveEvent e) {
    if (_downPos != null && (e.position - _downPos!).distance > 8.0) {
      _downPos = null;
      if (_pressed) setState(() => _pressed = false);
    }
  }

  void _clear() {
    _downPos = null;
    if (_pressed) setState(() => _pressed = false);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: Listener(
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: (_) => _clear(),
        onPointerCancel: (_) => _clear(),
        child: AnimatedScale(
          scale: _pressed ? WindChimeMotion.scaleContainerPress : 1.0,
          duration: WindChimeMotion.medium,
          curve: WindChimeMotion.jelly,
          child: SizedBox(height: widget.height, child: widget.child),
        ),
      ),
    );
  }
}

/// 1:1 original `ref2_all_songs.png` & `get_all_songs.js` Flat 62px Track Row:
/// - **NO glass border around individual track rows** (120fps scrolling!).
/// - `32×32` cover (`25%` radius + shadow), `13.2px w700` title, `10px w400` artist,
///   3-line right-aligned neutral micro-specs (`48khz / 24bit / 1490.4kbps`), and an isolated
///   `30×30` circular `.box_color` 3-dot detail button.
class _LibraryTrackRow extends StatefulWidget {
  const _LibraryTrackRow({
    required this.track,
    required this.artistLabel,
    required this.detailSemanticLabel,
    required this.onTapPlay,
    required this.onTapDetail,
  });

  final TrackSummaryDto track;
  final String artistLabel;
  final String detailSemanticLabel;
  final VoidCallback onTapPlay;
  final VoidCallback onTapDetail;

  @override
  State<_LibraryTrackRow> createState() => _LibraryTrackRowState();
}

class _LibraryTrackRowState extends State<_LibraryTrackRow> {
  bool _rowPressed = false;
  Offset? _downPos;

  void _onDown(PointerDownEvent e) {
    final scrollPos = Scrollable.maybeOf(context)?.position;
    if (scrollPos != null && scrollPos.isScrollingNotifier.value) {
      _downPos = null;
      return;
    }
    _downPos = e.position;
    if (!_rowPressed) setState(() => _rowPressed = true);
  }

  void _onMove(PointerMoveEvent e) {
    if (_downPos != null && (e.position - _downPos!).distance > 8.0) {
      _downPos = null;
      if (_rowPressed) setState(() => _rowPressed = false);
    }
  }

  void _clear() {
    _downPos = null;
    if (_rowPressed) setState(() => _rowPressed = false);
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final specs = formatAudioSpecLines(
      sampleRateHz: widget.track.sampleRateHz,
      bitDepth: widget.track.bitDepth,
      bitrateBps: widget.track.bitrateBps,
      badge: widget.track.qualityBadge,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: AnimatedScale(
        scale: _rowPressed ? WindChimeMotion.scaleContainerPress : 1.0,
        duration: WindChimeMotion.medium,
        curve: WindChimeMotion.jelly,
        child: SizedBox(
          height: 62,
          child: Row(
            children: [
              // Main play hit area (isolated from right circular 3-dot button!)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTapPlay,
                  child: Listener(
                    onPointerDown: _onDown,
                    onPointerMove: _onMove,
                    onPointerUp: (_) => _clear(),
                    onPointerCancel: (_) => _clear(),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6, right: 6),
                      child: Row(
                        children: [
                          Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: WindChimeGlassTheme.coverThumbShadows,
                            ),
                            child: WindChimeCoverImage(
                              coverPath: widget.track.thumbCoverPath,
                              size: 32,
                              borderRadius: BorderRadius.circular(8),
                              cacheDimension: 96,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                WindChimeMarqueeText(
                                  text: widget.track.title,
                                  style: TextStyle(
                                    fontSize: 13.2,
                                    fontWeight: FontWeight.w700,
                                    height: 1.15,
                                    color: glass.foregroundStrongColor,
                                  ),
                                ),
                                const SizedBox(height: 1.5),
                                Text(
                                  widget.artistLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10,
                                    height: 1.15,
                                    color: glass.foregroundColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          // 3-line right-aligned neutral audio specs (`ref2_all_songs.png`)
                          Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _microSpec(specs.line1, glass.foregroundColor),
                              _microSpec(specs.line2, glass.foregroundColor),
                              _microSpec(specs.line3, glass.foregroundColor),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Isolated `30×30` circular glass 3-dot button (`ref2_all_songs.png`, `.box_color`)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: WindChimeTactileButton(
                  useGlassContainer: true,
                  width: 30,
                  height: 30,
                  minTouchSize: 36,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(15),
                  pressedScale: WindChimeMotion.scaleIconPress,
                  semanticLabel: widget.detailSemanticLabel,
                  onTap: widget.onTapDetail,
                  builder: (_, fg, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _tinyDot(fg),
                      const SizedBox(height: 2.5),
                      _tinyDot(fg),
                      const SizedBox(height: 2.5),
                      _tinyDot(fg),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tinyDot(Color color) {
    return Container(
      width: 2.8,
      height: 2.8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }

  Widget _microSpec(String text, Color color) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 8.2,
        height: 1.18,
        fontWeight: FontWeight.w500,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
