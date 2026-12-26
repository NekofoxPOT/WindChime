import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/platform_bridge.dart';
import 'package:windchime/app/platform/windchime_haptics.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';

/// 4-Step Pure Native Liquid Glass Welcome Onboarding Flow:
///
/// 1. 欢迎 (Sakura WindChime icon + language toggle + staggered jelly entrance)
/// 2. 获取储存权限、选择路径（或稍后选择）
/// 3. 选择编码器 / 音频输出接口（AAudio 默认 / OpenSL ES）& 选择主题色（实时氛围预览）
/// 4. 欢迎使用（配置摘要 + 猫狐颜文字 + 开始使用）
class WindChimeOnboardingOverlay extends ConsumerStatefulWidget {
  const WindChimeOnboardingOverlay({super.key, required this.onFinished});

  final VoidCallback onFinished;

  @override
  ConsumerState<WindChimeOnboardingOverlay> createState() =>
      _WindChimeOnboardingOverlayState();
}

class _WindChimeOnboardingOverlayState
    extends ConsumerState<WindChimeOnboardingOverlay> {
  static const List<Color> _presetColors = <Color>[
    kWindChimeSakuraPink, // #F4C6CE 樱花粉 (Default)
    Color(0xFF66CCFF), // 天依蓝
    Color(0xFF7FD8BE), // 薄荷青
    Color(0xFFC0AEF6), // 淡紫罗兰
    Color(0xFFF6B08A), // 暖杏橘
    Color(0xFFF2849E), // 绯樱红
  ];

  int _step = 0;
  bool _storageGranted = false;
  bool _addedNewFolder = false;
  int _importedCount = 0;
  List<TrackSummaryDto> _externalTracks = const [];
  List<LibraryRootDto> _roots = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadInitialState());
    if (WindChimePlatformBridge.instance.isOhosHost) {
      unawaited(_loadExternalTracks());
    }
  }

  Future<void> _loadExternalTracks() async {
    try {
      final page = await rust_lib.queryTracks(
        filter: const TrackFilterDto.external_(),
        page: const PageRequestDto(offset: 0, limit: 50),
      );
      if (!mounted) return;
      setState(() => _externalTracks = page.items);
    } catch (_) {
      // Safe no-op in headless tests.
    }
  }

  Future<void> _loadInitialState() async {
    try {
      final perms = await WindChimePlatformBridge.instance.checkPermissions();
      List<LibraryRootDto> roots = const [];
      try {
        roots = await rust_lib.listLibraryRoots();
      } catch (_) {
        // Safe no-op in headless widget tests
      }
      if (!mounted) return;
      setState(() {
        _storageGranted = perms.audio && perms.allFiles;
        _roots = roots;
      });
    } catch (_) {
      // Safe no-op in tests
    }
  }

  Future<void> _requestStoragePermissions() async {
    WindChimeHaptics.tap();
    var perms = await WindChimePlatformBridge.instance.requestAudioPermissions();
    if (!perms.allFiles) {
      perms = await WindChimePlatformBridge.instance.requestAllFilesAccess();
    }
    if (!mounted) return;
    setState(() => _storageGranted = perms.audio && perms.allFiles);
  }

  Future<void> _pickFolder(WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    if (!_storageGranted) {
      await _requestStoragePermissions();
    }
    final picked = await WindChimePlatformBridge.instance.pickDirectory();
    if (picked == null || picked.isEmpty) return;
    final name =
        picked
            .split(RegExp(r'[/\\]'))
            .where((s) => s.isNotEmpty)
            .lastOrNull ??
        picked;
    try {
      await rust_lib.addLibraryRoot(
        path: picked,
        displayName: name,
        kind: LibraryRootKindDto.userFolder,
      );
      final updated = await rust_lib.listLibraryRoots();
      if (!mounted) return;
      setState(() {
        _roots = updated;
        _addedNewFolder = true;
      });
      ref.read(toastProvider.notifier).show(l10n.folderAddedToast(name));
    } catch (e) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.folderAddFailedToast(l10n.formatError(e)));
    }
  }

  Future<void> _scanDownload(WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    try {
      await rust_lib.startScan(fullRescan: false);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.scanStartedToast);
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.importFailed('$e'));
    }
  }

  Future<void> _importExternalSongs(WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    try {
      final paths = await WindChimePlatformBridge.instance.pickExternalSongs();
      if (!mounted) return;
      if (paths.isEmpty) {
        ref.read(toastProvider.notifier).show(l10n.noSongsImported);
        return;
      }
      final count = await rust_lib.importExternalFiles(paths: paths);
      if (!mounted) return;
      setState(() => _importedCount += count);
      ref.read(toastProvider.notifier).show(l10n.importedSongsCount(count));
      await _loadExternalTracks();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.importFailed('$e'));
    }
  }

  Future<void> _finishAndMaybeScan() async {
    WindChimeHaptics.impact();
    await ref.read(uiPrefsProvider.notifier).markOnboardingDone();
    widget.onFinished();
  }

  String _formatHex(Color c) {
    return '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(uiPrefsProvider);
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = prefs.accentColor;
    final media = MediaQuery.of(context);

    // Build a light pearl Liquid Glass theme synchronized live with the user's chosen accent color
    final welcomeGlass = WindChimeGlassTheme.fromState(
      accentColor: accent,
      isLightCover: true,
      blurIntensity: 48.0,
      buttonHighlightEnabled: true,
    );

    return Positioned.fill(
      child: Theme(
        data: buildWindChimeThemeData(welcomeGlass),
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.dark.copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          ),
          child: Material(
            color: const Color(0xFFF6F4F7),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Ambient live-tinted Sakura / accent liquid-glass background aura
                AnimatedContainer(
                  duration: WindChimeMotion.standard,
                  curve: Curves.ease,
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(-0.55, -0.65),
                      radius: 1.35,
                      colors: [
                        accent.withValues(alpha: 0.42),
                        const Color(0xFFF5F3F7),
                        accent.withValues(alpha: 0.22),
                      ],
                      stops: const [0.0, 0.55, 1.0],
                    ),
                  ),
                ),
                Positioned(
                  right: -80,
                  bottom: -60,
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: WindChimeMotion.standard,
                      width: 280,
                      height: 280,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            accent.withValues(alpha: 0.36),
                            accent.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // Main foreground layout
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    24,
                    media.padding.top + 16,
                    24,
                    media.padding.bottom + 24,
                  ),
                  child: Column(
                    children: [
                      // Top Bar: 4-step morphing indicator + bilingual language pill
                      Row(
                        children: [
                          Row(
                            children: List.generate(4, (i) {
                              final active = i == _step;
                              final passed = i < _step;
                              return AnimatedContainer(
                                duration: WindChimeMotion.medium,
                                curve: WindChimeMotion.jelly,
                                margin: const EdgeInsets.only(right: 6),
                                width: active ? 26 : 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(4),
                                  color: active
                                      ? accent
                                      : (passed
                                            ? accent.withValues(alpha: 0.55)
                                            : Colors.black.withValues(
                                                alpha: 0.14,
                                              )),
                                ),
                              );
                            }),
                          ),
                          const Spacer(),
                          WindChimeGlassContainer(
                            height: 32,
                            borderRadius: BorderRadius.circular(16),
                            padding: const EdgeInsets.all(2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _langChip(
                                  label: '中文',
                                  selected:
                                      prefs.language == WindChimeLanguage.zh,
                                  accent: accent,
                                  glass: welcomeGlass,
                                  onTap: () => unawaited(
                                    ref
                                        .read(uiPrefsProvider.notifier)
                                        .setLanguage(WindChimeLanguage.zh),
                                  ),
                                ),
                                _langChip(
                                  label: 'EN',
                                  selected:
                                      prefs.language == WindChimeLanguage.en,
                                  accent: accent,
                                  glass: welcomeGlass,
                                  onTap: () => unawaited(
                                    ref
                                        .read(uiPrefsProvider.notifier)
                                        .setLanguage(WindChimeLanguage.en),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),

                      // 4-Step Animated Stage
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 360),
                          switchInCurve: WindChimeMotion.jelly,
                          switchOutCurve: Curves.easeInCubic,
                          transitionBuilder: (child, animation) {
                            final offset = Tween<Offset>(
                              begin: const Offset(0, 0.06),
                              end: Offset.zero,
                            ).animate(animation);
                            return FadeTransition(
                              opacity: animation,
                              child: SlideTransition(
                                position: offset,
                                child: child,
                              ),
                            );
                          },
                          child: switch (_step) {
                            0 => _buildStep1Welcome(welcomeGlass, l10n, accent),
                            1 => _buildStep2PermissionsAndFolders(
                              welcomeGlass,
                              l10n,
                              accent,
                            ),
                            2 => _buildStep3AudioAndTheme(
                              welcomeGlass,
                              l10n,
                              prefs,
                              accent,
                            ),
                            _ => _buildStep4Ready(welcomeGlass, l10n, accent),
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _langChip({
    required String label,
    required bool selected,
    required Color accent,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        WindChimeHaptics.tap();
        onTap();
      },
      child: AnimatedContainer(
        duration: WindChimeMotion.fast,
        curve: Curves.ease,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: selected ? accent.withValues(alpha: 0.28) : Colors.transparent,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: selected
                ? glass.foregroundStrongColor
                : glass.foregroundMutedColor,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Step 1: 欢迎 (Welcome)
  // ---------------------------------------------------------------------------

  Widget _buildStep1Welcome(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    Color accent,
  ) {
    return Column(
      key: const ValueKey<int>(0),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Spacer(flex: 2),
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(32),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: 0.28),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(32),
            child: Image.asset(
              'assets/images/icon_round.png',
              width: 132,
              height: 132,
              fit: BoxFit.cover,
            ),
          ),
        ),
        const SizedBox(height: 28),
        Text(
          l10n.appName,
          style: TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.0,
            color: glass.foregroundStrongColor,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          l10n.onboardingTagline,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            color: glass.foregroundMutedColor,
          ),
        ),
        const Spacer(flex: 3),
        _primaryPillButton(
          label: l10n.onboardingWelcomeBtn,
          accent: accent,
          glass: glass,
          width: 184,
          height: 54,
          onTap: () {
            WindChimeHaptics.tap();
            setState(() => _step = 1);
          },
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Step 2: 获取储存权限、选择路径（或稍后选择）
  // ---------------------------------------------------------------------------

  Widget _buildStep2PermissionsAndFolders(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    Color accent,
  ) {
    if (WindChimePlatformBridge.instance.isOhosHost) {
      return _buildOhosStep2Import(glass, l10n, accent);
    }
    return Column(
      key: const ValueKey<int>(1),
      children: [
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              children: [
                const SizedBox(height: 12),
                WindChimeGlassContainer(
                  width: 68,
                  height: 68,
                  borderRadius: BorderRadius.circular(24),
                  alignment: Alignment.center,
                  child: WindChimeIcon(
                    WindChimeIconData.folder,
                    size: 32,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  l10n.onboardingStepPermTitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.onboardingStepPermSubtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: glass.foregroundMutedColor,
                  ),
                ),
                const SizedBox(height: 22),

                // Storage Permission Card
                WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Icon(
                        _storageGranted
                            ? Icons.verified_rounded
                            : Icons.folder_open_rounded,
                        size: 24,
                        color: _storageGranted
                            ? accent
                            : glass.foregroundColor,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          _storageGranted
                              ? l10n.onboardingPermGranted
                              : l10n.onboardingPermNeeded,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (!_storageGranted)
                        WindChimeTactileButton(
                          useGlassContainer: true,
                          height: 36,
                          minTouchSize: 36,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          borderRadius: BorderRadius.circular(18),
                          isActive: true,
                          onTap: () => unawaited(_requestStoragePermissions()),
                          builder: (_, fg, _) => Text(
                            l10n.onboardingGrantPermBtn,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: fg,
                            ),
                          ),
                        )
                      else
                        Icon(
                          Icons.check_circle_rounded,
                          size: 22,
                          color: accent,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // Folder Picker Card
                WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        width: double.infinity,
                        height: 46,
                        borderRadius: BorderRadius.circular(20),
                        onTap: () => unawaited(_pickFolder(l10n)),
                        builder: (_, fg, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.create_new_folder_rounded,
                              size: 19,
                              color: fg,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.onboardingAddFolderBtn,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_roots.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        for (final r in _roots.take(3))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.folder_rounded,
                                  size: 15,
                                  color: accent,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    r.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: glass.foregroundColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            _secondaryPillButton(
              label: l10n.onboardingPrevStep,
              glass: glass,
              onTap: () {
                WindChimeHaptics.tap();
                setState(() => _step = 0);
              },
            ),
            const Spacer(),
            if (!_addedNewFolder && _roots.isEmpty)
              _secondaryPillButton(
                label: l10n.onboardingChooseLater,
                glass: glass,
                onTap: () {
                  WindChimeHaptics.tap();
                  setState(() => _step = 2);
                },
              )
            else
              _primaryPillButton(
                label: l10n.onboardingNextStep,
                accent: accent,
                glass: glass,
                width: 148,
                height: 48,
                onTap: () {
                  WindChimeHaptics.tap();
                  setState(() => _step = 2);
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildOhosStep2Import(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    Color accent,
  ) {
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              children: [
                const SizedBox(height: 12),
                WindChimeGlassContainer(
                  width: 68,
                  height: 68,
                  borderRadius: BorderRadius.circular(24),
                  alignment: Alignment.center,
                  child: WindChimeIcon(
                    WindChimeIconData.folder,
                    size: 32,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  l10n.onboardingStepImportTitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.onboardingStepImportSubtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: glass.foregroundMutedColor,
                  ),
                ),
                const SizedBox(height: 22),
                WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        width: double.infinity,
                        height: 48,
                        borderRadius: BorderRadius.circular(20),
                        isActive: true,
                        onTap: () => unawaited(_scanDownload(l10n)),
                        builder: (_, fg, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.folder_open_rounded,
                              size: 19,
                              color: fg,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.scanDownloadFolder,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: fg,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      WindChimeTactileButton(
                        useGlassContainer: true,
                        width: double.infinity,
                        height: 44,
                        borderRadius: BorderRadius.circular(18),
                        onTap: () => unawaited(_importExternalSongs(l10n)),
                        builder: (_, fg, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.library_music_outlined,
                              size: 18,
                              color: fg,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.importExternalSongs,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: fg,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _importedCount > 0
                            ? l10n.importedSongsCount(_importedCount)
                            : l10n.onboardingImportHint,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: glass.foregroundMutedColor,
                        ),
                      ),
                      if (_externalTracks.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            l10n.importExternalSongs,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundColor,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final track in _externalTracks.take(6))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: WindChimeGlassContainer(
                              borderRadius: BorderRadius.circular(16),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      track.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: glass.foregroundStrongColor,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      track.artistDisplay,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: glass.foregroundMutedColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            _secondaryPillButton(
              label: l10n.onboardingPrevStep,
              glass: glass,
              onTap: () {
                WindChimeHaptics.tap();
                setState(() => _step = 0);
              },
            ),
            const Spacer(),
            if (_roots.isEmpty)
              _secondaryPillButton(
                label: l10n.onboardingChooseLater,
                glass: glass,
                onTap: () {
                  WindChimeHaptics.tap();
                  setState(() => _step = 2);
                },
              )
            else
              _primaryPillButton(
                label: l10n.onboardingNextStep,
                accent: accent,
                glass: glass,
                width: 148,
                height: 48,
                onTap: () {
                  WindChimeHaptics.tap();
                  setState(() => _step = 2);
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildStep3AudioAndTheme(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    UiPrefsState prefs,
    Color accent,
  ) {
    final supportsAAudio = prefs.supportsAAudio;
    final selectedBackend =
        (!supportsAAudio ||
            prefs.audioBackendPref == AudioBackendPreferenceDto.openSlEs)
        ? AudioBackendPreferenceDto.openSlEs
        : AudioBackendPreferenceDto.aAudio;
    final hsv = HSVColor.fromColor(accent);

    return Column(
      key: const ValueKey<int>(2),
      children: [
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 6),
                Text(
                  l10n.onboardingStepAudioThemeTitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.onboardingStepAudioThemeSubtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.8,
                    height: 1.45,
                    color: glass.foregroundMutedColor,
                  ),
                ),
                const SizedBox(height: 18),

                // Section A: Audio Output Interface (Android only; OHOS uses sole native OHAudio per D3/D-5)
                if (!WindChimePlatformBridge.instance.isOhosHost) ...[
                  WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(22),
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.onboardingEncoderSection,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _backendCard(
                                opt: AudioBackendPreferenceDto.aAudio,
                                selected:
                                    supportsAAudio &&
                                    selectedBackend ==
                                        AudioBackendPreferenceDto.aAudio,
                                disabled: !supportsAAudio,
                                icon: WindChimeIconData.windChimeBell,
                                glass: glass,
                                l10n: l10n,
                                accent: accent,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _backendCard(
                                opt: AudioBackendPreferenceDto.openSlEs,
                                selected:
                                    selectedBackend ==
                                    AudioBackendPreferenceDto.openSlEs,
                                icon: WindChimeIconData.audioWave,
                                glass: glass,
                                l10n: l10n,
                                accent: accent,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],

                // Section B: Theme Accent Color Swatches + Live Hue Bar
                WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            l10n.onboardingThemeSection,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: glass.foregroundStrongColor,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: accent.withValues(alpha: 0.24),
                            ),
                            child: Text(
                              _formatHex(accent),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: glass.foregroundStrongColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          for (final swatch in _presetColors)
                            _colorSwatchCircle(
                              color: swatch,
                              selected: swatch.toARGB32() == accent.toARGB32(),
                              onTap: () {
                                WindChimeHaptics.tap();
                                unawaited(
                                  ref
                                      .read(uiPrefsProvider.notifier)
                                      .setAccentColor(swatch),
                                );
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l10n.onboardingCustomHue,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: glass.foregroundMutedColor,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _HueSliderBar(
                        hue: hsv.hue,
                        onHueChanged: (nextHue) {
                          final sat = hsv.saturation < 0.18
                              ? 0.30
                              : hsv.saturation.clamp(0.22, 0.72);
                          final val = hsv.value.clamp(0.86, 0.98);
                          final nextColor = HSVColor.fromAHSV(
                            1.0,
                            nextHue,
                            sat,
                            val,
                          ).toColor();
                          unawaited(
                            ref
                                .read(uiPrefsProvider.notifier)
                                .setAccentColor(nextColor),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            _secondaryPillButton(
              label: l10n.onboardingPrevStep,
              glass: glass,
              onTap: () {
                WindChimeHaptics.tap();
                setState(() => _step = 1);
              },
            ),
            const Spacer(),
            _primaryPillButton(
              label: l10n.onboardingNextStep,
              accent: accent,
              glass: glass,
              width: 148,
              height: 48,
              onTap: () {
                WindChimeHaptics.tap();
                setState(() => _step = 3);
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _backendCard({
    required AudioBackendPreferenceDto opt,
    required bool selected,
    bool disabled = false,
    required WindChimeIconData icon,
    required WindChimeGlassTheme glass,
    required WindChimeL10n l10n,
    required Color accent,
  }) {
    final bool isOhos = WindChimePlatformBridge.instance.isOhosHost;
    final bool ohosNative = isOhos && opt == AudioBackendPreferenceDto.aAudio;
    final String label = ohosNative ? 'OHAudio' : l10n.backendOptionLabel(opt);
    final String desc = ohosNative
        ? (l10n.isEn
              ? 'HarmonyOS native low-latency output'
              : 'HarmonyOS 原生低延迟音频输出')
        : (disabled
              ? l10n.aAudioUnsupportedAndroid7Desc
              : l10n.backendOptionDesc(opt));
    final effectiveSelected = !disabled && selected;
    return Semantics(
      enabled: !disabled,
      child: Opacity(
        opacity: disabled ? 0.42 : 1.0,
        child: WindChimeTactileButton(
          useGlassContainer: true,
          height: 108,
          borderRadius: BorderRadius.circular(18),
          padding: const EdgeInsets.all(12),
          pressedScale: WindChimeMotion.scaleContainerPress,
          isActive: effectiveSelected,
          onTap: disabled
              ? null
              : () {
                  WindChimeHaptics.tap();
                  unawaited(
                    ref
                        .read(uiPrefsProvider.notifier)
                        .setAudioBackendPreference(opt),
                  );
                },
          builder: (_, _, _) => Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              WindChimeIcon(
                icon,
                size: 26,
                color: disabled
                    ? glass.foregroundMutedColor
                    : (effectiveSelected ? accent : glass.foregroundColor),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: disabled
                      ? glass.foregroundMutedColor
                      : (effectiveSelected
                            ? accent
                            : glass.foregroundStrongColor),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                desc,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.25,
                  color: glass.foregroundMutedColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _colorSwatchCircle({
    required Color color,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedScale(
        scale: selected ? 1.14 : 1.0,
        duration: WindChimeMotion.medium,
        curve: WindChimeMotion.jelly,
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.65),
              width: selected ? 3.0 : 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: selected ? 0.50 : 0.25),
                blurRadius: selected ? 12 : 6,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: selected
              ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
              : null,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Step 4: 欢迎使用 (Ready)
  // ---------------------------------------------------------------------------

  Widget _buildStep4Ready(
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
    Color accent,
  ) {
    return Column(
      key: const ValueKey<int>(3),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Spacer(flex: 2),
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(32),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: 0.28),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(32),
            child: Image.asset(
              'assets/images/icon_round.png',
              width: 128,
              height: 128,
              fit: BoxFit.cover,
            ),
          ),
        ),
        const SizedBox(height: 28),
        Text(
          l10n.onboardingReadyTitle,
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w700,
            color: glass.foregroundStrongColor,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          l10n.onboardingReadySubtitle,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13.5, color: glass.foregroundMutedColor),
        ),
        const Spacer(flex: 3),

        Row(
          children: [
            _secondaryPillButton(
              label: l10n.onboardingPrevStep,
              glass: glass,
              onTap: () {
                WindChimeHaptics.tap();
                setState(() => _step = 2);
              },
            ),
            const Spacer(),
            _primaryPillButton(
              label: l10n.onboardingStartBtn,
              accent: accent,
              glass: glass,
              width: 176,
              height: 52,
              onTap: () => unawaited(_finishAndMaybeScan()),
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _primaryPillButton({
    required String label,
    required Color accent,
    required WindChimeGlassTheme glass,
    required double width,
    required double height,
    required VoidCallback onTap,
  }) {
    final useDarkText = accent.computeLuminance() > 0.58;
    return WindChimeTactileButton(
      width: width,
      height: height,
      borderRadius: BorderRadius.circular(height / 2),
      pressedScale: WindChimeMotion.scaleButtonPress,
      onTap: onTap,
      builder: (_, _, _) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(height / 2),
          color: accent,
          boxShadow: [
            BoxShadow(
              color: accent.withValues(alpha: 0.42),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            color: useDarkText ? const Color(0xFF2B2226) : Colors.white,
          ),
        ),
      ),
    );
  }

  Widget _secondaryPillButton({
    required String label,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
  }) {
    return WindChimeTactileButton(
      useGlassContainer: true,
      height: 46,
      minTouchSize: 46,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      borderRadius: BorderRadius.circular(23),
      pressedScale: WindChimeMotion.scaleButtonPress,
      onTap: onTap,
      builder: (_, fg, _) => Text(
        label,
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}

/// Interactive liquid-glass rainbow hue slider for Step 3 live theme color tuning.
class _HueSliderBar extends StatelessWidget {
  const _HueSliderBar({required this.hue, required this.onHueChanged});

  final double hue;
  final ValueChanged<double> onHueChanged;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.clamp(1.0, double.infinity);
        void handleDx(double dx) {
          final nextHue = ((dx / w).clamp(0.0, 1.0)) * 360.0;
          onHueChanged(nextHue);
        }

        final knobX = ((hue / 360.0).clamp(0.0, 1.0)) * (w - 22.0);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => handleDx(d.localPosition.dx),
          onHorizontalDragUpdate: (d) => handleDx(d.localPosition.dx),
          child: SizedBox(
            height: 28,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: 14,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(7),
                    gradient: const LinearGradient(
                      colors: [
                        Color(0xFFF4A8B8),
                        Color(0xFFF6D08A),
                        Color(0xFF9EE6B5),
                        Color(0xFF8CD6FA),
                        Color(0xFFC2AEF7),
                        Color(0xFFF4A8B8),
                      ],
                    ),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.7),
                      width: 1,
                    ),
                  ),
                ),
                Positioned(
                  left: knobX,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.18),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
