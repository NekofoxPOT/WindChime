import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:windchime/core/l10n/windchime_copywriting.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/app.dart' as rust_app;
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/settings.dart' as rust_set;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/agile_ui/widgets/agile_spring_scroll.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/ui/shared/custom_color_dialog.dart';
import 'package:windchime/ui/shared/theme_picker_grid.dart';

/// Page 2 (`设置` / Settings) for `agile_ui` (灵动) — Agile #9:
///
/// Full-featured 5-section layout modeled after Fluid UI in Agile's crisp `#000000` + `#141414`
/// dark card language with smooth 2-column horizontal slide transitions:
/// 1. Circular Settings Avatar / Gear Crest + Title
/// 2. Dual Core Side-by-Side Card (`UI 设置` | `音频设置`)
/// 3. Language (`中文 / English`)
/// 4. Multi-Folder Library Manager (`曲库文件夹管理`)
/// 5. Advanced Settings (`高级设置` — `.nwce` Backup / Reset) & About (`关于铃音`)
class AgileSettingsPage extends ConsumerStatefulWidget {
  const AgileSettingsPage({super.key});

  @override
  ConsumerState<AgileSettingsPage> createState() => _AgileSettingsPageState();
}

class _AgileSettingsPageState extends ConsumerState<AgileSettingsPage>
    with AutomaticKeepAliveClientMixin, TickerProviderStateMixin {
  static const List<Color> _accentPresets = <Color>[
    kWindChimeSakuraPink,
    Color(0xFFFF9EBB),
    Color(0xFF90CAF9),
    Color(0xFF80DEEA),
    Color(0xFFA5D6A7),
    Color(0xFFFFCC80),
    Color(0xFFCE93D8),
    Color(0xFFFFFFFF),
  ];

  final ScrollController _rootScrollCtrl = ScrollController();
  late final AgileSpringScrollController _rootSpringScroll;
  late final AnimationController _colCtrl;
  int _targetColIdx = 0;
  List<LibraryRootStatsDto> _folderStats = const [];
  bool _loadingFolders = false;
  bool _backupBusy = false;
  SettingsSubPage _activeSubPage = SettingsSubPage.uiAppearance;
  int _lastHapticBucket = -1;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final initSub = ref.read(shellNavigationProvider).settingsSubPage;
    _targetColIdx = switch (initSub) {
      SettingsSubPage.root => 0,
      SettingsSubPage.themePicker => 2,
      _ => 1,
    };
    _colCtrl = AnimationController.unbounded(
      vsync: this,
      value: _targetColIdx.toDouble(),
    );
    _rootSpringScroll = AgileSpringScrollController(
      vsync: this,
      scrollController: _rootScrollCtrl,
    );
  }

  void _animateToCol(int colIdx) {
    _targetColIdx = colIdx;
    final sim = SpringSimulation(
      AgileUiMotion.subPageSpring,
      _colCtrl.value,
      colIdx.toDouble(),
      _colCtrl.velocity,
      tolerance: const Tolerance(distance: 0.002, velocity: 0.02),
    );
    unawaited(
      _colCtrl.animateWith(sim).whenComplete(() {
        if (mounted && _targetColIdx == colIdx) {
          _colCtrl.value = colIdx.toDouble();
        }
      }),
    );
  }

  @override
  void dispose() {
    _colCtrl.dispose();
    _rootSpringScroll.dispose();
    _rootScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadFolders() async {
    if (!ref.read(engineBootstrapProvider).ready) return;
    setState(() => _loadingFolders = true);
    try {
      final stats = await rust_lib.listLibraryRootStats();
      if (mounted) {
        setState(() {
          _folderStats = stats;
          _loadingFolders = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingFolders = false);
    }
  }

  Future<void> _pickAndAddFolder(WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    final path = await WindChimePlatformBridge.instance.pickDirectory();
    if (path == null || path.trim().isEmpty) return;
    final clean = path.trim();
    final name =
        clean.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ??
        clean;
    try {
      await rust_lib.addLibraryRoot(
        path: clean,
        displayName: name,
        kind: LibraryRootKindDto.userFolder,
      );
      ref.read(toastProvider.notifier).show(l10n.folderAddedToast(name));
      unawaited(rust_lib.startScan(fullRescan: false));
      unawaited(_loadFolders());
    } catch (e) {
      ref
          .read(toastProvider.notifier)
          .show(l10n.folderAddFailedToast(l10n.formatError(e)));
    }
  }

  Future<void> _exportBackup(WindChimeL10n l10n) async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      final tmpDir = await getTemporaryDirectory();
      final tmpPath =
          '${tmpDir.path}/windchime_backup_${DateTime.now().millisecondsSinceEpoch}.nwce';
      final report = await rust_set.exportNwceBackup(
        destPath: tmpPath,
        avatarPath: ref.read(uiPrefsProvider).settingsAvatarPath,
      );
      final saved = await WindChimePlatformBridge.instance.saveDocumentWithSaf(
        suggestedName: 'WindChime_Backup.nwce',
        mimeType: 'application/octet-stream',
        sourceFilePath: tmpPath,
      );
      if (saved && mounted) {
        ref.read(toastProvider.notifier).show(l10n.backupExportedToast(report));
      }
    } catch (e) {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .show(l10n.backupFailedToast(l10n.formatError(e)));
      }
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _importBackup(WindChimeL10n l10n) async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      final staged = await WindChimePlatformBridge.instance
          .pickDocumentWithSaf();
      if (staged == null || staged.isEmpty) return;
      final supportDir = await getApplicationSupportDirectory();
      final report = await rust_set.importNwceBackup(
        srcPath: staged,
        avatarDestDir: supportDir.path,
      );
      final settings = await rust_set.getAllSettings();
      ref.read(uiPrefsProvider.notifier).hydrateFromSettings(settings);
      if (mounted) {
        ref.read(toastProvider.notifier).show(l10n.backupImportedToast(report));
      }
    } catch (e) {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .show(l10n.backupFailedToast(l10n.formatError(e)));
      }
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _confirmReset(WindChimeL10n l10n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.confirmResetAppTitle),
        content: Text(l10n.confirmResetAppMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AgileUiColors.dangerText,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.confirmResetAppAction),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await rust_app.resetAppData();
      await WindChimePlatformBridge.instance.clearAvatarImage();
      ref.read(uiPrefsProvider.notifier).resetToDefaults(showOnboarding: true);
      ref.read(shellNavigationProvider.notifier).resetToInitial();
      ref.read(toastProvider.notifier).show(l10n.resetAppDoneToast);
      unawaited(WindChimePlatformBridge.instance.exitApp());
    } catch (e) {
      ref
          .read(toastProvider.notifier)
          .show(l10n.resetAppFailedToast(l10n.formatError(e)));
    }
  }

  Future<void> _openExternalOrCopy({
    required String url,
    String? fallbackUrl,
    required String clipboardText,
    required String failureToast,
  }) async {
    WindChimeHaptics.tap();
    final opened = await WindChimePlatformBridge.instance.openExternalUrl(
      url,
      fallbackUrl: fallbackUrl,
    );
    if (!opened && mounted) {
      await Clipboard.setData(ClipboardData(text: clipboardText));
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(failureToast);
    }
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).round()} KB';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final subPage = ref.watch(
      shellNavigationProvider.select((s) => s.settingsSubPage),
    );
    final prefs = ref.watch(uiPrefsProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final media = MediaQuery.of(context);
    final topPad = math.max(media.padding.top, 34.0);
    final bottomPad = media.padding.bottom + 78.0 + 22.0;

    if (subPage != SettingsSubPage.root &&
        subPage != SettingsSubPage.themePicker) {
      _activeSubPage = subPage;
    }

    ref.listen<SettingsSubPage>(
      shellNavigationProvider.select((s) => s.settingsSubPage),
      (_, next) {
        if (next == SettingsSubPage.folderManager) {
          unawaited(_loadFolders());
        }
      },
    );

    final int colIdx = switch (subPage) {
      SettingsSubPage.root => 0,
      SettingsSubPage.themePicker => 2,
      _ => 1,
    };
    if (colIdx != _targetColIdx) {
      _animateToCol(colIdx);
    }

    return ColoredBox(
      color: AgileUiColors.bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final fullW = constraints.maxWidth;
          final fullH = constraints.maxHeight;
          return ClipRect(
            child: AnimatedBuilder(
              animation: _colCtrl,
              builder: (context, _) {
                final double pos = _colCtrl.value;
                final showRoot = colIdx == 0 || pos < 0.995;
                final showSub = colIdx == 1 || (pos > 0.005 && pos < 1.995);
                final showThemePicker = colIdx == 2 || pos > 1.005;

                Widget colFrame(int c, bool active, Widget child) {
                  final double dist = (pos - c).abs().clamp(0.0, 1.0);
                  final double scale = 1.0 - 0.04 * dist;
                  final double op = (1.0 - 0.30 * dist).clamp(0.0, 1.0);
                  return SizedBox(
                    width: fullW,
                    height: fullH,
                    child: active
                        ? IgnorePointer(
                            ignoring: colIdx != c,
                            child: Opacity(
                              opacity: op,
                              child: Transform.scale(
                                scale: scale,
                                alignment: Alignment.center,
                                child: child,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  );
                }

                return OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: fullW * 3,
                  maxWidth: fullW * 3,
                  minHeight: fullH,
                  maxHeight: fullH,
                  child: Transform.translate(
                    offset: Offset(-pos * fullW, 0),
                    child: Row(
                      children: [
                        colFrame(
                          0,
                          showRoot,
                          _buildRoot(prefs, l10n, topPad, bottomPad),
                        ),
                        colFrame(
                          1,
                          showSub,
                          _buildSubPage(
                            _activeSubPage,
                            prefs,
                            l10n,
                            topPad,
                            bottomPad,
                          ),
                        ),
                        colFrame(
                          2,
                          showThemePicker,
                          _buildThemePickerSub(prefs, l10n, topPad, bottomPad),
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

  Widget _buildSubPage(
    SettingsSubPage sub,
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    return switch (sub) {
      SettingsSubPage.uiAppearance => _buildUiSub(
        prefs,
        l10n,
        topPad,
        bottomPad,
      ),
      SettingsSubPage.audioDiagnostics => _buildAudioSub(
        prefs,
        l10n,
        topPad,
        bottomPad,
      ),
      SettingsSubPage.language => _buildLanguageSub(
        prefs,
        l10n,
        topPad,
        bottomPad,
      ),
      SettingsSubPage.folderManager => _buildFolderSub(
        prefs,
        l10n,
        topPad,
        bottomPad,
      ),
      SettingsSubPage.softwareSettings => _buildAdvancedSub(
        l10n,
        topPad,
        bottomPad,
      ),
      SettingsSubPage.about => _buildAboutSub(l10n, topPad, bottomPad),
      _ => _buildUiSub(prefs, l10n, topPad, bottomPad),
    };
  }

  Widget _subHeader(
    String title,
    double topPad, {
    SettingsSubPage backTarget = SettingsSubPage.root,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(10, topPad + 8, 16, 8),
      child: Row(
        children: [
          AgileIconButton(
            icon: Icons.chevron_left_rounded,
            iconSize: 28,
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(backTarget);
            },
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: AgileUiColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildThemePickerSub(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final accent = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        _subHeader(
          l10n.switchThemeTitle,
          topPad,
          backTarget: SettingsSubPage.uiAppearance,
        ),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(18, 6, 18, bottomPad),
            children: [
              WindChimeThemePickerGrid(
                accentColor: accent,
                cardColor: AgileUiColors.dockBg,
                borderColor: AgileUiColors.line,
                textPrimary: AgileUiColors.text,
                textSecondary: AgileUiColors.textSub,
                buttonKeyPrefix: 'agile',
              ),
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Root Hub — Fluid UI 5-section architecture in Agile #141414 dark language
  // -------------------------------------------------------------------------

  Widget _buildRoot(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final accent = Theme.of(context).colorScheme.primary;
    final avatarPath = prefs.settingsAvatarPath;
    final hasCustomAvatar = avatarPath != null && avatarPath.isNotEmpty;

    return NotificationListener<ScrollNotification>(
      onNotification: _rootSpringScroll.handleNotification,
      child: AgileSpringScrollScope(
        controller: _rootSpringScroll,
        child: ListView(
          controller: _rootScrollCtrl,
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(18, topPad + 16, 18, bottomPad),
          children: [
            // Circular Settings Avatar / Gear Crest (`Fluid-inspired`)
            AgileSpringListItem(
              index: 0,
              child: Center(
                child: Column(
                  children: [
                    GestureDetector(
                      onLongPress: hasCustomAvatar
                          ? () async {
                              WindChimeHaptics.heavy();
                        await WindChimePlatformBridge.instance
                            .clearAvatarImage();
                        await ref
                            .read(uiPrefsProvider.notifier)
                            .setSettingsAvatarPath(null);
                        ref
                            .read(toastProvider.notifier)
                            .show(l10n.avatarResetToast);
                      }
                    : null,
                child: Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AgileUiColors.dockBg,
                    border: Border.all(color: AgileUiColors.line, width: 1.0),
                  ),
                  alignment: Alignment.center,
                  child: hasCustomAvatar
                      ? ClipOval(
                          child: Image.file(
                            File(avatarPath),
                            width: 88,
                            height: 88,
                            fit: BoxFit.cover,
                            cacheWidth: 256,
                            errorBuilder: (_, _, _) => const WindChimeIcon(
                              WindChimeIconData.settingsGear,
                              size: 44,
                              color: AgileUiColors.text,
                            ),
                          ),
                        )
                      : const WindChimeIcon(
                          WindChimeIconData.settingsGear,
                          size: 44,
                          color: AgileUiColors.text,
                        ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                l10n.settingsTitle,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: AgileUiColors.text,
                ),
              ),
            ],
          ),
        ),
        ),
        const SizedBox(height: 22),

        // Dual Core Card: UI Settings | Audio Settings (Fluid 5-Section Structure!)
        AgileSpringListItem(
          index: 1,
          child: Container(
          height: 92,
          decoration: BoxDecoration(
            color: AgileUiColors.dockBg,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AgileUiColors.line, width: 1.0),
          ),
          child: Row(
            children: [
              Expanded(
                child: AgileSpringPress(
                  pressedScale: 0.94,
                  child: InkWell(
                    key: const ValueKey<String>('agile_settings_ui_btn'),
                    borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(20),
                    ),
                    onTap: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .openSettingsSubPage(SettingsSubPage.uiAppearance);
                    },
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        WindChimeIcon(
                          WindChimeIconData.monitorUi,
                          size: 26,
                          color: accent,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.uiAppearanceTitle,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: AgileUiColors.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Container(width: 1, height: 42, color: AgileUiColors.line),
              Expanded(
                child: AgileSpringPress(
                  pressedScale: 0.94,
                  child: InkWell(
                    key: const ValueKey<String>('agile_settings_audio_btn'),
                    borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(20),
                    ),
                    onTap: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .openSettingsSubPage(
                            SettingsSubPage.audioDiagnostics,
                          );
                    },
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        WindChimeIcon(
                          WindChimeIconData.audioWave,
                          size: 26,
                          color: accent,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.audioDiagnosticsTitle,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: AgileUiColors.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        ),
        const SizedBox(height: 12),

        // Section 3: Dedicated Language Submenu Card (Global #1)
        AgileSpringListItem(
          index: 2,
          child: _agileNavCard(
            icon: Icons.translate_rounded,
            title: l10n.languageTitle,
            subtitle: prefs.language.nativeLabel,
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.language);
            },
          ),
        ),
        const SizedBox(height: 12),

        // Section 4: Multi-Folder Library Manager
        AgileSpringListItem(
          index: 3,
          child: _agileNavCard(
            icon: Icons.folder_open_rounded,
            title: l10n.folderManagerTitle,
            subtitle: l10n.folderManagerSubtitle,
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.folderManager);
            },
          ),
        ),
        const SizedBox(height: 12),

        // Section 5: Advanced Settings (`.nwce` Backup / Reset)
        AgileSpringListItem(
          index: 4,
          child: _agileNavCard(
            icon: Icons.tune_rounded,
            title: l10n.softwareSettingsTitle,
            subtitle: l10n.softwareSettingsSubtitle,
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.softwareSettings);
            },
          ),
        ),
        const SizedBox(height: 12),

        // About WindChime
        AgileSpringListItem(
          index: 5,
          child: _agileNavCard(
            icon: Icons.info_outline_rounded,
            title: l10n.aboutTitle,
            subtitle: WindChimeCopy.appVersion,
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.about);
            },
          ),
        ),
      ],
    ),
    ),
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: Dedicated Language Switcher (Global #1)
  // -------------------------------------------------------------------------

  Widget _buildLanguageSub(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final accent = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        _subHeader(l10n.languageTitle, topPad),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(18, 6, 18, bottomPad),
            children: [
              for (final lang in WindChimeLanguage.values) ...[
                AgileSpringPress(
                  pressedScale: 0.96,
                  child: GestureDetector(
                  key: ValueKey<String>('agile_lang_opt_${lang.code}'),
                  onTap: () {
                    WindChimeHaptics.tap();
                    unawaited(
                      ref.read(uiPrefsProvider.notifier).setLanguage(lang),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 16,
                    ),
                    decoration: BoxDecoration(
                      color: AgileUiColors.dockBg,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: prefs.language == lang
                            ? accent
                            : AgileUiColors.line,
                        width: prefs.language == lang ? 1.5 : 1.0,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            lang.nativeLabel,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: prefs.language == lang
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: prefs.language == lang
                                  ? accent
                                  : AgileUiColors.text,
                            ),
                          ),
                        ),
                        if (prefs.language == lang)
                          Icon(Icons.check_rounded, size: 20, color: accent),
                      ],
                    ),
                  ),
                ),
                ),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Subpage 1: UI Settings (Theme Switch w/ Confirm, Accent, Haptics, Cover/Lyrics, Progress)
  // -------------------------------------------------------------------------

  Widget _buildUiSub(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final accent = Theme.of(context).colorScheme.primary;
    final strengthPct = (prefs.hapticStrength * 100).round().clamp(10, 100);

    return Column(
      children: [
        _subHeader(l10n.uiAppearanceTitle, topPad),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(18, 6, 18, bottomPad),
            children: [
              // Dedicated 2×2 Switch Theme submenu (`W49` / Theme Switcher #1)
              KeyedSubtree(
                key: const ValueKey<String>('agile_open_theme_picker'),
                child: _agileNavCard(
                  icon: Icons.layers_outlined,
                  title: l10n.switchThemeTitle,
                  subtitle: l10n.uiThemeModeLabel(prefs.uiMode),
                  onTap: () {
                    WindChimeHaptics.tap();
                    ref
                        .read(shellNavigationProvider.notifier)
                        .openSettingsSubPage(SettingsSubPage.themePicker);
                  },
                ),
              ),
              const SizedBox(height: 12),

              // Accent Color Swatches + Auto Accent from Cover
              _agileCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.accentColorTitle,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.text,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (final c in _accentPresets)
                          GestureDetector(
                            onTap: () {
                              WindChimeHaptics.tap();
                              unawaited(
                                ref
                                    .read(uiPrefsProvider.notifier)
                                    .setAccentColor(c),
                              );
                            },
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: c,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color:
                                      prefs.accentColor.toARGB32() ==
                                          c.toARGB32()
                                      ? Colors.white
                                      : Colors.transparent,
                                  width: 2.2,
                                ),
                              ),
                            ),
                          ),
                        GestureDetector(
                          key: const ValueKey<String>(
                            'agile_custom_accent_btn',
                          ),
                          onTap: () {
                            WindChimeHaptics.tap();
                            unawaited(
                              showWindChimeCustomColorDialog(
                                context: context,
                                initialColor: prefs.accentColor,
                                coverSwatches: ref
                                    .read(playbackProvider)
                                    .dominantColors,
                                l10n: l10n,
                                onSelected: (c) => unawaited(
                                  ref
                                      .read(uiPrefsProvider.notifier)
                                      .setAccentColor(c),
                                ),
                              ),
                            );
                          },
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AgileUiColors.surface,
                              border: Border.all(
                                color: AgileUiColors.textSub,
                                width: 1.4,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: const Icon(
                              Icons.colorize_rounded,
                              size: 15,
                              color: AgileUiColors.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Divider(color: AgileUiColors.line, height: 1),
                    const SizedBox(height: 10),
                    _agileSwitchRow(
                      title: l10n.accentFromCoverTitle,
                      subtitle: l10n.accentFromCoverSubtitle,
                      value: prefs.accentFromCover,
                      accent: accent,
                      onChanged: (v) => unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setAccentFromCover(v),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Divider(color: AgileUiColors.line, height: 1),
                    const SizedBox(height: 10),
                    _agileSwitchRow(
                      title: l10n.agilePauseAmbientTitle,
                      subtitle: l10n.agilePauseAmbientSubtitle,
                      value: prefs.agilePauseAmbientOnStop,
                      accent: accent,
                      onChanged: (v) => unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setAgilePauseAmbientOnStop(v),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Haptic Feedback + Strength Slider
              _agileCard(
                child: Column(
                  children: [
                    _agileSwitchRow(
                      title: l10n.hapticFeedbackTitle,
                      subtitle: l10n.hapticFeedbackSubtitle(
                        enabled: prefs.hapticEnabled,
                        percent: strengthPct,
                      ),
                      value: prefs.hapticEnabled,
                      accent: accent,
                      onChanged: (v) => unawaited(
                        ref.read(uiPrefsProvider.notifier).setHapticEnabled(v),
                      ),
                    ),
                    if (prefs.hapticEnabled) ...[
                      const SizedBox(height: 6),
                      Slider(
                        value: prefs.hapticStrength.clamp(0.1, 1.0),
                        min: 0.1,
                        max: 1.0,
                        onChanged: (v) {
                          final snapped = (v * 100).round() / 100.0;
                          final bucket = (snapped * 100).round() ~/ 5;
                          ref
                              .read(uiPrefsProvider.notifier)
                              .setHapticStrengthPreview(snapped);
                          if (bucket != _lastHapticBucket) {
                            _lastHapticBucket = bucket;
                            WindChimeHaptics.previewTapThrottled();
                          }
                        },
                        onChangeEnd: (v) => unawaited(
                          ref
                              .read(uiPrefsProvider.notifier)
                              .commitHapticStrength(v),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Playback Cover & Lyrics Motion
              _agileCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _agileSwitchRow(
                      title: l10n.tapCoverToggleLyricsTitle,
                      subtitle: l10n.tapCoverToggleLyricsSubtitle,
                      value: prefs.tapCoverToggleLyrics,
                      accent: accent,
                      onChanged: (v) => unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setTapCoverToggleLyrics(v),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Divider(color: AgileUiColors.line, height: 1),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          l10n.lyricsAnimSpeedTitle,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: AgileUiColors.text,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${prefs.lyricsAnimSpeed.toStringAsFixed(1)}x',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AgileUiColors.textSub,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: prefs.lyricsAnimSpeed.clamp(
                        UiPrefsState.minLyricsAnimSpeed,
                        UiPrefsState.maxLyricsAnimSpeed,
                      ),
                      min: UiPrefsState.minLyricsAnimSpeed,
                      max: UiPrefsState.maxLyricsAnimSpeed,
                      divisions: 15,
                      onChanged: (v) => unawaited(
                        ref.read(uiPrefsProvider.notifier).setLyricsAnimSpeed(
                              (v * 10).round() / 10.0,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Progress Bar Options
              _agileCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.progressDragModeTitle,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.progressDragModeDesc(prefs.progressDragMode),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final mode in ProgressDragMode.values)
                          _agilePillChip(
                            label: l10n.progressDragModeLabel(mode),
                            selected: prefs.progressDragMode == mode,
                            accent: accent,
                            onTap: () {
                              WindChimeHaptics.tap();
                              unawaited(
                                ref
                                    .read(uiPrefsProvider.notifier)
                                    .setProgressDragMode(mode),
                              );
                            },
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
  // Subpage 2: Audio Settings (Full Parity with Fluid UI)
  // -------------------------------------------------------------------------

  Widget _buildAudioSub(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final accent = Theme.of(context).colorScheme.primary;
    final opts = prefs.audioOptions;
    final supportsAAudio = prefs.supportsAAudio;
    final selectedBackend =
        (!supportsAAudio ||
            prefs.audioBackendPref == AudioBackendPreferenceDto.openSlEs)
        ? AudioBackendPreferenceDto.openSlEs
        : AudioBackendPreferenceDto.aAudio;
    const fadePresetsMs = <int>[150, 250, 400, 600];

    void saveOpts(AudioAdvancedOptionsDto next) {
      WindChimeHaptics.tap();
      unawaited(ref.read(uiPrefsProvider.notifier).setAudioDspOptions(next));
    }

    return Column(
      children: [
        _subHeader(l10n.audioDiagnosticsTitle, topPad),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(18, 6, 18, bottomPad),
            children: [
              // Audio Output Interface (`AAudio` / `OpenSL ES` with Android 7 Guard)
              _agileCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.backendFallbackTitle,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.backendFallbackHintForDevice(
                        supportsAAudio: supportsAAudio,
                      ),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        for (final opt in const [
                          AudioBackendPreferenceDto.aAudio,
                          AudioBackendPreferenceDto.openSlEs,
                        ]) ...[
                          if (opt != AudioBackendPreferenceDto.aAudio)
                            const SizedBox(width: 8),
                          Expanded(
                            child: Opacity(
                              opacity:
                                  (opt == AudioBackendPreferenceDto.aAudio &&
                                      !supportsAAudio)
                                  ? 0.40
                                  : 1.0,
                              child: _agilePillChip(
                                label: l10n.backendOptionLabel(opt),
                                selected:
                                    selectedBackend == opt &&
                                    !(opt == AudioBackendPreferenceDto.aAudio &&
                                        !supportsAAudio),
                                accent: accent,
                                expanded: true,
                                onTap:
                                    (opt == AudioBackendPreferenceDto.aAudio &&
                                        !supportsAAudio)
                                    ? null
                                    : () {
                                        WindChimeHaptics.tap();
                                        unawaited(
                                          ref
                                              .read(uiPrefsProvider.notifier)
                                              .setAudioBackendPreference(opt),
                                        );
                                        ref
                                            .read(toastProvider.notifier)
                                            .show(
                                              l10n.backendSwitchedToast(opt),
                                            );
                                      },
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Fade + Gapless + Shuffle Keep First
              _agileCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _agileSwitchRow(
                      title: l10n.audioFadeTitle,
                      subtitle: l10n.audioFadeSubtitle,
                      value: opts.fadeEnabled,
                      accent: accent,
                      onChanged: (v) => saveOpts(
                        AudioAdvancedOptionsDto(
                          gaplessEnabled: opts.gaplessEnabled,
                          fadeEnabled: v,
                          fadeDurationMs: opts.fadeDurationMs,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: opts.srcMode,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      ),
                    ),
                    if (opts.fadeEnabled) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          for (final ms in fadePresetsMs) ...[
                            if (ms != fadePresetsMs.first)
                              const SizedBox(width: 6),
                            Expanded(
                              child: _agilePillChip(
                                label: '${ms}ms',
                                selected: opts.fadeDurationMs == ms,
                                accent: accent,
                                expanded: true,
                                onTap: () => saveOpts(
                                  AudioAdvancedOptionsDto(
                                    gaplessEnabled: opts.gaplessEnabled,
                                    fadeEnabled: true,
                                    fadeDurationMs: ms,
                                    bufferPreset: opts.bufferPreset,
                                    customBufferMs: opts.customBufferMs,
                                    srcMode: opts.srcMode,
                                    shuffleKeepCurrentFirst:
                                        opts.shuffleKeepCurrentFirst,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                    const SizedBox(height: 12),
                    const Divider(color: AgileUiColors.line, height: 1),
                    const SizedBox(height: 12),
                    _agileSwitchRow(
                      title: l10n.audioGaplessTitle,
                      subtitle: l10n.audioGaplessSubtitle,
                      value: opts.gaplessEnabled,
                      accent: accent,
                      onChanged: (v) => saveOpts(
                        AudioAdvancedOptionsDto(
                          gaplessEnabled: v,
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: opts.srcMode,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Divider(color: AgileUiColors.line, height: 1),
                    const SizedBox(height: 12),
                    _agileSwitchRow(
                      title: l10n.shuffleKeepCurrentFirstTitle,
                      subtitle: l10n.shuffleKeepCurrentFirstSubtitle,
                      value: opts.shuffleKeepCurrentFirst,
                      accent: accent,
                      onChanged: (v) => saveOpts(
                        AudioAdvancedOptionsDto(
                          gaplessEnabled: opts.gaplessEnabled,
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: opts.srcMode,
                          shuffleKeepCurrentFirst: v,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Buffer Size + Custom Slider
              _agileCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.audioBufferTitle,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.text,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final preset in AudioBufferPresetDto.values)
                          _agilePillChip(
                            label: l10n.audioBufferLabel(preset),
                            selected: opts.bufferPreset == preset,
                            accent: accent,
                            onTap: () => saveOpts(
                              AudioAdvancedOptionsDto(
                                gaplessEnabled: opts.gaplessEnabled,
                                fadeEnabled: opts.fadeEnabled,
                                fadeDurationMs: opts.fadeDurationMs,
                                bufferPreset: preset,
                                customBufferMs: opts.customBufferMs,
                                srcMode: opts.srcMode,
                                shuffleKeepCurrentFirst:
                                    opts.shuffleKeepCurrentFirst,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (opts.bufferPreset == AudioBufferPresetDto.custom) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text(
                            '${opts.customBufferMs} ms',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: accent,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          Expanded(
                            child: Slider(
                              value: opts.customBufferMs.toDouble().clamp(
                                40,
                                800,
                              ),
                              min: 40,
                              max: 800,
                              divisions: 38,
                              onChanged: (v) => saveOpts(
                                AudioAdvancedOptionsDto(
                                  gaplessEnabled: opts.gaplessEnabled,
                                  fadeEnabled: opts.fadeEnabled,
                                  fadeDurationMs: opts.fadeDurationMs,
                                  bufferPreset: AudioBufferPresetDto.custom,
                                  customBufferMs: v.round(),
                                  srcMode: opts.srcMode,
                                  shuffleKeepCurrentFirst:
                                      opts.shuffleKeepCurrentFirst,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // SRC Sample Rate
              _agileCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.audioSrcTitle,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.text,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final mode in AudioSrcModeDto.values)
                          _agilePillChip(
                            label: l10n.audioSrcLabel(mode),
                            selected: opts.srcMode == mode,
                            accent: accent,
                            onTap: () => saveOpts(
                              AudioAdvancedOptionsDto(
                                gaplessEnabled: opts.gaplessEnabled,
                                fadeEnabled: opts.fadeEnabled,
                                fadeDurationMs: opts.fadeDurationMs,
                                bufferPreset: opts.bufferPreset,
                                customBufferMs: opts.customBufferMs,
                                srcMode: mode,
                                shuffleKeepCurrentFirst:
                                    opts.shuffleKeepCurrentFirst,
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
  // Subpage 3: Folder Manager
  // -------------------------------------------------------------------------

  Widget _buildFolderSub(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final accent = Theme.of(context).colorScheme.primary;
    final sync = ref.watch(librarySyncProvider);

    return Column(
      children: [
        _subHeader(l10n.folderManagerTitle, topPad),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(18, 6, 18, bottomPad),
            children: [
              _agileCard(
                child: _agileSwitchRow(
                  title: l10n.scanOnLaunchTitle,
                  subtitle: l10n.scanOnLaunchSubtitle,
                  value: prefs.scanOnLaunch,
                  accent: accent,
                  onChanged: (v) => unawaited(
                    ref.read(uiPrefsProvider.notifier).setScanOnLaunch(v),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _agileActionPill(
                      icon: Icons.bolt_rounded,
                      label: sync.scanning && !sync.fullRescan
                          ? l10n.scanningCount(sync.scanned, sync.total)
                          : l10n.quickScan,
                      onTap: sync.scanning
                          ? null
                          : () {
                              WindChimeHaptics.impact();
                              unawaited(rust_lib.startScan(fullRescan: false));
                            },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _agileActionPill(
                      icon: Icons.refresh_rounded,
                      label: sync.scanning && sync.fullRescan
                          ? l10n.rebuildingCount(sync.scanned, sync.total)
                          : l10n.fullRescan,
                      onTap: sync.scanning
                          ? null
                          : () {
                              WindChimeHaptics.impact();
                              unawaited(rust_lib.startScan(fullRescan: true));
                            },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _agileActionPill(
                icon: Icons.create_new_folder_outlined,
                label: l10n.pickLocalFolder,
                primary: true,
                onTap: () => unawaited(_pickAndAddFolder(l10n)),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.configuredFoldersHeader(_folderStats.length),
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AgileUiColors.textSub,
                ),
              ),
              const SizedBox(height: 8),
              if (_loadingFolders)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (_folderStats.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      l10n.noConfiguredFolders,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                  ),
                )
              else
                for (final stat in _folderStats) ...[
                  _agileCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.folder_rounded, size: 20, color: accent),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                stat.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: AgileUiColors.text,
                                ),
                              ),
                            ),
                            AgileIconButton(
                              size: 34,
                              iconSize: 18,
                              icon: Icons.delete_outline_rounded,
                              color: AgileUiColors.dangerText,
                              onTap: () async {
                                WindChimeHaptics.tap();
                                await rust_lib.removeLibraryRoot(
                                  rootId: stat.id,
                                );
                                ref
                                    .read(toastProvider.notifier)
                                    .show(
                                      l10n.folderRemovedToast(stat.displayName),
                                    );
                                unawaited(_loadFolders());
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          stat.path,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AgileUiColors.textSub,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.folderDetailMetrics(
                            tracks: stat.trackCount,
                            externalPlaylists: stat.externalPlaylistCount,
                            sizeText: _formatBytes(
                              stat.totalSizeBytes.toInt(),
                            ),
                          ),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AgileUiColors.text,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Subpage 4: Advanced Settings
  // -------------------------------------------------------------------------

  Widget _buildAdvancedSub(
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    return Column(
      children: [
        _subHeader(l10n.softwareSettingsTitle, topPad),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(18, 6, 18, bottomPad),
            children: [
              _agileNavCard(
                icon: Icons.file_upload_outlined,
                title: l10n.exportDataTitle,
                subtitle: l10n.exportDataSubtitle,
                onTap: () => unawaited(_exportBackup(l10n)),
              ),
              const SizedBox(height: 10),
              _agileNavCard(
                icon: Icons.file_download_outlined,
                title: l10n.importDataTitle,
                subtitle: l10n.importDataSubtitle,
                onTap: () => unawaited(_importBackup(l10n)),
              ),
              const SizedBox(height: 10),
              _agileNavCard(
                icon: Icons.restart_alt_rounded,
                title: l10n.resetAppTitle,
                subtitle: l10n.resetAppSubtitle,
                danger: true,
                onTap: () => unawaited(_confirmReset(l10n)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Subpage 5: About WindChime
  // -------------------------------------------------------------------------

  Widget _buildAboutSub(WindChimeL10n l10n, double topPad, double bottomPad) {
    return Column(
      children: [
        _subHeader(l10n.aboutTitle, topPad),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(18, 8, 18, bottomPad),
            children: [
              _agileCard(
                child: Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: Image.asset(
                        'assets/images/icon_round.png',
                        width: 72,
                        height: 72,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.appName,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: AgileUiColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      WindChimeCopy.appVersion,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      l10n.aboutSlogan,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Center(
                      child: Text(
                        WindChimeCopy.asciiCat,
                        textAlign: TextAlign.left,
                        style: TextStyle(
                          fontSize: 16.5,
                          height: 1.35,
                          fontWeight: FontWeight.w500,
                          color: AgileUiColors.textSub,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Divider(color: AgileUiColors.line, height: 1),
                    const SizedBox(height: 12),
                    Text(
                      l10n.aboutCredits,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.text,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              _agileNavCard(
                icon: Icons.group_outlined,
                title: l10n.communityLabel,
                subtitle: l10n.communitySubtitle,
                onTap: () => unawaited(
                  _openExternalOrCopy(
                    url:
                        'mqqapi://card/show_pslcard?src_type=internal&version=1&card_type=group&uin=${WindChimeCopy.qqGroupNumber}',
                    fallbackUrl:
                        'https://qun.qq.com/universal-share/share?ac=1&authKey=&busi_data=&data=&svctype=4&tempid=h5_group_info&uin=${WindChimeCopy.qqGroupNumber}',
                    clipboardText: WindChimeCopy.qqGroupNumber,
                    failureToast: l10n.qqGroupCopiedToast,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              _agileNavCard(
                icon: Icons.code_rounded,
                title: l10n.projectRepoLabel,
                subtitle: l10n.projectRepoSubtitle,
                onTap: () => unawaited(
                  _openExternalOrCopy(
                    url: WindChimeCopy.githubRepoUrl,
                    clipboardText: WindChimeCopy.githubRepoUrl,
                    failureToast: l10n.linkOpenFailedToast,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              _agileNavCard(
                icon: Icons.volunteer_activism_outlined,
                title: l10n.donateSnackLabel,
                subtitle: l10n.donateSnackMessage,
                onTap: () {
                  WindChimeHaptics.tap();
                  showDialog<void>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text(l10n.donateSnackLabel),
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Image.asset(
                              WindChimeCopy.snackBowlImageAsset,
                              width: 180,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(l10n.donateSnackMessage),
                        ],
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(),
                          child: Text(l10n.confirm),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Shared Agile Settings Building Blocks
  // -------------------------------------------------------------------------

  Widget _agileCard({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AgileUiColors.dockBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AgileUiColors.line, width: 1.0),
      ),
      child: child,
    );
  }

  Widget _agileNavCard({
    required IconData icon,
    required String title,
    String? subtitle,
    bool danger = false,
    required VoidCallback onTap,
  }) {
    final fg = danger ? AgileUiColors.dangerText : AgileUiColors.text;
    return AgileSpringPress(
      pressedScale: 0.96,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: AgileUiColors.dockBg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AgileUiColors.line, width: 1.0),
          ),
          child: Row(
            children: [
              Icon(icon, size: 21, color: danger ? fg : AgileUiColors.textSub),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                    if (subtitle != null && subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AgileUiColors.textSub,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: AgileUiColors.textSub,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _agileSwitchRow({
    required String title,
    String? subtitle,
    required bool value,
    required Color accent,
    required ValueChanged<bool> onChanged,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        WindChimeHaptics.tap();
        onChanged(!value);
      },
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AgileUiColors.text,
                  ),
                ),
                if (subtitle != null && subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AgileUiColors.textSub,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            width: 46,
            height: 27,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: value ? accent : Colors.white.withValues(alpha: 0.18),
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 260),
              curve: AgileUiMotion.springSnap,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: 21,
                height: 21,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: value ? Colors.black : AgileUiColors.text,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _agilePillChip({
    Key? key,
    required String label,
    required bool selected,
    required Color accent,
    bool expanded = false,
    VoidCallback? onTap,
  }) {
    final child = AgileSpringPress(
      pressedScale: 0.92,
      child: GestureDetector(
        key: key,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: AgileUiMotion.springOvershoot,
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: selected ? AgileUiColors.text : AgileUiColors.surface,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? Colors.black : AgileUiColors.textSub,
            ),
          ),
        ),
      ),
    );
    return expanded ? child : IntrinsicWidth(child: child);
  }

  Widget _agileActionPill({
    required IconData icon,
    required String label,
    bool primary = false,
    VoidCallback? onTap,
  }) {
    return AgileSpringPress(
      pressedScale: 0.94,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: primary ? AgileUiColors.text : AgileUiColors.dockBg,
            border: primary
                ? null
                : Border.all(color: AgileUiColors.line, width: 1.0),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: primary ? Colors.black : AgileUiColors.text,
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: primary ? Colors.black : AgileUiColors.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
