import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/platform_bridge.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_copywriting.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_toggle.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/app.dart' as rust_app;
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/migrate.dart' as rust_mig;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 3: Pure Native Settings Hub (D2: no `ui_mode` selector; D3: no dual-kernel
/// wizard; D8: real output sample rate diagnostics; D9: multi-folder manager;
/// About `ヽ(=^･ω･^=)丿` easter egg & 4-line ASCII cat).
class WindChimeSettingsPage extends ConsumerStatefulWidget {
  const WindChimeSettingsPage({super.key});

  @override
  ConsumerState<WindChimeSettingsPage> createState() =>
      _WindChimeSettingsPageState();
}

class _WindChimeSettingsPageState extends ConsumerState<WindChimeSettingsPage> {
  List<LibraryRootDto> _roots = const [];
  List<SuggestedMusicDir> _suggestedDirs = const [];
  PlatformPermissions _permissions = PlatformPermissions.desktopDefault;
  AudioDiagnosticsDto? _audioDiag;
  int _notifRebuildCount = 0;

  final TextEditingController _manualPathController = TextEditingController();
  final TextEditingController _legacyDirController = TextEditingController(
    text: '/storage/emulated/0/Download/铃音',
  );
  MigrationReportDto? _migrationReport;
  String? _migrationError;
  bool _migrationBusy = false;
  SettingsSubPage _activeLevel2 = SettingsSubPage.uiAppearance;
  ProviderSubscription<SettingsSubPage>? _subPageSub;
  ProviderSubscription<int>? _rootsVersionSub;

  @override
  void initState() {
    super.initState();
    final initialSub = ref.read(shellNavigationProvider).settingsSubPage;
    if (initialSub != SettingsSubPage.root &&
        initialSub != SettingsSubPage.blurSlider) {
      _activeLevel2 = initialSub;
    }
    _syncSubPageData(initialSub);

    _subPageSub = ref.listenManual<SettingsSubPage>(
      shellNavigationProvider.select((s) => s.settingsSubPage),
      (_, next) => _syncSubPageData(next),
    );
    _rootsVersionSub = ref.listenManual<int>(
      librarySyncProvider.select((s) => s.rootsRevision),
      (_, _) {
        if (ref.read(shellNavigationProvider).settingsSubPage ==
            SettingsSubPage.folderManager) {
          unawaited(_refreshFoldersData());
        }
      },
    );
  }

  void _syncSubPageData(SettingsSubPage sub) {
    if (sub == SettingsSubPage.folderManager) {
      unawaited(_refreshFoldersData());
    } else if (sub == SettingsSubPage.audioDiagnostics) {
      unawaited(_refreshDiagnostics());
    }
  }

  @override
  void dispose() {
    _subPageSub?.close();
    _rootsVersionSub?.close();
    _manualPathController.dispose();
    _legacyDirController.dispose();
    super.dispose();
  }

  Future<void> _refreshFoldersData() async {
    try {
      final roots = await rust_lib.listLibraryRoots();
      final perms = await WindChimePlatformBridge.instance.checkPermissions();
      final suggested = await WindChimePlatformBridge.instance
          .getSuggestedMusicDirs();
      if (!mounted) return;
      setState(() {
        _roots = roots;
        _permissions = perms;
        _suggestedDirs = suggested;
      });
    } catch (_) {
      // Safe no-op in headless widget tests
    }
  }

  Future<void> _refreshDiagnostics() async {
    try {
      final diag = await rust_app.getAudioDiagnostics();
      final notifs = await WindChimePlatformBridge.instance
          .getNotificationRebuildCount();
      if (!mounted) return;
      setState(() {
        _audioDiag = diag;
        _notifRebuildCount = notifs;
      });
    } catch (_) {
      // Safe no-op
    }
  }

  Future<void> _startScan({required bool fullRescan}) async {
    final sync = ref.read(librarySyncProvider);
    if (sync.scanning) return;
    HapticFeedback.lightImpact();
    try {
      await rust_lib.startScan(fullRescan: fullRescan);
    } catch (e) {
      ref.read(toastProvider.notifier).show('启动扫描失败：$e');
    }
  }

