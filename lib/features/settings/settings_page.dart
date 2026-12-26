import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/platform_bridge.dart';
import 'package:windchime/app/platform/windchime_haptics.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_copywriting.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/capsule_progress_bar.dart';
import 'package:windchime/app/widgets/feather_mask.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_toggle.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';

/// Page 3: Pure Native Settings Hub (D2: no `ui_mode` selector; D3: no dual-kernel
/// wizard; D8: real output sample rate diagnostics; D9: multi-folder manager with
/// integrated quick/full library scan; bilingual `zh`/`en` switch; About page with
/// `ヽ(=^･ω･^=)丿` easter egg & aligned 4-line ASCII cat).
class WindChimeSettingsPage extends ConsumerStatefulWidget {
  const WindChimeSettingsPage({super.key});

  @override
  ConsumerState<WindChimeSettingsPage> createState() =>
      _WindChimeSettingsPageState();
}

class _WindChimeSettingsPageState extends ConsumerState<WindChimeSettingsPage> {
  List<LibraryRootDto> _roots = const [];
  List<TrackSummaryDto> _externalTracks = const [];
  int _externalTotalCount = 0;
  int _downloadTrackCount = 0;
  String _downloadRootPath = '';
  bool _downloadUsingSandboxFallback = false;

  final TextEditingController _manualPathController = TextEditingController();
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
    }
  }

  @override
  void dispose() {
    _subPageSub?.close();
    _rootsVersionSub?.close();
    _manualPathController.dispose();
    super.dispose();
  }

  Future<void> _refreshFoldersData() async {
    try {
      final roots = await rust_lib.listLibraryRoots();
      final external = await rust_lib.queryTracks(
        filter: const TrackFilterDto.external_(),
        page: const PageRequestDto(offset: 0, limit: 5000),
      );
      // The "Download" counter must reflect the music library root only. `TrackFilter.all()`
      // also counts separately imported external songs, which produced a phantom count for an
      // otherwise empty Download folder — so read the root's own (external-free) folder count.
      final rootListing = await rust_lib.listFolderEntries();
      if (!mounted) return;
      var downloadCount = 0;
      var downloadPath = '';
      var usingFallback = false;
      final downloadRoots = roots
          .where((r) => r.kind == LibraryRootKindDto.legacyDownloadDir)
          .toList(growable: false);
      for (final root in downloadRoots) {
        if (downloadPath.isEmpty) {
          downloadPath = root.path;
          usingFallback = root.path.contains('/files/download');
        }
        for (final folder in rootListing.folders) {
          if (folder.path == root.path) {
            downloadCount = folder.trackCount;
            downloadPath = root.path;
            usingFallback = root.path.contains('/files/download');
            break;
          }
        }
        if (downloadCount > 0) break;
      }
      setState(() {
        _roots = roots;
        _externalTracks = external.items;
        _externalTotalCount = external.totalCount;
        _downloadTrackCount = downloadCount;
        _downloadRootPath = downloadPath;
        _downloadUsingSandboxFallback = usingFallback;
      });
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
      _manualPathController.clear();
      await _refreshFoldersData();
      ref
          .read(toastProvider.notifier)
          .show(
            l10n.folderAddedToast(displayName.isEmpty ? trimmed : displayName),
          );
      // Auto-trigger incremental scan so newly added folders appear immediately in Library!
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
    final name =
        picked.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ??
        picked;
    await _addFolder(picked, name, LibraryRootKindDto.userFolder);
  }

  Future<void> _authorizePublicDownloadOnOhos() async {
    final l10n = ref.read(windChimeL10nProvider);
    WindChimeHaptics.tap();
    try {
      final granted = await WindChimePlatformBridge.instance.ensureDownloadDir(
        allowPicker: true,
      );
      if (granted == null || granted.startsWith('ERR:')) {
        ref
            .read(toastProvider.notifier)
            .show(l10n.importFailed(granted ?? 'unavailable'));
        return;
      }
      final isPublic = !granted.contains('/files/download');
      if (isPublic) {
        final roots = await rust_lib.listLibraryRoots();
        for (final root in roots) {
          if (root.kind == LibraryRootKindDto.legacyDownloadDir &&
              root.path != granted) {
            try {
              await rust_lib.removeLibraryRoot(rootId: root.id);
            } catch (_) {
              // Safe ignore
            }
          }
        }
        final refreshed = await rust_lib.listLibraryRoots();
        if (!refreshed.any((r) => r.path == granted)) {
          await rust_lib.addLibraryRoot(
            path: granted,
            displayName: 'Download',
            kind: LibraryRootKindDto.legacyDownloadDir,
          );
        }
      }
      await _refreshFoldersData();
      unawaited(_startScan(fullRescan: false));
    } catch (e) {
      ref.read(toastProvider.notifier).show(l10n.importFailed('$e'));
    }
  }

  Future<void> _removeExternalTrackOnOhos(
    TrackSummaryDto track,
    WindChimeL10n l10n,
  ) async {
    String? filePath;
    try {
      final detail = await rust_lib.getTrackDetail(trackId: track.id);
      filePath = detail.path;
    } catch (_) {
      // Safe ignore if track detail already absent
    }
    await rust_lib.removeExternalTrack(trackId: track.id);
    if (filePath != null && filePath.contains('/external_songs/')) {
      try {
        final f = File(filePath);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {
        // Safe ignore
      }
    }
    await _refreshFoldersData();
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .show(l10n.isEn ? 'Removed from external songs' : '已从外部歌曲移除');
  }

  Future<void> _importExternalOnOhos() async {
    final l10n = ref.read(windChimeL10nProvider);
    WindChimeHaptics.tap();
    try {
      final paths = await WindChimePlatformBridge.instance.pickExternalSongs();
      if (paths.isEmpty) {
        ref.read(toastProvider.notifier).show(l10n.noSongsImported);
        return;
      }
      final count = await rust_lib.importExternalFiles(paths: paths);
      await _refreshFoldersData();
      ref.read(toastProvider.notifier).show(l10n.importedSongsCount(count));
    } catch (e) {
      ref.read(toastProvider.notifier).show(l10n.importFailed('$e'));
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
        _roots = const [];
        _manualPathController.clear();
      });
      ref.read(toastProvider.notifier).show(l10n.resetAppDoneToast);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await WindChimePlatformBridge.instance.exitApp();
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
      SettingsSubPage.uiAppearance => _buildUiAppearancePage(
        glass,
        l10n,
        bottomPad,
      ),
      SettingsSubPage.audioDiagnostics => _buildAudioDiagnosticsPage(
        glass,
        l10n,
        bottomPad,
      ),
      SettingsSubPage.folderManager => _buildFolderManagerPage(
        glass,
        l10n,
        bottomPad,
      ),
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
                          .openSettingsSubPage(
                            SettingsSubPage.audioDiagnostics,
                          );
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

          // D9 Multi-Folder Manager (with integrated Quick Scan & Full Rescan!)
          _settingsRow(
            glass: glass,
            icon: Icons.folder_copy_outlined,
            title: WindChimePlatformBridge.instance.isOhosHost
                ? (l10n.isEn ? 'Import Songs' : '导入歌曲')
                : l10n.folderManagerTitle,
            subtitle: WindChimePlatformBridge.instance.isOhosHost
                ? (l10n.isEn
                      ? 'Import songs with the system picker & scan library'
                      : '通过系统选择器导入歌曲并扫描曲库')
                : l10n.folderManagerSubtitle,
            onTap: () {
              unawaited(_refreshFoldersData());
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.folderManager);
            },
          ),
          const SizedBox(height: 10),

          // Bilingual Language Switch (`中文` | `English`) persisted in SQLite `app_kv`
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

          // Reset App (destructive confirm modal -> wipes caches, DB & preferences)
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
  // Page 3.1: UI Appearance Settings (Taskbar hidden automatically!)
  // -------------------------------------------------------------------------

  Widget _buildUiAppearancePage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final prefs = ref.watch(uiPrefsProvider);

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.uiAppearance),
      children: [
        _subPageHeader(l10n.uiAppearanceTitle, glass, l10n),
        const SizedBox(height: 14),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
            children: [
              // Button Press Highlight Toggle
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

              // Accent Color Row: displays current `#RRGGBB` hex + color circle swatch -> HSV Picker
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

              // Background Blur Intensity Row: neutral right-side `50px` value (NOT accent-highlighted)
              _settingsRow(
                glass: glass,
                icon: Icons.blur_on_rounded,
                title: l10n.blurIntensityTitle,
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

              // Haptic Feedback Toggle + Inline Liquid-Glass Strength Slider (`10% ~ 100%`)
              _buildHapticSettingsCard(glass, l10n, prefs),
            ],
          ),
        ),
      ],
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
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: WindChimeCapsuleLiquidPainter(
                                      ratio: (0.10 + fillRatio * 0.90).clamp(
                                        0.10,
                                        1.0,
                                      ),
                                      fillColor: glass.accentColor.withValues(
                                        alpha: 0.65,
                                      ),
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
                ref
                    .read(uiPrefsProvider.notifier)
                    .setBlurIntensityPreview(next);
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
                    Positioned.fill(
                      child: CustomPaint(
                        painter: WindChimeCapsuleLiquidPainter(
                          ratio: (blur / 50.0).clamp(0.0, 1.0),
                          fillColor: glass.accentColor.withValues(alpha: 0.65),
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
  // Page 3.3: Audio Output Interface (AAudio default / OpenSL ES)
  // -------------------------------------------------------------------------

  Widget _buildAudioDiagnosticsPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final activePref = ref.watch(
      uiPrefsProvider.select((s) => s.audioBackendPref),
    );
    final bool isOhos = WindChimePlatformBridge.instance.isOhosHost;
    final supportsAAudio = ref.watch(
      uiPrefsProvider.select((s) => s.supportsAAudio),
    );
    if (isOhos) {
      final diag = ref.watch(engineBootstrapProvider.select((s) => s.diagnostics));
      final outSr = diag?.actualOutputSampleRateHz;
      final srcSr = diag?.sourceSampleRateHz;
      final xruns = diag?.xrunCount ?? 0;
      return Column(
        key: const ValueKey<SettingsSubPage>(SettingsSubPage.audioDiagnostics),
        children: [
          _subPageHeader(l10n.audioDiagnosticsTitle, glass, l10n),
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
                              'OHAudio',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.isEn
                            ? 'Powered by the native HarmonyOS low-latency audio engine, automatically matching output sample rate to your music and device.'
                            : '由 HarmonyOS 原生低延迟音频引擎驱动，根据当前曲目与输出设备自动匹配采样率。',
                        style: TextStyle(
                          fontSize: 12.2,
                          height: 1.45,
                          color: glass.foregroundMutedColor,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        l10n.isEn
                            ? 'Source rate: ${srcSr ?? '-'} Hz\n'
                                  'Actual output: ${outSr ?? '-'} Hz\n'
                                  'Xruns: $xruns'
                            : '源采样率：${srcSr ?? '-'} Hz\n'
                                  '实际输出采样率：${outSr ?? '-'} Hz\n'
                                  '缓冲欠载（Xrun）：$xruns',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.6,
                          color: glass.foregroundColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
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
    final selected =
        (!supportsAAudio || activePref == AudioBackendPreferenceDto.openSlEs)
        ? AudioBackendPreferenceDto.openSlEs
        : AudioBackendPreferenceDto.aAudio;

    const options = <AudioBackendPreferenceDto>[
      AudioBackendPreferenceDto.aAudio,
      AudioBackendPreferenceDto.openSlEs,
    ];

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.audioDiagnostics),
      children: [
        _subPageHeader(l10n.audioDiagnosticsTitle, glass, l10n),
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
                          final String optionLabel = l10n.backendOptionLabel(
                            opt,
                          );
                          final String optionDesc = isDisabled
                              ? l10n.aAudioUnsupportedAndroid7Desc
                              : l10n.backendOptionDesc(opt);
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
                                            optionLabel,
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
                                            optionDesc,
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
            ],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Page 3.4: Multi-Folder Library Roots Manager & Integrated Scan (D9)
  // -------------------------------------------------------------------------

  Widget _buildOhosImportSongsPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    final sync = ref.watch(librarySyncProvider);
    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.folderManager),
      children: [
        _subPageHeader(l10n.isEn ? 'Import Songs' : '导入歌曲', glass, l10n),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
            children: [
              Text(
                l10n.isEn ? 'Download Songs' : 'Download歌曲',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundColor,
                ),
              ),
              const SizedBox(height: 8),
              WindChimeGlassContainer(
                borderRadius: BorderRadius.circular(24),
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.isEn
                          ? '$_downloadTrackCount songs found in Download'
                          : 'Download 中共 $_downloadTrackCount 首歌曲',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: glass.foregroundStrongColor,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _downloadRootPath.isNotEmpty
                          ? _downloadRootPath
                          : 'Download/com.nekofox.windchime',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.foregroundMutedColor,
                      ),
                    ),
                    if (_downloadUsingSandboxFallback) ...[
                      const SizedBox(height: 10),
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        width: double.infinity,
                        height: 40,
                        borderRadius: BorderRadius.circular(20),
                        isActive: true,
                        onTap: () =>
                            unawaited(_authorizePublicDownloadOnOhos()),
                        builder: (_, fg, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.folder_open_rounded, size: 17, color: fg),
                            const SizedBox(width: 6),
                            Text(
                              l10n.isEn
                                  ? 'Authorize Public Download Folder'
                                  : '授权公共 Download 目录',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: WindChimeTactileButton(
                            useGlassContainer: true,
                            height: 44,
                            borderRadius: BorderRadius.circular(22),
                            onTap: () =>
                                unawaited(_startScan(fullRescan: false)),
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
                                Text(
                                  l10n.quickScan,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: fg,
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
                            height: 44,
                            borderRadius: BorderRadius.circular(22),
                            onTap: () =>
                                unawaited(_startScan(fullRescan: true)),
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
                                  Icon(
                                    Icons.refresh_rounded,
                                    size: 18,
                                    color: fg,
                                  ),
                                const SizedBox(width: 6),
                                Text(
                                  l10n.fullRescan,
                                  style: TextStyle(
                                    fontSize: 13,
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
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Text(
                l10n.isEn
                    ? 'External Songs ($_externalTotalCount)'
                    : '外部歌曲 ($_externalTotalCount)',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundColor,
                ),
              ),
              const SizedBox(height: 8),
              WindChimeTactileButton(
                useGlassContainer: true,
                width: double.infinity,
                height: 44,
                borderRadius: BorderRadius.circular(22),
                onTap: () => unawaited(_importExternalOnOhos()),
                builder: (_, fg, _) => Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.library_music_outlined, size: 18, color: fg),
                    const SizedBox(width: 6),
                    Text(
                      l10n.importExternalSongs,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              if (_externalTracks.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Center(
                    child: Text(
                      l10n.isEn ? 'No external songs' : '暂无外部歌曲',
                      style: TextStyle(color: glass.foregroundMutedColor),
                    ),
                  ),
                )
              else
                for (final track in _externalTracks) ...[
                  WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(18),
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: glass.foregroundStrongColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                track.artistDisplay,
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
                        WindChimeTactileButton(
                          useGlassContainer: true,
                          width: 36,
                          height: 36,
                          minTouchSize: 40,
                          circularHitTest: true,
                          borderRadius: BorderRadius.circular(18),
                          onTap: () => unawaited(
                            _removeExternalTrackOnOhos(track, l10n),
                          ),
                          builder: (_, _, _) => WindChimeIcon(
                            WindChimeIconData.trash,
                            size: 17,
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

  Widget _buildFolderManagerPage(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    double bottomPad,
  ) {
    if (WindChimePlatformBridge.instance.isOhosHost) {
      return _buildOhosImportSongsPage(glass, l10n, bottomPad);
    }
    final sync = ref.watch(librarySyncProvider);

    return Column(
      key: const ValueKey<SettingsSubPage>(SettingsSubPage.folderManager),
      children: [
        _subPageHeader(l10n.folderManagerTitle, glass, l10n),
        const SizedBox(height: 12),
        Expanded(
          child: ListView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
            children: [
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

              // Pick Local Folder (Android SAF)
              if (WindChimePlatformBridge.instance.isAndroidHost) ...[
                WindChimeTactileButton(
                  useGlassContainer: true,
                  width: double.infinity,
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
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
                const SizedBox(height: 10),
              ],

              // Manual Folder Path Input (strictly validated in Rust for existence & readability!)
              WindChimeGlassContainer(
                height: 46,
                borderRadius: BorderRadius.circular(23),
                padding: const EdgeInsets.only(left: 16, right: 6),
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
                          hintText: l10n.manualPathHint,
                          hintStyle: TextStyle(
                            fontSize: 12,
                            color: glass.foregroundMutedColor,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    WindChimeTactileButton(
                      useGlassContainer: true,
                      height: 34,
                      minTouchSize: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      borderRadius: BorderRadius.circular(17),
                      onTap: () {
                        final p = _manualPathController.text.trim();
                        if (p.isEmpty) return;
                        final name =
                            p
                                .split(RegExp(r'[/\\]'))
                                .where((s) => s.isNotEmpty)
                                .lastOrNull ??
                            p;
                        unawaited(
                          _addFolder(p, name, LibraryRootKindDto.userFolder),
                        );
                      },
                      builder: (_, fg, _) => Text(
                        l10n.add,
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
              const SizedBox(height: 16),
              Text(
                l10n.configuredFoldersHeader(_roots.length),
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
                      l10n.noConfiguredFolders,
                      style: TextStyle(color: glass.foregroundMutedColor),
                    ),
                  ),
                )
              else
                for (final root in _roots) ...[
                  WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(20),
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                root.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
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
                        const SizedBox(width: 12),
                        // Sleek circular glass delete button using original trash SVG
                        WindChimeTactileButton(
                          useGlassContainer: true,
                          width: 36,
                          height: 36,
                          minTouchSize: 40,
                          circularHitTest: true,
                          borderRadius: BorderRadius.circular(18),
                          pressedScale: WindChimeMotion.scaleButtonPress,
                          semanticLabel: l10n.removeFolderSemantic,
                          onTap: () async {
                            await rust_lib.removeLibraryRoot(rootId: root.id);
                            await _refreshFoldersData();
                            ref
                                .read(toastProvider.notifier)
                                .show(
                                  l10n.folderRemovedToast(root.displayName),
                                );
                          },
                          builder: (_, _, _) => WindChimeIcon(
                            WindChimeIconData.trash,
                            size: 17,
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
        const SizedBox(height: 18),
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomPad),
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
          builder: (_, fg, _) =>
              WindChimeIcon(WindChimeIconData.chevronBack, size: 22, color: fg),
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
