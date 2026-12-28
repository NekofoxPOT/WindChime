import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/l10n/windchime_copywriting.dart';
import 'package:windchime/core/ui_host/theme_transition_controller.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/ui/fluid_ui/widgets/feather_mask.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_toggle.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/settings.dart' as rust_set;
import 'package:windchime/src/rust/api/dto.dart';

/// Formats raw byte size into compact human-readable string (`B / KB / MB / GB`).
String formatByteSize(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024.0;
  if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
  final mb = kb / 1024.0;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  final gb = mb / 1024.0;
  return '${gb.toStringAsFixed(2)} GB';
}

/// Page 3: Pure Native Settings Hub (W38 5-Section Overhaul):
/// 1. Dual Core Left: `UI 设置` (theme switcher, theme color subpage, haptics, cover interactions, progress bar)
/// 2. Dual Core Right: `音频设置` (output interface, fade, gapless, buffer, SRC)
/// 3. `语言切换` (`zh` / `en`)
/// 4. `曲库文件夹管理` (launch quick scan toggle, SAF picker, rich detail cards — manual input removed)
/// 5. `软件设置` (`.nwce` export / import, reset app)
/// + `关于铃音` at bottom (preserving `ヽ(=^･ω･^=)丿` easter egg & 4-line ASCII cat).
class WindChimeSettingsPage extends ConsumerStatefulWidget {
  const WindChimeSettingsPage({super.key});

  @override
  ConsumerState<WindChimeSettingsPage> createState() =>
      _WindChimeSettingsPageState();
}

class _WindChimeSettingsPageState extends ConsumerState<WindChimeSettingsPage> {
  List<LibraryRootStatsDto> _rootStats = const [];
  bool _backupBusy = false;
  WindChimeUiMode? _pendingThemeMode;

  SettingsSubPage _activeLevel2 = SettingsSubPage.uiAppearance;
  ProviderSubscription<SettingsSubPage>? _subPageSub;
  ProviderSubscription<int>? _rootsVersionSub;

  @override
  void initState() {
    super.initState();
    final initialSub = ref.read(shellNavigationProvider).settingsSubPage;
    if (initialSub != SettingsSubPage.root &&
        initialSub != SettingsSubPage.themeColor &&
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
    }
  }

  @override
  void dispose() {
    _subPageSub?.close();
    _rootsVersionSub?.close();
    super.dispose();
  }

  Future<void> _refreshFoldersData() async {
    try {
      final stats = await rust_lib.listLibraryRootStats();
      if (!mounted) return;
      setState(() => _rootStats = stats);
    } catch (_) {
      // Safe no-op in headless widget tests
    }
  }

  Future<void> _startScan({required bool fullRescan}) async {
    final sync = ref.read(librarySyncProvider);
    if (sync.scanning) return;
    final l10n = ref.read(windChimeL10nProvider);
    WindChimeHaptics.impact();
    try {
      await rust_lib.startScan(fullRescan: fullRescan);
    } catch (e) {
      ref
          .read(toastProvider.notifier)
          .show(l10n.scanStartFailedToast(l10n.formatError(e)));
    }
  }

  Future<void> _ensureStoragePermissions() async {
    if (!WindChimePlatformBridge.instance.isAndroidHost) return;
    var perms = await WindChimePlatformBridge.instance.checkPermissions();
    if (!perms.audio) {
      perms = await WindChimePlatformBridge.instance.requestAudioPermissions();
    }
    if (!perms.allFiles) {
      await WindChimePlatformBridge.instance.requestAllFilesAccess();
    }
  }