  Future<void> _addFolder(
    String path,
    String displayName,
    LibraryRootKindDto kind,
  ) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    try {
      await rust_lib.addLibraryRoot(
        path: trimmed,
        displayName: displayName.isEmpty ? trimmed : displayName,
        kind: kind,
      );
      _manualPathController.clear();
      await _refreshFoldersData();
      ref.read(toastProvider.notifier).show('已添加目录：$displayName，正在自动扫描…');
      // Auto-trigger incremental scan so newly added folders appear immediately in Library!
      unawaited(_startScan(fullRescan: false));
    } catch (e) {
      ref.read(toastProvider.notifier).show('添加目录失败：$e');
    }
  }

  Future<void> _pickFolderViaSaf() async {
    final picked = await WindChimePlatformBridge.instance.pickDirectory();
    if (picked == null || picked.isEmpty) return;
    final name = picked
            .split(RegExp(r'[/\\]'))
            .where((s) => s.isNotEmpty)
            .lastOrNull ??
        picked;
    await _addFolder(picked, name, LibraryRootKindDto.userFolder);
  }

  Future<void> _runMigration({required bool execute}) async {
    final dir = _legacyDirController.text.trim();
    if (dir.isEmpty) return;
    setState(() {
      _migrationBusy = true;
      _migrationError = null;
    });
    try {
      final report = execute
          ? await rust_mig.executeLegacyMigration(legacyDir: dir)
          : await rust_mig.dryRunLegacyMigration(legacyDir: dir);
      if (!mounted) return;
      setState(() {
        _migrationReport = report;
        _migrationBusy = false;
      });
      if (execute) {
        ref.read(toastProvider.notifier).show(WindChimeCopy.toastMigrationDone);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _migrationError = e.toString();
        _migrationBusy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(shellNavigationProvider);
    final glass = WindChimeGlassTheme.of(context);
    final media = MediaQuery.of(context);
    final contentWidth = (media.size.width * 0.90).clamp(280.0, 520.0);

    final sub = nav.settingsSubPage;
    if (sub != SettingsSubPage.root && sub != SettingsSubPage.blurSlider) {
      _activeLevel2 = sub;
    }

    // Exact `setting.css:1-23` & `setting/js/function.js:8-19` 3-column horizontal track:
    // `translateX(0 / -100% / -200%)` over `300ms cubic-bezier(0.175, 0.885, 0.32, 1.275)`
    // with ZERO opacity fade and ZERO scale!
    final int pageIndex = switch (sub) {
      SettingsSubPage.root => 0,
      SettingsSubPage.blurSlider => 2,
      _ => 1,
    };

    final double subPageBottomPad = media.padding.bottom + 36.0;

    return Padding(
      padding: EdgeInsets.only(top: media.padding.top + 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final fullWidth = constraints.maxWidth;
          final fullHeight = constraints.maxHeight;

          return ClipRect(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: pageIndex.toDouble()),
              duration: WindChimeMotion.standard,
              curve: WindChimeMotion.jelly,
              builder: (context, trackPos, _) {
                final showLevel1 = pageIndex == 0 || trackPos < 0.995;
                final showLevel2 =
                    pageIndex == 1 || (trackPos > 0.005 && trackPos < 1.995);
                final showLevel3 =
                    pageIndex == 2 ||
                    (_activeLevel2 == SettingsSubPage.uiAppearance &&
                        trackPos > 1.005);

                return OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: fullWidth * 3,
                  maxWidth: fullWidth * 3,
                  minHeight: fullHeight,
                  maxHeight: fullHeight,
                  child: Transform.translate(
                    offset: Offset(-trackPos * fullWidth, 0),
                    child: Row(
                      children: [
                        // Column 0 (0%): Level-1 Root Settings Menu
                        SizedBox(
                          width: fullWidth,
                          height: fullHeight,
                          child: showLevel1
                              ? RepaintBoundary(
                                  child: IgnorePointer(
                                    ignoring: pageIndex != 0,
                                    child: Center(
                                      child: SizedBox(
                                        width: contentWidth,
                                        child: _buildRootPage(
                                          glass,
                                          nav,
                                          media.padding.bottom + 140,
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),

                        // Column 1 (-100%): Active Level-2 Subpage
                        SizedBox(
                          width: fullWidth,
                          height: fullHeight,
                          child: showLevel2
                              ? RepaintBoundary(
                                  child: IgnorePointer(
                                    ignoring: pageIndex != 1,
                                    child: Center(
                                      child: SizedBox(
                                        width: contentWidth,
                                        child: _buildLevel2Page(
                                          _activeLevel2,
                                          glass,
                                          subPageBottomPad,
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),

                        // Column 2 (-200%): Level-3 Background Blur Slider
                        SizedBox(
                          width: fullWidth,
                          height: fullHeight,
                          child: showLevel3
                              ? RepaintBoundary(
                                  child: IgnorePointer(
                                    ignoring: pageIndex != 2,
                                    child: Center(
                                      child: SizedBox(
                                        width: contentWidth,
                                        child: _buildBlurSliderPage(
                                          glass,
                                          subPageBottomPad,
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildLevel2Page(
    SettingsSubPage sub,
    WindChimeGlassTheme glass,
    double bottomPad,
  ) {
    return switch (sub) {
      SettingsSubPage.uiAppearance => _buildUiAppearancePage(glass, bottomPad),
      SettingsSubPage.audioDiagnostics =>
        _buildAudioDiagnosticsPage(glass, bottomPad),
      SettingsSubPage.folderManager =>
        _buildFolderManagerPage(glass, bottomPad),
      SettingsSubPage.migration => _buildMigrationPage(glass, bottomPad),
      SettingsSubPage.about => _buildAboutPage(glass, bottomPad),
      _ => _buildUiAppearancePage(glass, bottomPad),
    };
  }

  // -------------------------------------------------------------------------
  // Page 3.0: Root Settings Hub
  // -------------------------------------------------------------------------

  Widget _buildRootPage(
    WindChimeGlassTheme glass,
    ShellNavigationState nav,
    double bottomPad,
  ) {
    final sync = ref.watch(librarySyncProvider);

    return WindChimeFeatherMask(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.root),
      preset: WindChimeFeatherPreset.vertical25,
      child: ListView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.only(top: 6, bottom: bottomPad),
        children: [
          // Circular 100×100 Glass Gear Crest + Title (`setting.css:26-55` / `ref_p3.png`)
          Center(
            child: Column(
              children: [
                const SizedBox(height: 16),
                WindChimeGlassContainer(
                  width: 96,
                  height: 96,
                  borderRadius: BorderRadius.circular(48),
                  alignment: Alignment.center,
                  child: WindChimeIcon(
                    WindChimeIconData.settingsGear,
                    size: 52,
                    color: glass.foregroundColor,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '设置',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 26),

          // Dual Core Card: UI Appearance | Audio & Diagnostics (`setting_config`: 100px)
          WindChimeGlassContainer(
            height: 98,
            borderRadius: BorderRadius.circular(25),
            child: Row(
              children: [
                Expanded(
                  child: WindChimeTactileButton(
                    pressedScale: WindChimeMotion.scaleContainerPress,
                    onTap: () => ref
                        .read(shellNavigationProvider.notifier)
                        .openSettingsSubPage(SettingsSubPage.uiAppearance),
                    builder: (_, fg, _) => Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        WindChimeIcon(
                          WindChimeIconData.monitorUi,
                          size: 27,
                          color: fg,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'UI 外观设置',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: fg,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Container(
                  width: 2,
                  height: 40,
                  decoration: BoxDecoration(
                    color: glass.dividerColor,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
                Expanded(
                  child: WindChimeTactileButton(
                    pressedScale: WindChimeMotion.scaleContainerPress,
                    onTap: () {
                      unawaited(_refreshDiagnostics());
                      ref
                          .read(shellNavigationProvider.notifier)
                          .openSettingsSubPage(SettingsSubPage.audioDiagnostics);
                    },
                    builder: (_, fg, _) => Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        WindChimeIcon(
                          WindChimeIconData.settingsGear,
                          size: 27,
                          color: fg,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '音频与诊断',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: fg,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Quick Scan & Full Rescan Capsules (Full Rescan wires confirm dialog — fixes B8!)
          _settingsRow(
            glass: glass,
            icon: Icons.bolt_rounded,
            title: '快速扫描曲库',
            subtitle: sync.scanning && !sync.fullRescan
                ? '扫描中 ${sync.scanned}/${sync.total}...'
                : '增量识别新增与变更音频',
            trailing: sync.scanning && !sync.fullRescan
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: glass.accentColor,
                    ),
                  )
                : null,
            onTap: () => unawaited(_startScan(fullRescan: false)),
          ),
          const SizedBox(height: 10),
          _settingsRow(
            glass: glass,
            icon: Icons.refresh_rounded,
            title: '完整扫描曲库',
            subtitle: sync.scanning && sync.fullRescan
                ? '重建中 ${sync.scanned}/${sync.total}...'
                : '重新解析全部元数据与封面',
            trailing: sync.scanning && sync.fullRescan
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: glass.accentColor,
                    ),
                  )
                : null,
            onTap: () {
              if (sync.scanning) return;
              ref
                  .read(shellNavigationProvider.notifier)
                  .openConfirmDialog(
                    ConfirmDialogPayload(
                      title: '确认完整扫描曲库？',
                      message: '将重新提取全部音乐文件的元数据与封面缓存，曲库较大时可能需要数秒。',
                      confirmLabel: '开始完整扫描',
                      onConfirm: () => unawaited(_startScan(fullRescan: true)),
                    ),
                  );
            },
          ),
          const SizedBox(height: 10),

          // D9 Multi-Folder Manager
          _settingsRow(
            glass: glass,
            icon: Icons.folder_copy_outlined,
            title: '曲库文件夹管理',
            subtitle: '自由添加多个本地音乐目录与授权',
            onTap: () {
              unawaited(_refreshFoldersData());
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.folderManager);
            },
          ),
          const SizedBox(height: 10),

          // v0.8 Two-Phase Read-Only Migration
          _settingsRow(
            glass: glass,
            icon: Icons.move_down_rounded,
            title: '迁移旧版 v0.8 数据',
            subtitle: '只读导入收藏、播放队列、进度与主题色',
            onTap: () => ref
                .read(shellNavigationProvider.notifier)
                .openSettingsSubPage(SettingsSubPage.migration),
          ),
          const SizedBox(height: 10),

          // Interactive 3-Step Gesture Playground (re-openable anytime, doc/01 §5)
          _settingsRow(
            glass: glass,
            icon: Icons.touch_app_rounded,
            title: '手势交互小课堂',
            subtitle: '随时体验迷你栏切歌、长按精调与队列单手柄操作',
            onTap: () => ref
                .read(shellNavigationProvider.notifier)
                .openModal(ActiveModalKind.onboarding),
          ),
          const SizedBox(height: 10),

          // About with Cat-Fox Easter Egg (`ヽ(=^･ω･^=)丿` until leaving Settings, doc/01 §3.2)
          _settingsRow(
            glass: glass,
            icon: Icons.pets_rounded,
            title: nav.aboutEasterEggTriggered
                ? WindChimeCopy.menuAboutEasterEgg
                : '关于铃音',
            subtitle: WindChimeCopy.pageAboutSlogan,
            onTap: () => ref
                .read(shellNavigationProvider.notifier)
                .openSettingsSubPage(SettingsSubPage.about),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.1: UI Appearance Settings (Taskbar hidden automatically!)
  // -------------------------------------------------------------------------

  Widget _buildUiAppearancePage(WindChimeGlassTheme glass, double bottomPad) {
    final prefs = ref.watch(uiPrefsProvider);

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.uiAppearance),
      children: [
        _subPageHeader('UI 外观设置', glass),
        const SizedBox(height: 14),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
            children: [
              // Button Press Highlight Toggle
              WindChimeGlassContainer(
                height: 60,
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '允许图标点击高亮',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            '按下按键时瞬间绽放主题强调色光晕',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: glass.foregroundMutedColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                    WindChimeGlassToggle(
                      value: prefs.buttonHighlightEnabled,
                      onChanged: (v) => unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setButtonHighlight(v),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Accent Color Row with Reset to Sakura Pink (#F4C6CE) + HSV Picker
              WindChimeGlassContainer(
                height: 64,
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => ref
                            .read(shellNavigationProvider.notifier)
                            .openModal(ActiveModalKind.colorPicker),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '修改主题色',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                              ),
                            ),
                            Text(
                              '支持 HSV 拾色与当前封面三分主色',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: glass.foregroundMutedColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    WindChimeTactileButton(
                      useGlassContainer: true,
                      height: 30,
                      minTouchSize: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      borderRadius: BorderRadius.circular(15),
                      onTap: () => unawaited(
                        ref.read(uiPrefsProvider.notifier).resetAccentColor(),
                      ),
                      builder: (_, fg, _) => Text(
                        '樱花粉',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GestureDetector(
                      onTap: () => ref
                          .read(shellNavigationProvider.notifier)
                          .openModal(ActiveModalKind.colorPicker),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: prefs.accentColor,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.8),
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Background Blur Intensity Row -> Full-bleed Slider Page
              _settingsRow(
                glass: glass,
                icon: Icons.blur_on_rounded,
                title: '背景模糊度',
                subtitle: prefs.blurIntensity <= 10
                    ? '已自动启用二级局部毛玻璃保护可读性'
                    : '调节全屏专辑封面氛围模糊强度',
                trailing: Text(
                  '${prefs.blurIntensity.round()}px',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: glass.accentColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                onTap: () => ref
                    .read(shellNavigationProvider.notifier)
                    .openSettingsSubPage(SettingsSubPage.blurSlider),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.2: Handle-Free Full-Fill Liquid Blur Slider (0px..50px, Taskbar hidden!)
  // -------------------------------------------------------------------------

  Widget _buildBlurSliderPage(WindChimeGlassTheme glass, double bottomPad) {
    final blur = ref.watch(uiPrefsProvider.select((s) => s.blurIntensity));

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.blurSlider),
      children: [
        _subPageHeader('背景模糊度', glass),
        const Spacer(),
        Text(
          '${blur.round()} px',
          style: TextStyle(
            fontSize: 38,
            fontWeight: FontWeight.w700,
            color: glass.foregroundStrongColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 8),
        WindChimeGlassContainer(
          borderRadius: BorderRadius.circular(18),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Text(
            blur <= 10.0
                ? 'blur ≤ 10px：已自动开启二级局部毛玻璃 (材质 D)'
                : 'blur > 10px：零离屏开销纯内发光渲染',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: blur <= 10.0
                  ? glass.accentColor
                  : glass.foregroundColor,
            ),
          ),
        ),
        const SizedBox(height: 28),
        // Full-fill handle-free liquid capsule slider
        LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            void updateBlur(double dx, {bool commit = false}) {
              final next = ((dx / w).clamp(0.0, 1.0)) * 50.0;
              if (commit) {
                unawaited(
                  ref.read(uiPrefsProvider.notifier).commitBlurIntensity(next),
                );
              } else {
                ref.read(uiPrefsProvider.notifier).setBlurIntensityPreview(next);
              }
            }

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => updateBlur(d.localPosition.dx, commit: true),
              onHorizontalDragUpdate: (d) => updateBlur(d.localPosition.dx),
              onHorizontalDragEnd: (_) => unawaited(
                ref.read(uiPrefsProvider.notifier).commitBlurIntensity(blur),
              ),
              child: WindChimeGlassContainer(
                height: 46,
                borderRadius: BorderRadius.circular(23),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: (blur / 50.0).clamp(0.0, 1.0),
                      child: Container(
                        decoration: BoxDecoration(
                          color: glass.accentColor.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(23),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '0px 清晰',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            '50px 氛围',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        SizedBox(height: bottomPad + 48),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.3: Audio Diagnostics & Advanced Output Backend Fallback (D3 / D8 / D11)
  // -------------------------------------------------------------------------

  Widget _buildAudioDiagnosticsPage(
    WindChimeGlassTheme glass,
    double bottomPad,
  ) {
    final prefs = ref.watch(uiPrefsProvider);
    final diag = _audioDiag ?? ref.watch(engineBootstrapProvider).diagnostics;

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.audioDiagnostics),
      children: [
        _subPageHeader('音频与诊断', glass),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
            children: [
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '风铃 Rust 音频引擎实时状态',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    const SizedBox(height: 10),
                    _diagLine(
                      '当前输出后端',
                      diag?.activeBackend.name ?? '未初始化',
                      glass,
                    ),
                    _diagLine(
                      '源文件采样率',
                      diag?.sourceSampleRateHz != null
                          ? '${diag!.sourceSampleRateHz} Hz'
                          : '--',
                      glass,
                    ),
                    _diagLine(
                      '设备真实输出采样率 (D8)',
                      diag?.actualOutputSampleRateHz != null
                          ? '${diag!.actualOutputSampleRateHz} Hz'
                          : '--',
                      glass,
                    ),
                    _diagLine(
                      '实时回调欠载 (xrun)',
                      '${diag?.xrunCount ?? BigInt.zero}',
                      glass,
                    ),
                    _diagLine(
                      '前台通知重建次数 (节流检验)',
                      '$_notifRebuildCount',
                      glass,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '高级输出后端回退',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '默认自动优先使用 AAudio 低延迟通道，如遇老机型蓝牙兼容性问题可手动回退。',
                      style: TextStyle(
                        fontSize: 12,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final opt in AudioBackendPreferenceDto.values)
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            minTouchSize: 40,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            borderRadius: BorderRadius.circular(18),
                            isActive: prefs.audioBackendPref == opt,
                            onTap: () => unawaited(
                              ref
                                  .read(uiPrefsProvider.notifier)
                                  .setAudioBackendPreference(opt),
                            ),
                            builder: (_, fg, _) => Text(
                              switch (opt) {
                                AudioBackendPreferenceDto.auto => '自动推荐',
                                AudioBackendPreferenceDto.aAudio => 'AAudio',
                                AudioBackendPreferenceDto.openSlEs =>
                                  'OpenSL ES',
                                AudioBackendPreferenceDto.audioTrack =>
                                  'AudioTrack',
                              },
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.4: Multi-Folder Library Roots Manager (D9)
  // -------------------------------------------------------------------------

  Widget _buildFolderManagerPage(WindChimeGlassTheme glass, double bottomPad) {
    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.folderManager),
      children: [
        _subPageHeader('曲库文件夹管理', glass),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
            children: [
              // Android Storage Permissions Panel
              if (WindChimePlatformBridge.instance.isAndroidHost) ...[
                WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '本地存储权限状态',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '音频读取：${_permissions.audio ? "已授权" : "未授权"} · 全盘直读 (.dsf/.dff/.m3u)：${_permissions.allFiles ? "已开启" : "未开启"}',
                        style: TextStyle(
                          fontSize: 12,
                          color: glass.foregroundMutedColor,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              height: 38,
                              borderRadius: BorderRadius.circular(19),
                              onTap: () async {
                                final res = await WindChimePlatformBridge
                                    .instance
                                    .requestAudioPermissions();
                                if (mounted) setState(() => _permissions = res);
                              },
                              builder: (_, fg, _) => Text(
                                '请求媒体权限',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: fg,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              height: 38,
                              borderRadius: BorderRadius.circular(19),
                              isActive: !_permissions.allFiles,
                              onTap: () async {
                                final res = await WindChimePlatformBridge
                                    .instance
                                    .requestAllFilesAccess();
                                if (mounted) setState(() => _permissions = res);
                              },
                              builder: (_, fg, _) => Text(
                                '开启全盘直读',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: fg,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Add Folder Actions (SAF picker + manual path input)
              Row(
                children: [
                  if (WindChimePlatformBridge.instance.isAndroidHost)
                    Expanded(
                      child: WindChimeTactileButton(
                        useGlassContainer: true,
                        height: 44,
                        borderRadius: BorderRadius.circular(22),
                        onTap: () => unawaited(_pickFolderViaSaf()),
                        builder: (_, fg, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.create_new_folder_rounded,
                              size: 18,
                              color: fg,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '选择本地文件夹',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              WindChimeGlassContainer(
                height: 44,
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.only(left: 14, right: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _manualPathController,
                        style: TextStyle(
                          fontSize: 13,
                          color: glass.foregroundStrongColor,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          hintText: '手动输入目录路径（如 /storage/emulated/0/Music）',
                          hintStyle: TextStyle(
                            fontSize: 12,
                            color: glass.foregroundMutedColor,
                          ),
                        ),
                      ),
                    ),
                    WindChimeTactileButton(
                      useGlassContainer: true,
                      minTouchSize: 36,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      borderRadius: BorderRadius.circular(16),
                      onTap: () {
                        final p = _manualPathController.text.trim();
                        if (p.isEmpty) return;
                        final name = p
                                .split(RegExp(r'[/\\]'))
                                .where((s) => s.isNotEmpty)
                                .lastOrNull ??
                            p;
                        unawaited(
                          _addFolder(p, name, LibraryRootKindDto.userFolder),
                        );
                      },
                      builder: (_, fg, _) => Text(
                        '添加',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: fg,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Suggested Common Directories on Android
              if (_suggestedDirs.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in _suggestedDirs)
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        minTouchSize: 36,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => unawaited(
                          _addFolder(
                            s.path,
                            s.displayName,
                            s.kind == 'legacy_download_dir'
                                ? LibraryRootKindDto.legacyDownloadDir
                                : LibraryRootKindDto.userFolder,
                          ),
                        ),
                        builder: (_, fg, _) => Text(
                          '+ ${s.displayName}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: fg,
                          ),
                        ),
                      ),
                  ],
                ),
              ],

              const SizedBox(height: 14),
              Text(
                '已配置的音乐目录 (${_roots.length})',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundColor,
                ),
              ),
              const SizedBox(height: 8),
              if (_roots.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      '暂未添加任何音乐目录',
                      style: TextStyle(color: glass.foregroundMutedColor),
                    ),
                  ),
                )
              else
                for (final root in _roots) ...[
                  WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(20),
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                root.displayName,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: glass.foregroundStrongColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                root.path,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: glass.foregroundMutedColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        WindChimeGlassToggle(
                          value: root.enabled,
                          width: 44,
                          height: 26,
                          onChanged: (en) async {
                            await rust_lib.setLibraryRootEnabled(
                              rootId: root.id,
                              enabled: en,
                            );
                            await _refreshFoldersData();
                            unawaited(_startScan(fullRescan: false));
                          },
                        ),
                        WindChimeTactileButton(
                          minTouchSize: 40,
                          pressedScale: WindChimeMotion.scaleIconPress,
                          onTap: () async {
                            await rust_lib.removeLibraryRoot(rootId: root.id);
                            await _refreshFoldersData();
                            ref
                                .read(toastProvider.notifier)
                                .show('已移除目录：${root.displayName}');
                          },
                          builder: (_, _, _) => Icon(
                            Icons.delete_outline_rounded,
                            size: 20,
                            color: glass.warningColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.5: Legacy v0.8 Two-Phase Read-Only Migrator
  // -------------------------------------------------------------------------

  Widget _buildMigrationPage(WindChimeGlassTheme glass, double bottomPad) {
    final rep = _migrationReport;
    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.migration),
      children: [
        _subPageHeader('迁移旧版 v0.8 数据', glass),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
            children: [
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '两阶段只读安全迁移（绝不改动旧文件）',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '仅读取 like.json、play_list.json、audio_player.json、config.json 与主题偏好。请先预检对账，再执行导入。',
                      style: TextStyle(
                        fontSize: 12,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                    const SizedBox(height: 12),
                    WindChimeGlassContainer(
                      height: 42,
                      borderRadius: BorderRadius.circular(16),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Center(
                        child: TextField(
                          controller: _legacyDirController,
                          style: TextStyle(
                            fontSize: 13,
                            color: glass.foregroundStrongColor,
                          ),
                          decoration: const InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '旧版配置根目录路径',
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: WindChimeTactileButton(
                            useGlassContainer: true,
                            height: 42,
                            borderRadius: BorderRadius.circular(21),
                            onTap: _migrationBusy
                                ? null
                                : () => unawaited(_runMigration(execute: false)),
                            builder: (_, fg, _) => Text(
                              '第一步：只读预检',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: WindChimeTactileButton(
                            useGlassContainer: true,
                            height: 42,
                            borderRadius: BorderRadius.circular(21),
                            isActive: true,
                            onTap: _migrationBusy
                                ? null
                                : () => unawaited(_runMigration(execute: true)),
                            builder: (_, fg, _) => Text(
                              '第二步：执行导入',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_migrationError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _migrationError!,
                        style: TextStyle(
                          fontSize: 12,
                          color: glass.warningColor,
                        ),
                      ),
                    ],
                    if (rep != null) ...[
                      const SizedBox(height: 14),
                      Divider(color: glass.dividerColor, height: 1),
                      const SizedBox(height: 10),
                      _diagLine(
                        '模式',
                        rep.dryRun ? '仅预检（未写入）' : '已原子写入 SQLite',
                        glass,
                      ),
                      _diagLine(
                        '我的喜欢',
                        '${rep.favoritesImported} / ${rep.favoritesFound}',
                        glass,
                      ),
                      _diagLine(
                        '播放队列',
                        '${rep.queueImported} / ${rep.queueFound}',
                        glass,
                      ),
                      _diagLine(
                        '播放进度恢复',
                        rep.playbackStateRestored ? '是' : '否',
                        glass,
                      ),
                      _diagLine('外观与偏好项', '${rep.preferencesImported}', glass),
                      _diagLine('失联孤儿路径', '${rep.orphanPaths.length}', glass),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.6: About Page with Signature 4-Line ASCII Cat (doc/01 §3.2)
  // -------------------------------------------------------------------------

  Widget _buildAboutPage(WindChimeGlassTheme glass, double bottomPad) {
    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.about),
      children: [
        _subPageHeader('关于铃音', glass),
        const SizedBox(height: 18),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(bottom: bottomPad),
            child: WindChimeGlassContainer(
              width: double.infinity,
              borderRadius: BorderRadius.circular(25),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.asset(
                      kWindChimeBrandIconAsset,
                      width: 72,
                      height: 72,
                      fit: BoxFit.cover,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    WindChimeCopy.asciiCat,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 19,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                      color: glass.readableAccentColor,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    WindChimeCopy.appDisplayTitle,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: glass.foregroundStrongColor,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    WindChimeCopy.pageAboutSlogan,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: glass.foregroundColor,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Divider(color: glass.dividerColor, height: 1),
                  const SizedBox(height: 14),
                  Text(
                    'Rust 无锁音频/DSD 引擎 × 100% 纯原生 Flutter 液态玻璃\n零云端 · 零广告 · 零推荐流',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: glass.foregroundMutedColor,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '${WindChimeCopy.menuCommunity} · Nekofox-POT',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: glass.foregroundColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _subPageHeader(String title, WindChimeGlassTheme glass) {
    return Row(
      children: [
        WindChimeTactileButton(
          useGlassContainer: true,
          width: 44,
          height: 44,
          borderRadius: BorderRadius.circular(22),
          pressedScale: WindChimeMotion.scaleButtonPress,
          semanticLabel: '返回',
          onTap: () => ref.read(shellNavigationProvider.notifier).consumeBack(),
          builder: (_, fg, _) => WindChimeIcon(
            WindChimeIconData.chevronBack,
            size: 22,
            color: fg,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
        ),
      ],
    );
  }

  Widget _settingsRow({
    required WindChimeGlassTheme glass,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    return WindChimeTactileButton(
      useGlassContainer: true,
      height: 62,
      borderRadius: BorderRadius.circular(22),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      pressedScale: WindChimeMotion.scaleContainerPress,
      onTap: onTap,
      builder: (_, fg, _) => Row(
        children: [
          Icon(icon, size: 22, color: fg),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.foregroundMutedColor,
                  ),
                ),
              ],
            ),
          ),
          trailing ??
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: glass.foregroundMutedColor,
              ),
        ],
      ),
    );
  }

  Widget _diagLine(String label, String value, WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 12.5, color: glass.foregroundMutedColor),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