  Future<void> _addFolder(
    String path,
    String displayName,
    LibraryRootKindDto kind,
  ) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    await _ensureStoragePermissions();
    final l10n = ref.read(windChimeL10nProvider);
    try {
      await rust_lib.addLibraryRoot(
        path: trimmed,
        displayName: displayName.isEmpty ? trimmed : displayName,
        kind: kind,
      );
      await _refreshFoldersData();
      ref
          .read(toastProvider.notifier)
          .show(
            l10n.folderAddedToast(displayName.isEmpty ? trimmed : displayName),
          );
      unawaited(_startScan(fullRescan: false));
    } catch (e) {
      ref
          .read(toastProvider.notifier)
          .show(l10n.folderAddFailedToast(l10n.formatError(e)));
    }
  }

  Future<void> _pickFolderViaSaf() async {
    await _ensureStoragePermissions();
    final picked = await WindChimePlatformBridge.instance.pickDirectory();
    if (picked == null || picked.isEmpty) return;
    final name = picked
            .split(RegExp(r'[/\\]'))
            .where((s) => s.isNotEmpty)
            .lastOrNull ??
        picked;
    await _addFolder(picked, name, LibraryRootKindDto.userFolder);
  }

  Future<void> _exportNwceBackup() async {
    if (_backupBusy) return;
    final l10n = ref.read(windChimeL10nProvider);
    WindChimeHaptics.tap();
    setState(() => _backupBusy = true);
    File? tmpFile;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final now = DateTime.now();
      final stamp =
          '${now.year.toString().padLeft(4, '0')}'
          '${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}';
      final fileName = 'WindChime_backup_$stamp.nwce';
      tmpFile = File('${supportDir.path}/$fileName');
      final avatarPath = ref.read(uiPrefsProvider).settingsAvatarPath;
      final report = await rust_set.exportNwceBackup(
        destPath: tmpFile.path,
        avatarPath: avatarPath,
      );
      if (WindChimePlatformBridge.instance.isAndroidHost) {
        final saved = await WindChimePlatformBridge.instance
            .saveDocumentWithSaf(
              suggestedName: fileName,
              mimeType: 'application/octet-stream',
              sourceFilePath: tmpFile.path,
            );
        if (!saved || !mounted) return;
      }
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.backupExportedToast(report));
    } catch (e) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.backupFailedToast(l10n.formatError(e)));
    } finally {
      if (tmpFile != null && WindChimePlatformBridge.instance.isAndroidHost) {
        try {
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _backupBusy = false);
      }
    }
  }

  Future<void> _importNwceBackup() async {
    if (_backupBusy) return;
    final l10n = ref.read(windChimeL10nProvider);
    WindChimeHaptics.tap();
    setState(() => _backupBusy = true);
    try {
      final pickedPath = await WindChimePlatformBridge.instance
          .pickDocumentWithSaf(
            mimeTypes: const ['application/octet-stream', '*/*'],
          );
      if (pickedPath == null || pickedPath.isEmpty) return;
      final supportDir = await getApplicationSupportDirectory();
      final report = await rust_set.importNwceBackup(
        srcPath: pickedPath,
        avatarDestDir: supportDir.path,
      );
      await ref.read(engineControllerProvider).reloadAfterBackupImport();
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.backupImportedToast(report));
    } catch (e) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.backupFailedToast(l10n.formatError(e)));
    } finally {
      if (mounted) {
        setState(() => _backupBusy = false);
      }
    }
  }

  String _formatHex(Color c) {
    return '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  int _lastHapticPreviewBucket = -1;

  Future<void> _pickSettingsAvatar() async {
    WindChimeHaptics.tap();
    final source = await WindChimePlatformBridge.instance
        .pickAvatarSourceImage();
    if (!mounted || source == null) return;
    ref.read(shellNavigationProvider.notifier).openAvatarCrop(source);
  }

  Future<void> _clearSettingsAvatar() async {
    WindChimeHaptics.tap();
    await WindChimePlatformBridge.instance.clearAvatarImage();
    await ref.read(uiPrefsProvider.notifier).setSettingsAvatarPath(null);
    if (!mounted) return;
    final l10n = ref.read(windChimeL10nProvider);
    ref.read(toastProvider.notifier).show(l10n.avatarResetToast);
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

  Future<void> _performResetApp() async {
    final l10n = ref.read(windChimeL10nProvider);
    WindChimeHaptics.heavy();
    try {
      await ref.read(engineControllerProvider).resetAppData();
      if (!mounted) return;
      setState(() {
        _rootStats = const [];
      });
      ref.read(toastProvider.notifier).show(l10n.resetAppDoneToast);
    } catch (e) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.resetAppFailedToast(l10n.formatError(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final nav = ref.watch(shellNavigationProvider);
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final media = MediaQuery.of(context);
    final contentWidth = (media.size.width * 0.90).clamp(280.0, 520.0);

    final sub = nav.settingsSubPage;
    if (sub != SettingsSubPage.root &&
        sub != SettingsSubPage.themeColor &&
        sub != SettingsSubPage.blurSlider) {
      _activeLevel2 = sub;
    }

    // 3-column horizontal track (`0 / -100% / -200%`):
    // `root` -> 0, Level-2 subpages -> 1, `blurSlider` -> 2 (W40 #9 flattened UI Settings).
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
                final showLevel3 = pageIndex == 2 || trackPos > 1.005;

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
                                          l10n,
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
                                          l10n,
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
                                          l10n,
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
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    return switch (sub) {
      SettingsSubPage.uiAppearance =>
        _buildUiAppearancePage(glass, l10n, bottomPad),
      SettingsSubPage.audioDiagnostics =>
        _buildAudioDiagnosticsPage(glass, l10n, bottomPad),
      SettingsSubPage.folderManager =>
        _buildFolderManagerPage(glass, l10n, bottomPad),
      SettingsSubPage.softwareSettings =>
        _buildSoftwareSettingsPage(glass, l10n, bottomPad),
      SettingsSubPage.about => _buildAboutPage(glass, l10n, bottomPad),
      _ => _buildUiAppearancePage(glass, l10n, bottomPad),
    };
  }

  // -------------------------------------------------------------------------
  // Page 3.0: Root Settings Hub
  // -------------------------------------------------------------------------

  Widget _buildRootPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    ShellNavigationState nav,
    double bottomPad,
  ) {
    final currentLang = ref.watch(uiPrefsProvider.select((s) => s.language));
    final avatarPath = ref.watch(
      uiPrefsProvider.select((s) => s.settingsAvatarPath),
    );
    final hasCustomAvatar = avatarPath != null && avatarPath.isNotEmpty;

    return WindChimeFeatherMask(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.root),
      preset: WindChimeFeatherPreset.vertical25,
      child: ListView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.only(top: 6, bottom: bottomPad),
        children: [
          // Circular 96×96 Glass Gear Crest / Custom Gallery Avatar (`setting.css:26-55`)
          // Tap to pick a photo from gallery; long-press custom avatar to restore default gear icon.
          Center(
            child: Column(
              children: [
                const SizedBox(height: 16),
                WindChimeTactileButton(
                  width: 96,
                  height: 96,
                  circularHitTest: true,
                  borderRadius: BorderRadius.circular(48),
                  pressedScale: WindChimeMotion.scaleButtonPress,
                  semanticLabel: l10n.changeAvatarSemantic,
                  onTap: () => unawaited(_pickSettingsAvatar()),
                  onLongPress: hasCustomAvatar
                      ? () {
                          WindChimeHaptics.heavy();
                          ref
                              .read(shellNavigationProvider.notifier)
                              .openConfirmDialog(
                                ConfirmDialogPayload(
                                  title: l10n.resetAvatarTitle,
                                  message: l10n.resetAvatarMessage,
                                  confirmLabel: l10n.resetAvatarConfirm,
                                  onConfirm: () =>
                                      unawaited(_clearSettingsAvatar()),
                                ),
                              );
                        }
                      : null,
                  builder: (_, fg, _) => WindChimeGlassContainer(
                    width: 96,
                    height: 96,
                    borderRadius: BorderRadius.circular(48),
                    alignment: Alignment.center,
                    child: hasCustomAvatar
                        ? ClipOval(
                            child: Image.file(
                              File(avatarPath),
                              key: ValueKey<String>(avatarPath),
                              width: 96,
                              height: 96,
                              fit: BoxFit.cover,
                              cacheWidth: 256,
                              filterQuality: FilterQuality.medium,
                              errorBuilder: (_, _, _) => WindChimeIcon(
                                WindChimeIconData.settingsGear,
                                size: 52,
                                color: fg,
                              ),
                            ),
                          )
                        : WindChimeIcon(
                            WindChimeIconData.settingsGear,
                            size: 52,
                            color: fg,
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.settingsTitle,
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

          // Dual Core Card: UI Appearance | Audio & Diagnostics (`setting_config`: 98px)
          WindChimeGlassContainer(
            height: 98,
            borderRadius: BorderRadius.circular(25),
            child: Row(
              children: [
                Expanded(
                  child: WindChimeTactileButton(
                    width: double.infinity,
                    height: double.infinity,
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
                          l10n.uiAppearanceTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
                    width: double.infinity,
                    height: double.infinity,
                    pressedScale: WindChimeMotion.scaleContainerPress,
                    onTap: () {
                      ref
                          .read(shellNavigationProvider.notifier)
                          .openSettingsSubPage(SettingsSubPage.audioDiagnostics);
                    },
                    builder: (_, fg, _) => Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        WindChimeIcon(
                          WindChimeIconData.audioWave,
                          size: 27,
                          color: fg,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.audioDiagnosticsTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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

          // 3. Language Switch (`中文` | `English`) persisted in SQLite `app_kv`
          WindChimeGlassContainer(
            height: 62,
            borderRadius: BorderRadius.circular(22),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(
                  Icons.translate_rounded,
                  size: 22,
                  color: glass.foregroundColor,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.languageTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                      Text(
                        l10n.languageSubtitle,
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
                const SizedBox(width: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final lang in WindChimeLanguage.values) ...[
                      if (lang != WindChimeLanguage.values.first)
                        const SizedBox(width: 6),
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        height: 32,
                        minTouchSize: 34,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        borderRadius: BorderRadius.circular(16),
                        isActive: currentLang == lang,
                        pressedScale: WindChimeMotion.scaleButtonPress,
                        onTap: () {
                          WindChimeHaptics.tap();
                          unawaited(
                            ref
                                .read(uiPrefsProvider.notifier)
                                .setLanguage(lang),
                          );
                        },
                        builder: (_, fg, _) => Text(
                          lang.nativeLabel,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: currentLang == lang ? glass.accentColor : fg,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // 4. Multi-Folder Library Manager (moved below Language per W38 5-section spec)
          _settingsRow(
            glass: glass,
            icon: Icons.folder_copy_outlined,
            title: l10n.folderManagerTitle,
            subtitle: l10n.folderManagerSubtitle,
            onTap: () {
              unawaited(_refreshFoldersData());
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.folderManager);
            },
          ),
          const SizedBox(height: 10),

          // 5. Software Settings (Export `.nwce`, Import `.nwce`, Reset App)
          _settingsRow(
            glass: glass,
            icon: Icons.tune_rounded,
            title: l10n.softwareSettingsTitle,
            subtitle: l10n.softwareSettingsSubtitle,
            onTap: () => ref
                .read(shellNavigationProvider.notifier)
                .openSettingsSubPage(SettingsSubPage.softwareSettings),
          ),
          const SizedBox(height: 10),

          // About with Cat-Fox Easter Egg (`ヽ(=^･ω･^=)丿` until leaving Settings, doc/01 §3.2)
          _settingsRow(
            glass: glass,
            icon: Icons.pets_rounded,
            title: nav.aboutEasterEggTriggered
                ? WindChimeCopy.menuAboutEasterEgg
                : l10n.aboutTitle,
            subtitle: WindChimeCopy.appVersion,
            onTap: () => ref
                .read(shellNavigationProvider.notifier)
                .openSettingsSubPage(SettingsSubPage.about),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.1: UI Settings (Taskbar hidden automatically!)
  // -------------------------------------------------------------------------

  Widget _buildUiAppearancePage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final prefs = ref.watch(uiPrefsProvider);
    final selectedThemeMode = _pendingThemeMode ?? prefs.uiMode;
    final canConfirmThemeSwitch = selectedThemeMode != prefs.uiMode;

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.uiAppearance),
      children: [
        _subPageHeader(l10n.uiAppearanceTitle, glass, l10n),
        const SizedBox(height: 6),
        Expanded(
          child: WindChimeFeatherMask(
            preset: WindChimeFeatherPreset.vertical25,
            child: ListView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: EdgeInsets.only(top: 10, bottom: bottomPad),
              children: [
                // 1. Switch Theme (`液态 / 简约 / 灵动 / 个性化`) + Confirm Button (White Fade)
                WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.layers_outlined,
                            size: 20,
                            color: glass.foregroundColor,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l10n.switchThemeTitle,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                    color: glass.foregroundStrongColor,
                                  ),
                                ),
                                Text(
                                  l10n.switchThemeSubtitle,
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
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final mode in WindChimeUiMode.values)
                            WindChimeTactileButton(
                              useGlassContainer: true,
                              height: 34,
                              minTouchSize: 34,
                              padding: const EdgeInsets.symmetric(horizontal: 13),
                              borderRadius: BorderRadius.circular(17),
                              isActive: selectedThemeMode == mode,
                              pressedScale: WindChimeMotion.scaleButtonPress,
                              onTap: () {
                                WindChimeHaptics.tap();
                                setState(() => _pendingThemeMode = mode);
                              },
                              builder: (_, fg, _) => Text(
                                l10n.uiThemeModeLabel(mode),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: selectedThemeMode == mode
                                      ? glass.accentColor
                                      : fg,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Opacity(
                        opacity: canConfirmThemeSwitch ? 1.0 : 0.48,
                        child: WindChimeTactileButton(
                          key: const ValueKey<String>('fluid_confirm_theme_btn'),
                          useGlassContainer: true,
                          width: double.infinity,
                          height: 38,
                          minTouchSize: 38,
                          borderRadius: BorderRadius.circular(19),
                          isActive: canConfirmThemeSwitch,
                          pressedScale: WindChimeMotion.scaleButtonPress,
                          onTap: canConfirmThemeSwitch
                              ? () {
                                  WindChimeHaptics.impact();
                                  ref
                                      .read(themeTransitionProvider.notifier)
                                      .requestSwitch(selectedThemeMode);
                                }
                              : null,
                          builder: (_, fg, _) => Text(
                            canConfirmThemeSwitch
                                ? l10n.confirmSwitchThemeBtn
                                : l10n.themeAlreadyActiveBtn,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: canConfirmThemeSwitch
                                  ? glass.accentColor
                                  : fg,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),

              // 2. Flattened Theme Color & Visual Controls (W40 #9: direct access without submenu)
              WindChimeTactileButton(
                useGlassContainer: true,
                width: double.infinity,
                height: 64,
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                pressedScale: WindChimeMotion.scaleContainerPress,
                onTap: () => ref
                    .read(shellNavigationProvider.notifier)
                    .openModal(ActiveModalKind.colorPicker),
                builder: (_, fg, _) => Row(
                  children: [
                    Icon(Icons.palette_outlined, size: 22, color: fg),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.accentColorTitle,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            l10n.accentColorSubtitle,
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
                    const SizedBox(width: 10),
                    Text(
                      _formatHex(prefs.accentColor),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: glass.foregroundColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: prefs.accentColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.8),
                          width: 1.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // 2b. Auto Accent from Cover (falls back to user accent on default CD.png)
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.colorize_rounded,
                      size: 22,
                      color: glass.foregroundColor,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.accentFromCoverTitle,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            l10n.accentFromCoverSubtitle,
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
                    const SizedBox(width: 8),
                    WindChimeGlassToggle(
                      value: prefs.accentFromCover,
                      onChanged: (v) => unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setAccentFromCover(v),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // 2c. Button Press Highlight Toggle
              WindChimeGlassContainer(
                height: 62,
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 22,
                      color: glass.foregroundColor,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.buttonHighlightTitle,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            l10n.buttonHighlightSubtitle,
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
                    const SizedBox(width: 8),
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

              // 2d. Background Blur Intensity Row -> Direct Level-3 Blur Slider (W40 #9)
              _settingsRow(
                glass: glass,
                icon: Icons.blur_on_rounded,
                title: l10n.adjustBlurTitle,
                subtitle: l10n.blurIntensitySubtitle(prefs.blurIntensity),
                trailing: Text(
                  '${prefs.blurIntensity.round()}px',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: glass.foregroundColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                onTap: () => ref
                    .read(shellNavigationProvider.notifier)
                    .openSettingsSubPage(SettingsSubPage.blurSlider),
              ),
              const SizedBox(height: 12),

              // 2e. Font Display Mode (`自动 / 浅色 / 深色`)
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.contrast_rounded,
                          size: 20,
                          color: glass.foregroundColor,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          l10n.fontDisplayTitle,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        for (final mode in FontDisplayMode.values) ...[
                          if (mode != FontDisplayMode.values.first)
                            const SizedBox(width: 8),
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              width: double.infinity,
                              height: 36,
                              minTouchSize: 36,
                              borderRadius: BorderRadius.circular(18),
                              isActive: prefs.fontDisplayMode == mode,
                              pressedScale: WindChimeMotion.scaleButtonPress,
                              onTap: () {
                                WindChimeHaptics.tap();
                                unawaited(
                                  ref
                                      .read(uiPrefsProvider.notifier)
                                      .setFontDisplayMode(mode),
                                );
                              },
                              builder: (_, fg, _) => Text(
                                l10n.fontDisplayModeLabel(mode),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: prefs.fontDisplayMode == mode
                                      ? glass.accentColor
                                      : fg,
                                ),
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

              // 3. Haptic Feedback Toggle + Inline Liquid-Glass Strength Slider (`10% ~ 100%`)
              _buildHapticSettingsCard(glass, l10n, prefs),
              const SizedBox(height: 12),

              // 4. Playback Cover Interaction (`点按封面切换歌词`; swipe UP always opens lyrics, horizontal switches tracks)
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.album_outlined,
                          size: 20,
                          color: glass.foregroundColor,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          l10n.playerCoverSectionTitle,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.tapCoverToggleLyricsTitle,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: glass.foregroundStrongColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l10n.tapCoverToggleLyricsSubtitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.2,
                                  color: glass.foregroundMutedColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        WindChimeGlassToggle(
                          value: prefs.tapCoverToggleLyrics,
                          onChanged: (v) => unawaited(
                            ref
                                .read(uiPrefsProvider.notifier)
                                .setTapCoverToggleLyrics(v),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // 4b. Lyrics Switch Motion (`切换动画速度` 0.5x~2.0x + `逐行错落间隔` 0ms~80ms)
              _buildLyricsMotionCard(glass, l10n, prefs),
              const SizedBox(height: 12),

              // 5. Progress Bar Drag Mode (`绝对模式` / `相对模式` / `混合模式（默认）`)
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.linear_scale_rounded,
                          size: 20,
                          color: glass.foregroundColor,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n.progressDragModeTitle,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.progressDragModeDesc(prefs.progressDragMode),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final mode in ProgressDragMode.values)
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            height: 34,
                            minTouchSize: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            borderRadius: BorderRadius.circular(17),
                            isActive: prefs.progressDragMode == mode,
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            onTap: () {
                              WindChimeHaptics.tap();
                              unawaited(
                                ref
                                    .read(uiPrefsProvider.notifier)
                                    .setProgressDragMode(mode),
                              );
                            },
                            builder: (_, fg, _) => Text(
                              l10n.progressDragModeLabel(mode),
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w700,
                                color: prefs.progressDragMode == mode
                                    ? glass.accentColor
                                    : fg,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // 6. Progress Bar Show Audio Brief Toggle
              WindChimeGlassContainer(
                height: 62,
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      size: 22,
                      color: glass.foregroundColor,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        l10n.progressShowAudioInfoTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    WindChimeGlassToggle(
                      value: prefs.progressShowAudioInfo,
                      onChanged: (v) => unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setProgressShowAudioInfo(v),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          ),
        ),
      ],
    );
  }

  Widget _buildLyricsMotionCard(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    UiPrefsState prefs,
  ) {
    final speedRatio =
        ((prefs.lyricsAnimSpeed - UiPrefsState.minLyricsAnimSpeed) /
                (UiPrefsState.maxLyricsAnimSpeed -
                    UiPrefsState.minLyricsAnimSpeed))
            .clamp(0.0, 1.0);
    final staggerRatio =
        ((prefs.lyricsLineStaggerMs - UiPrefsState.minLyricsLineStaggerMs) /
                (UiPrefsState.maxLyricsLineStaggerMs -
                    UiPrefsState.minLyricsLineStaggerMs))
            .clamp(0.0, 1.0);

    Widget buildCapsuleSlider({
      required double ratio,
      required String leftLabel,
      required String centerLabel,
      required String rightLabel,
      required void Function(double frac) onFraction,
    }) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth.clamp(1.0, 2000.0);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) {
              WindChimeHaptics.tick();
              onFraction((d.localPosition.dx / w).clamp(0.0, 1.0));
            },
            onHorizontalDragStart: (d) =>
                onFraction((d.localPosition.dx / w).clamp(0.0, 1.0)),
            onHorizontalDragUpdate: (d) =>
                onFraction((d.localPosition.dx / w).clamp(0.0, 1.0)),
            child: WindChimeGlassContainer(
              height: 36,
              borderRadius: BorderRadius.circular(18),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: ratio.clamp(0.06, 1.0),
                      heightFactor: 1.0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: glass.accentColor.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          leftLabel,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: glass.foregroundColor,
                          ),
                        ),
                        Text(
                          centerLabel,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Text(
                          rightLabel,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: glass.foregroundColor,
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
      );
    }

    return WindChimeGlassContainer(
      key: const ValueKey<String>('settings_lyrics_motion_card'),
      borderRadius: BorderRadius.circular(22),
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.subtitles_outlined,
                size: 20,
                color: glass.foregroundColor,
              ),
              const SizedBox(width: 10),
              Text(
                l10n.lyricsAnimSectionTitle,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            l10n.lyricsAnimSpeedTitle,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            l10n.lyricsAnimSpeedSubtitle,
            style: TextStyle(
              fontSize: 11.2,
              color: glass.foregroundMutedColor,
            ),
          ),
          const SizedBox(height: 8),
          buildCapsuleSlider(
            ratio: speedRatio,
            leftLabel: l10n.lyricsSpeedSlow,
            centerLabel: '${prefs.lyricsAnimSpeed.toStringAsFixed(1)}x',
            rightLabel: l10n.lyricsSpeedFast,
            onFraction: (frac) {
              final raw =
                  UiPrefsState.minLyricsAnimSpeed +
                  frac *
                      (UiPrefsState.maxLyricsAnimSpeed -
                          UiPrefsState.minLyricsAnimSpeed);
              final snapped = (raw * 10.0).round() / 10.0;
              if ((snapped - prefs.lyricsAnimSpeed).abs() >= 0.05) {
                WindChimeHaptics.tickThrottled();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setLyricsAnimSpeed(snapped),
                );
              }
            },
          ),
          const SizedBox(height: 12),
          Text(
            l10n.lyricsLineStaggerTitle,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            l10n.lyricsLineStaggerSubtitle,
            style: TextStyle(
              fontSize: 11.2,
              color: glass.foregroundMutedColor,
            ),
          ),
          const SizedBox(height: 8),
          buildCapsuleSlider(
            ratio: staggerRatio,
            leftLabel: l10n.lyricsStaggerSync,
            centerLabel: '${prefs.lyricsLineStaggerMs}ms',
            rightLabel: l10n.lyricsStaggerFlow,
            onFraction: (frac) {
              final raw =
                  UiPrefsState.minLyricsLineStaggerMs +
                  frac *
                      (UiPrefsState.maxLyricsLineStaggerMs -
                          UiPrefsState.minLyricsLineStaggerMs);
              final snapped = ((raw / 5.0).round() * 5).clamp(
                UiPrefsState.minLyricsLineStaggerMs,
                UiPrefsState.maxLyricsLineStaggerMs,
              );
              if (snapped != prefs.lyricsLineStaggerMs) {
                WindChimeHaptics.tickThrottled();
                unawaited(
                  ref
                      .read(uiPrefsProvider.notifier)
                      .setLyricsLineStaggerMs(snapped),
                );
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildHapticSettingsCard(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    UiPrefsState prefs,
  ) {
    final strengthPercent = (prefs.hapticStrength * 100).round().clamp(10, 100);
    final fillRatio =
        ((prefs.hapticStrength - WindChimeHaptics.minStrength) /
                (WindChimeHaptics.maxStrength - WindChimeHaptics.minStrength))
            .clamp(0.0, 1.0);

    return WindChimeGlassContainer(
      borderRadius: BorderRadius.circular(22),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.vibration_rounded,
                size: 22,
                color: glass.foregroundColor,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.hapticFeedbackTitle,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    Text(
                      l10n.hapticFeedbackSubtitle(
                        enabled: prefs.hapticEnabled,
                        percent: strengthPercent,
                      ),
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
              const SizedBox(width: 8),
              WindChimeGlassToggle(
                value: prefs.hapticEnabled,
                onChanged: (v) => unawaited(
                  ref.read(uiPrefsProvider.notifier).setHapticEnabled(v),
                ),
              ),
            ],
          ),
          AnimatedSize(
            duration: WindChimeMotion.medium,
            curve: WindChimeMotion.jelly,
            alignment: Alignment.topCenter,
            child: prefs.hapticEnabled
                ? Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final w = constraints.maxWidth.clamp(1.0, 2000.0);
                        double strengthForDx(double dx) {
                          final frac = (dx / w).clamp(0.0, 1.0);
                          final raw =
                              WindChimeHaptics.minStrength +
                              frac *
                                  (WindChimeHaptics.maxStrength -
                                      WindChimeHaptics.minStrength);
                          // Snap cleanly to 1% increments (`0.10 .. 1.00`)
                          return (raw * 100).round() / 100.0;
                        }

                        void onSlide(double dx, {bool commit = false}) {
                          final next = strengthForDx(dx);
                          final bucket = ((next * 100).round() ~/ 5);
                          if (commit) {
                            _lastHapticPreviewBucket = bucket;
                            unawaited(
                              ref
                                  .read(uiPrefsProvider.notifier)
                                  .commitHapticStrength(next),
                            );
                            WindChimeHaptics.tap();
                          } else {
                            ref
                                .read(uiPrefsProvider.notifier)
                                .setHapticStrengthPreview(next);
                            if (bucket != _lastHapticPreviewBucket) {
                              _lastHapticPreviewBucket = bucket;
                              WindChimeHaptics.previewTapThrottled();
                            }
                          }
                        }

                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (d) =>
                              onSlide(d.localPosition.dx, commit: true),
                          onHorizontalDragStart: (d) =>
                              onSlide(d.localPosition.dx),
                          onHorizontalDragUpdate: (d) =>
                              onSlide(d.localPosition.dx),
                          onHorizontalDragEnd: (_) => unawaited(
                            ref
                                .read(uiPrefsProvider.notifier)
                                .commitHapticStrength(
                                  ref.read(uiPrefsProvider).hapticStrength,
                                ),
                          ),
                          child: WindChimeGlassContainer(
                            height: 38,
                            borderRadius: BorderRadius.circular(19),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: (0.10 + fillRatio * 0.90).clamp(
                                    0.10,
                                    1.0,
                                  ),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: glass.accentColor.withValues(
                                        alpha: 0.65,
                                      ),
                                      borderRadius: BorderRadius.circular(19),
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        l10n.hapticLightLabel,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: glass.foregroundStrongColor,
                                        ),
                                      ),
                                      Text(
                                        '$strengthPercent%',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: glass.foregroundStrongColor,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                      Text(
                                        l10n.hapticStrongLabel,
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
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.2: Handle-Free Full-Fill Liquid Blur Slider (0px..50px, Taskbar hidden!)
  // -------------------------------------------------------------------------

  Widget _buildBlurSliderPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final blur = ref.watch(uiPrefsProvider.select((s) => s.blurIntensity));

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.blurSlider),
      children: [
        _subPageHeader(l10n.blurIntensityTitle, glass, l10n),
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
        const SizedBox(height: 32),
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
                            l10n.blurClearLabel,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            l10n.blurAmbientLabel,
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
  // Page 3.3: Audio Settings (Output Interface, Fade, Gapless, Buffer, SRC)
  // -------------------------------------------------------------------------

  Widget _buildAudioDiagnosticsPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final activePref = ref.watch(
      uiPrefsProvider.select((s) => s.audioBackendPref),
    );
    final supportsAAudio = ref.watch(
      uiPrefsProvider.select((s) => s.supportsAAudio),
    );
    final audioOpts = ref.watch(uiPrefsProvider.select((s) => s.audioOptions));
    final selected =
        (!supportsAAudio || activePref == AudioBackendPreferenceDto.openSlEs)
        ? AudioBackendPreferenceDto.openSlEs
        : AudioBackendPreferenceDto.aAudio;

    const options = <AudioBackendPreferenceDto>[
      AudioBackendPreferenceDto.aAudio,
      AudioBackendPreferenceDto.openSlEs,
    ];
    const fadePresetsMs = <int>[150, 250, 400, 600];

    void updateAudioOptions(AudioAdvancedOptionsDto next) {
      WindChimeHaptics.tap();
      unawaited(ref.read(uiPrefsProvider.notifier).setAudioDspOptions(next));
    }

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.audioDiagnostics),
      children: [
        _subPageHeader(l10n.audioDiagnosticsTitle, glass, l10n),
        const SizedBox(height: 6),
        Expanded(
          child: WindChimeFeatherMask(
            preset: WindChimeFeatherPreset.vertical25,
            child: ListView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: EdgeInsets.only(top: 10, bottom: bottomPad),
              children: [
              // 1. Audio Output Interface (`AAudio` / `OpenSL ES`)
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        WindChimeIcon(
                          WindChimeIconData.audioWave,
                          size: 20,
                          color: glass.accentColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.backendFallbackTitle,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      l10n.backendFallbackHintForDevice(
                        supportsAAudio: supportsAAudio,
                      ),
                      style: TextStyle(
                        fontSize: 12.2,
                        height: 1.45,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                    const SizedBox(height: 14),
                    for (int i = 0; i < options.length; i++) ...[
                      if (i > 0) const SizedBox(height: 10),
                      Builder(
                        builder: (context) {
                          final opt = options[i];
                          final isDisabled =
                              opt == AudioBackendPreferenceDto.aAudio &&
                              !supportsAAudio;
                          final isSelected = !isDisabled && selected == opt;
                          return Semantics(
                            enabled: !isDisabled,
                            child: Opacity(
                              opacity: isDisabled ? 0.42 : 1.0,
                              child: WindChimeTactileButton(
                                useGlassContainer: true,
                                width: double.infinity,
                                height: 62,
                                borderRadius: BorderRadius.circular(20),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                pressedScale:
                                    WindChimeMotion.scaleContainerPress,
                                isActive: isSelected,
                                onTap: isDisabled
                                    ? null
                                    : () {
                                        if (isSelected) return;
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
                                builder: (_, fg, _) => Row(
                                  children: [
                                    WindChimeIcon(
                                      opt == AudioBackendPreferenceDto.aAudio
                                          ? WindChimeIconData.windChimeBell
                                          : WindChimeIconData.audioWave,
                                      size: 20,
                                      color: isDisabled
                                          ? glass.foregroundMutedColor
                                          : (isSelected
                                                ? glass.accentColor
                                                : glass.foregroundColor),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            l10n.backendOptionLabel(opt),
                                            style: TextStyle(
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w700,
                                              color: isDisabled
                                                  ? glass.foregroundMutedColor
                                                  : (isSelected
                                                        ? glass.accentColor
                                                        : glass
                                                              .foregroundStrongColor),
                                            ),
                                          ),
                                          Text(
                                            isDisabled
                                                ? l10n
                                                      .aAudioUnsupportedAndroid7Desc
                                                : l10n.backendOptionDesc(opt),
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
                                    AnimatedOpacity(
                                      opacity: isSelected ? 1.0 : 0.0,
                                      duration: WindChimeMotion.fast,
                                      child: Icon(
                                        Icons.check_circle_rounded,
                                        size: 20,
                                        color: glass.accentColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // 2. Fade In / Out Setting
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.waves_rounded,
                          size: 22,
                          color: glass.foregroundColor,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.audioFadeTitle,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
                                  color: glass.foregroundStrongColor,
                                ),
                              ),
                              Text(
                                l10n.audioFadeSubtitle,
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
                        const SizedBox(width: 8),
                        WindChimeGlassToggle(
                          value: audioOpts.fadeEnabled,
                          onChanged: (v) => updateAudioOptions(
                            AudioAdvancedOptionsDto(
                              gaplessEnabled: audioOpts.gaplessEnabled,
                              fadeEnabled: v,
                              fadeDurationMs: audioOpts.fadeDurationMs,
                              bufferPreset: audioOpts.bufferPreset,
                              customBufferMs: audioOpts.customBufferMs,
                              srcMode: audioOpts.srcMode,
                              shuffleKeepCurrentFirst:
                                  audioOpts.shuffleKeepCurrentFirst,
                            ),
                          ),
                        ),
                      ],
                    ),
                    AnimatedSize(
                      duration: WindChimeMotion.medium,
                      curve: WindChimeMotion.jelly,
                      alignment: Alignment.topCenter,
                      child: audioOpts.fadeEnabled
                          ? Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Row(
                                children: [
                                  for (final ms in fadePresetsMs) ...[
                                    if (ms != fadePresetsMs.first)
                                      const SizedBox(width: 6),
                                    Expanded(
                                      child: WindChimeTactileButton(
                                        useGlassContainer: true,
                                        width: double.infinity,
                                        height: 32,
                                        minTouchSize: 32,
                                        borderRadius: BorderRadius.circular(16),
                                        isActive:
                                            audioOpts.fadeDurationMs == ms,
                                        pressedScale:
                                            WindChimeMotion.scaleButtonPress,
                                        onTap: () => updateAudioOptions(
                                          AudioAdvancedOptionsDto(
                                            gaplessEnabled:
                                                audioOpts.gaplessEnabled,
                                            fadeEnabled: true,
                                            fadeDurationMs: ms,
                                            bufferPreset:
                                                audioOpts.bufferPreset,
                                            customBufferMs:
                                                audioOpts.customBufferMs,
                                            srcMode: audioOpts.srcMode,
                                            shuffleKeepCurrentFirst: audioOpts
                                                .shuffleKeepCurrentFirst,
                                          ),
                                        ),
                                        builder: (_, fg, _) => Text(
                                          '${ms}ms',
                                          style: TextStyle(
                                            fontSize: 11.8,
                                            fontWeight: FontWeight.w700,
                                            color:
                                                audioOpts.fadeDurationMs == ms
                                                ? glass.accentColor
                                                : fg,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // 3. Gapless Playback Setting
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.all_inclusive_rounded,
                      size: 22,
                      color: glass.foregroundColor,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.audioGaplessTitle,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            l10n.audioGaplessSubtitle,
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
                    const SizedBox(width: 8),
                    WindChimeGlassToggle(
                      value: audioOpts.gaplessEnabled,
                      onChanged: (v) => updateAudioOptions(
                        AudioAdvancedOptionsDto(
                          gaplessEnabled: v,
                          fadeEnabled: audioOpts.fadeEnabled,
                          fadeDurationMs: audioOpts.fadeDurationMs,
                          bufferPreset: audioOpts.bufferPreset,
                          customBufferMs: audioOpts.customBufferMs,
                          srcMode: audioOpts.srcMode,
                          shuffleKeepCurrentFirst:
                              audioOpts.shuffleKeepCurrentFirst,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // 3b. Keep Current Track First on Shuffle (W40 #1, default OFF)
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.shuffle_rounded,
                      size: 22,
                      color: glass.foregroundColor,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.shuffleKeepCurrentFirstTitle,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            l10n.shuffleKeepCurrentFirstSubtitle,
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
                    const SizedBox(width: 8),
                    WindChimeGlassToggle(
                      value: audioOpts.shuffleKeepCurrentFirst,
                      onChanged: (v) => updateAudioOptions(
                        AudioAdvancedOptionsDto(
                          gaplessEnabled: audioOpts.gaplessEnabled,
                          fadeEnabled: audioOpts.fadeEnabled,
                          fadeDurationMs: audioOpts.fadeDurationMs,
                          bufferPreset: audioOpts.bufferPreset,
                          customBufferMs: audioOpts.customBufferMs,
                          srcMode: audioOpts.srcMode,
                          shuffleKeepCurrentFirst: v,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // 4. Buffer & Resampling Group (`缓冲区设置` + custom slider & 5-option `SRC 采样设置`)
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 8),
                child: Text(
                  '（${l10n.audioBufferGroupTitle}）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundColor,
                  ),
                ),
              ),
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.audioBufferTitle,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final preset in AudioBufferPresetDto.values)
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            height: 34,
                            minTouchSize: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            borderRadius: BorderRadius.circular(17),
                            isActive: audioOpts.bufferPreset == preset,
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            onTap: () => updateAudioOptions(
                              AudioAdvancedOptionsDto(
                                gaplessEnabled: audioOpts.gaplessEnabled,
                                fadeEnabled: audioOpts.fadeEnabled,
                                fadeDurationMs: audioOpts.fadeDurationMs,
                                bufferPreset: preset,
                                customBufferMs: audioOpts.customBufferMs,
                                srcMode: audioOpts.srcMode,
                                shuffleKeepCurrentFirst:
                                    audioOpts.shuffleKeepCurrentFirst,
                              ),
                            ),
                            builder: (_, fg, _) => Text(
                              l10n.audioBufferLabel(preset),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: audioOpts.bufferPreset == preset
                                    ? glass.accentColor
                                    : fg,
                              ),
                            ),
                          ),
                      ],
                    ),
                    AnimatedSize(
                      duration: WindChimeMotion.medium,
                      curve: WindChimeMotion.jelly,
                      alignment: Alignment.topCenter,
                      child: audioOpts.bufferPreset ==
                              AudioBufferPresetDto.custom
                          ? Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final w = constraints.maxWidth.clamp(
                                    1.0,
                                    2000.0,
                                  );
                                  final curMs = audioOpts.customBufferMs.clamp(
                                    20,
                                    500,
                                  );
                                  final fillFrac = ((curMs - 20) / 480.0).clamp(
                                    0.0,
                                    1.0,
                                  );

                                  void updateCustomBuf(double dx) {
                                    final nextMs =
                                        (20 +
                                                ((dx / w).clamp(0.0, 1.0) * 480)
                                                    .round())
                                            .clamp(20, 500);
                                    if (nextMs != curMs) {
                                      unawaited(
                                        ref
                                            .read(uiPrefsProvider.notifier)
                                            .setAudioDspOptions(
                                              AudioAdvancedOptionsDto(
                                                gaplessEnabled:
                                                    audioOpts.gaplessEnabled,
                                                fadeEnabled:
                                                    audioOpts.fadeEnabled,
                                                fadeDurationMs:
                                                    audioOpts.fadeDurationMs,
                                                bufferPreset:
                                                    AudioBufferPresetDto.custom,
                                                customBufferMs: nextMs,
                                                srcMode: audioOpts.srcMode,
                                                shuffleKeepCurrentFirst: audioOpts
                                                    .shuffleKeepCurrentFirst,
                                              ),
                                            ),
                                      );
                                    }
                                  }

                                  return GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTapDown: (d) =>
                                        updateCustomBuf(d.localPosition.dx),
                                    onHorizontalDragUpdate: (d) =>
                                        updateCustomBuf(d.localPosition.dx),
                                    child: WindChimeGlassContainer(
                                      height: 38,
                                      borderRadius: BorderRadius.circular(19),
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          FractionallySizedBox(
                                            alignment: Alignment.centerLeft,
                                            widthFactor: (0.08 +
                                                    fillFrac * 0.92)
                                                .clamp(0.08, 1.0),
                                            child: Container(
                                              decoration: BoxDecoration(
                                                color: glass.accentColor
                                                    .withValues(alpha: 0.65),
                                                borderRadius:
                                                    BorderRadius.circular(19),
                                              ),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                            ),
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment
                                                      .spaceBetween,
                                              children: [
                                                Text(
                                                  '20ms',
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: glass
                                                        .foregroundStrongColor,
                                                  ),
                                                ),
                                                Text(
                                                  '${curMs}ms',
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: glass
                                                        .foregroundStrongColor,
                                                    fontFeatures: const [
                                                      FontFeature
                                                          .tabularFigures(),
                                                    ],
                                                  ),
                                                ),
                                                Text(
                                                  '500ms',
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: glass
                                                        .foregroundStrongColor,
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
                            )
                          : const SizedBox.shrink(),
                    ),
                    const SizedBox(height: 14),
                    Divider(color: glass.dividerColor, height: 1),
                    const SizedBox(height: 14),
                    Text(
                      l10n.audioSrcTitle,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final srcMode in AudioSrcModeDto.values)
                          WindChimeTactileButton(
                            useGlassContainer: true,
                            height: 34,
                            minTouchSize: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            borderRadius: BorderRadius.circular(17),
                            isActive: audioOpts.srcMode == srcMode,
                            pressedScale: WindChimeMotion.scaleButtonPress,
                            onTap: () => updateAudioOptions(
                              AudioAdvancedOptionsDto(
                                gaplessEnabled: audioOpts.gaplessEnabled,
                                fadeEnabled: audioOpts.fadeEnabled,
                                fadeDurationMs: audioOpts.fadeDurationMs,
                                bufferPreset: audioOpts.bufferPreset,
                                customBufferMs: audioOpts.customBufferMs,
                                srcMode: srcMode,
                                shuffleKeepCurrentFirst:
                                    audioOpts.shuffleKeepCurrentFirst,
                              ),
                            ),
                            builder: (_, fg, _) => Text(
                              l10n.audioSrcLabel(srcMode),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: audioOpts.srcMode == srcMode
                                    ? glass.accentColor
                                    : fg,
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
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.4: Multi-Folder Library Manager (W38: launch scan + rich detail cards, no manual input)
  // -------------------------------------------------------------------------

  Widget _buildFolderManagerPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final sync = ref.watch(librarySyncProvider);
    final scanOnLaunch = ref.watch(
      uiPrefsProvider.select((s) => s.scanOnLaunch),
    );

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.folderManager),
      children: [
        _subPageHeader(l10n.folderManagerTitle, glass, l10n),
        const SizedBox(height: 6),
        Expanded(
          child: WindChimeFeatherMask(
            preset: WindChimeFeatherPreset.vertical25,
            child: ListView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: EdgeInsets.only(top: 10, bottom: bottomPad),
              children: [
              // Quick Scan on Launch Toggle
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(22),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.play_lesson_outlined,
                      size: 22,
                      color: glass.foregroundColor,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.scanOnLaunchTitle,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          Text(
                            l10n.scanOnLaunchSubtitle,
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
                    const SizedBox(width: 8),
                    WindChimeGlassToggle(
                      value: scanOnLaunch,
                      onChanged: (v) => unawaited(
                        ref.read(uiPrefsProvider.notifier).setScanOnLaunch(v),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Integrated Quick Scan & Full Rescan Action Row
              Row(
                children: [
                  Expanded(
                    child: WindChimeTactileButton(
                      useGlassContainer: true,
                      width: double.infinity,
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      borderRadius: BorderRadius.circular(22),
                      onTap: () => unawaited(_startScan(fullRescan: false)),
                      builder: (_, fg, _) => Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (sync.scanning && !sync.fullRescan)
                            SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: glass.accentColor,
                              ),
                            )
                          else
                            Icon(Icons.bolt_rounded, size: 18, color: fg),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              sync.scanning && !sync.fullRescan
                                  ? l10n.scanningCount(sync.scanned, sync.total)
                                  : l10n.quickScan,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: WindChimeTactileButton(
                      useGlassContainer: true,
                      width: double.infinity,
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      borderRadius: BorderRadius.circular(22),
                      onTap: () {
                        if (sync.scanning) return;
                        ref
                            .read(shellNavigationProvider.notifier)
                            .openConfirmDialog(
                              ConfirmDialogPayload(
                                title: l10n.confirmFullRescanTitle,
                                message: l10n.confirmFullRescanMessage,
                                confirmLabel: l10n.confirmFullRescanAction,
                                onConfirm: () =>
                                    unawaited(_startScan(fullRescan: true)),
                              ),
                            );
                      },
                      builder: (_, fg, _) => Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (sync.scanning && sync.fullRescan)
                            SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: glass.accentColor,
                              ),
                            )
                          else
                            Icon(Icons.refresh_rounded, size: 18, color: fg),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              sync.scanning && sync.fullRescan
                                  ? l10n.rebuildingCount(
                                      sync.scanned,
                                      sync.total,
                                    )
                                  : l10n.fullRescan,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Pick Local Folder (SAF — manual path input removed per W38)
              WindChimeTactileButton(
                useGlassContainer: true,
                width: double.infinity,
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                borderRadius: BorderRadius.circular(23),
                onTap: () => unawaited(_pickFolderViaSaf()),
                builder: (_, fg, _) => Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.create_new_folder_rounded,
                      size: 18,
                      color: fg,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.pickLocalFolder,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),
              Text(
                l10n.configuredFoldersHeader(_rootStats.length),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundColor,
                ),
              ),
              const SizedBox(height: 8),
              if (_rootStats.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      l10n.noConfiguredFolders,
                      style: TextStyle(color: glass.foregroundMutedColor),
                    ),
                  ),
                )
              else
                for (final root in _rootStats) ...[
                  WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(22),
                    padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.folder_rounded,
                              size: 22,
                              color: glass.accentColor,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                root.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: glass.foregroundStrongColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            WindChimeTactileButton(
                              useGlassContainer: true,
                              width: 34,
                              height: 34,
                              minTouchSize: 38,
                              circularHitTest: true,
                              borderRadius: BorderRadius.circular(17),
                              pressedScale: WindChimeMotion.scaleButtonPress,
                              semanticLabel: l10n.removeFolderSemantic,
                              onTap: () async {
                                await rust_lib.removeLibraryRoot(
                                  rootId: root.id,
                                );
                                await _refreshFoldersData();
                                ref
                                    .read(toastProvider.notifier)
                                    .show(
                                      l10n.folderRemovedToast(root.displayName),
                                    );
                              },
                              builder: (_, _, _) => WindChimeIcon(
                                WindChimeIconData.trash,
                                size: 16,
                                color: glass.warningColor,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          root.path,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: glass.foregroundMutedColor,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l10n.folderDetailMetrics(
                            tracks: root.trackCount,
                            externalPlaylists: root.externalPlaylistCount,
                            sizeText: formatByteSize(
                              root.totalSizeBytes.toInt(),
                            ),
                          ),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: glass.foregroundColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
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
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.5: Software Settings (Export `.nwce`, Import `.nwce`, Reset App)
  // -------------------------------------------------------------------------

  Widget _buildSoftwareSettingsPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.softwareSettings),
      children: [
        _subPageHeader(l10n.softwareSettingsTitle, glass, l10n),
        const SizedBox(height: 6),
        Expanded(
          child: WindChimeFeatherMask(
            preset: WindChimeFeatherPreset.vertical25,
            child: ListView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: EdgeInsets.only(top: 10, bottom: bottomPad),
              children: [
              _settingsRow(
                glass: glass,
                icon: Icons.file_upload_outlined,
                title: l10n.exportDataTitle,
                subtitle: l10n.exportDataSubtitle,
                trailing: _backupBusy
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: glass.accentColor,
                        ),
                      )
                    : null,
                onTap: () => unawaited(_exportNwceBackup()),
              ),
              const SizedBox(height: 12),
              _settingsRow(
                glass: glass,
                icon: Icons.file_download_outlined,
                title: l10n.importDataTitle,
                subtitle: l10n.importDataSubtitle,
                onTap: () => unawaited(_importNwceBackup()),
              ),
              const SizedBox(height: 12),
              _settingsRow(
                glass: glass,
                icon: Icons.restart_alt_rounded,
                title: l10n.resetAppTitle,
                subtitle: l10n.resetAppSubtitle,
                onTap: () {
                  ref
                      .read(shellNavigationProvider.notifier)
                      .openConfirmDialog(
                        ConfirmDialogPayload(
                          title: l10n.confirmResetAppTitle,
                          message: l10n.confirmResetAppMessage,
                          confirmLabel: l10n.confirmResetAppAction,
                          isDestructive: true,
                          onConfirm: () => unawaited(_performResetApp()),
                        ),
                      );
                },
              ),
            ],
          ),
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.5: About Page with Signature 4-Line ASCII Cat (doc/01 §3.2)
  // -------------------------------------------------------------------------

  Widget _buildAboutPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.about),
      children: [
        _subPageHeader(l10n.aboutTitle, glass, l10n),
        const SizedBox(height: 10),
        Expanded(
          child: WindChimeFeatherMask(
            preset: WindChimeFeatherPreset.vertical25,
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: EdgeInsets.only(top: 10, bottom: bottomPad),
              child: Column(
              children: [
                WindChimeGlassContainer(
                  width: double.infinity,
                  borderRadius: BorderRadius.circular(25),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 28,
                  ),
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
                      // Proportional sans font with strict left alignment matching original `setting_about.ets`
                      Center(
                        child: Text(
                          WindChimeCopy.asciiCat,
                          textAlign: TextAlign.left,
                          style: TextStyle(
                            fontSize: 18,
                            height: 1.35,
                            fontWeight: FontWeight.w500,
                            color: glass.readableAccentColor,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        l10n.appName,
                        style: TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w700,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        WindChimeCopy.appVersion,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: glass.foregroundMutedColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.aboutSlogan,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: glass.foregroundColor,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Divider(color: glass.dividerColor, height: 1),
                      const SizedBox(height: 14),
                      Text(
                        l10n.aboutCredits,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: glass.foregroundStrongColor,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Join Community (QQ Group 1080024537) using original `join.svg` vector
                _settingsRow(
                  glass: glass,
                  customIcon: WindChimeIconData.communityJoin,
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

                // Project Repository (GitHub)
                _settingsRow(
                  glass: glass,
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

                // Buy Us a Snack (`讨点吃的` -> confirm modal with `assets/images/save.jpg`)
                _settingsRow(
                  glass: glass,
                  icon: Icons.volunteer_activism_outlined,
                  title: l10n.donateSnackLabel,
                  onTap: () {
                    WindChimeHaptics.tap();
                    ref
                        .read(shellNavigationProvider.notifier)
                        .openConfirmDialog(
                          ConfirmDialogPayload(
                            title: l10n.donateSnackLabel,
                            message: l10n.donateSnackMessage,
                            confirmLabel: l10n.confirm,
                            showCancel: false,
                            imageAsset: WindChimeCopy.snackBowlImageAsset,
                            onConfirm: () {},
                          ),
                        );
                  },
                ),
              ],
            ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _subPageHeader(
    String title,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Row(
      children: [
        WindChimeTactileButton(
          useGlassContainer: true,
          width: 44,
          height: 44,
          circularHitTest: true,
          borderRadius: BorderRadius.circular(22),
          pressedScale: WindChimeMotion.scaleButtonPress,
          semanticLabel: l10n.back,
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
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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
    IconData? icon,
    WindChimeIconData? customIcon,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    return WindChimeTactileButton(
      useGlassContainer: true,
      width: double.infinity,
      height: 62,
      borderRadius: BorderRadius.circular(22),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      pressedScale: WindChimeMotion.scaleContainerPress,
      onTap: onTap,
      builder: (_, fg, _) => Row(
        children: [
          if (customIcon != null)
            WindChimeIcon(customIcon, size: 22, color: fg)
          else if (icon != null)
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
                if (hasSubtitle)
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
}
