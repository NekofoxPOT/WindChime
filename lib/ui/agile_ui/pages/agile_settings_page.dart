import 'dart:async';
import 'dart:math' as math;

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
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/src/rust/api/commands/app.dart' as rust_app;
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/settings.dart' as rust_set;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';

/// Page 2 (`设置` / Settings) for `agile_ui` (灵动), styled in the exact `angle_ui`
/// `#000000` + `#141414` floating pill/card visual language with bottom dock clearance.
class AgileSettingsPage extends ConsumerStatefulWidget {
  const AgileSettingsPage({super.key});

  @override
  ConsumerState<AgileSettingsPage> createState() => _AgileSettingsPageState();
}

class _AgileSettingsPageState extends ConsumerState<AgileSettingsPage>
    with AutomaticKeepAliveClientMixin {
  static const List<Color> _accentPresets = <Color>[
    kWindChimeSakuraPink,
    Color(0xFF90CAF9),
    Color(0xFFA5D6A7),
    Color(0xFFFFCC80),
    Color(0xFFCE93D8),
    Color(0xFFFFFFFF),
  ];

  List<LibraryRootStatsDto> _folderStats = const [];
  bool _loadingFolders = false;
  bool _backupBusy = false;

  @override
  bool get wantKeepAlive => true;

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

    ref.listen<SettingsSubPage>(
      shellNavigationProvider.select((s) => s.settingsSubPage),
      (_, next) {
        if (next == SettingsSubPage.folderManager) {
          unawaited(_loadFolders());
        }
      },
    );

    final Widget page = switch (subPage) {
      SettingsSubPage.audioDiagnostics => _buildAudioSub(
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
      _ => _buildRoot(prefs, l10n, topPad, bottomPad),
    };

    return ColoredBox(
      color: AgileUiColors.bg,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeIn,
        child: page,
      ),
    );
  }

  Widget _subHeader(String title, double topPad) {
    return Padding(
      padding: EdgeInsets.fromLTRB(10, topPad + 8, 16, 6),
      child: Row(
        children: [
          AgileIconButton(
            icon: Icons.chevron_left_rounded,
            iconSize: 28,
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.root);
            },
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              title,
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

  Widget _card({required Widget child}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AgileUiColors.dockBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AgileUiColors.line),
      ),
      child: child,
    );
  }

  Widget _navRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AgileUiColors.surface,
                borderRadius: BorderRadius.circular(11),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 20, color: AgileUiColors.text),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: AgileUiColors.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AgileUiColors.textSub,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: AgileUiColors.textSub,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRoot(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    return Column(
      key: const ValueKey<String>('agile_set_root'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(22, topPad + 8, 16, 10),
          child: Text(
            l10n.settingsTitle,
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              color: AgileUiColors.text,
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, bottomPad),
            children: [
              // Theme Mode Switcher Card
              _card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.switchThemeTitle,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        for (int i = 0; i < WindChimeUiMode.values.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Expanded(
                            child: GestureDetector(
                              key: ValueKey<String>(
                                'agile_theme_mode_${WindChimeUiMode.values[i].key}',
                              ),
                              onTap: () {
                                WindChimeHaptics.tap();
                                unawaited(
                                  ref
                                      .read(uiPrefsProvider.notifier)
                                      .setUiMode(WindChimeUiMode.values[i]),
                                );
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                height: 38,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: prefs.uiMode ==
                                          WindChimeUiMode.values[i]
                                      ? AgileUiColors.text
                                      : AgileUiColors.surface,
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  l10n.uiThemeModeLabel(
                                    WindChimeUiMode.values[i],
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: prefs.uiMode ==
                                            WindChimeUiMode.values[i]
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: prefs.uiMode ==
                                            WindChimeUiMode.values[i]
                                        ? const Color(0xFF000000)
                                        : AgileUiColors.textSub,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      l10n.accentColorTitle,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        for (final c in _accentPresets) ...[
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
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: c,
                                border: Border.all(
                                  color: prefs.accentColor.toARGB32() ==
                                          c.toARGB32()
                                      ? Colors.white
                                      : AgileUiColors.line,
                                  width: prefs.accentColor.toARGB32() ==
                                          c.toARGB32()
                                      ? 2.4
                                      : 1.0,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                      ],
                    ),
                  ],
                ),
              ),

              // Haptics Card
              _card(
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.hapticFeedbackTitle,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l10n.hapticFeedbackSubtitle(
                                  enabled: prefs.hapticEnabled,
                                  percent: (prefs.hapticStrength * 100).round(),
                                ),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AgileUiColors.textSub,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: prefs.hapticEnabled,
                          onChanged: (v) => unawaited(
                            ref
                                .read(uiPrefsProvider.notifier)
                                .setHapticEnabled(v),
                          ),
                        ),
                      ],
                    ),
                    if (prefs.hapticEnabled)
                      Slider(
                        value: prefs.hapticStrength,
                        min: WindChimeHaptics.minStrength,
                        max: WindChimeHaptics.maxStrength,
                        onChanged: (v) => ref
                            .read(uiPrefsProvider.notifier)
                            .setHapticStrengthPreview(v),
                        onChangeEnd: (v) => unawaited(
                          ref
                              .read(uiPrefsProvider.notifier)
                              .commitHapticStrength(v),
                        ),
                      ),
                  ],
                ),
              ),

              // Core Settings Navigation Card
              _card(
                child: Column(
                  children: [
                    _navRow(
                      icon: Icons.graphic_eq_rounded,
                      title: l10n.audioDiagnosticsTitle,
                      subtitle: l10n.backendOptionLabel(prefs.audioBackendPref),
                      onTap: () {
                        WindChimeHaptics.tap();
                        ref
                            .read(shellNavigationProvider.notifier)
                            .openSettingsSubPage(
                              SettingsSubPage.audioDiagnostics,
                            );
                      },
                    ),
                    const Divider(height: 8, color: AgileUiColors.line),
                    _navRow(
                      icon: Icons.translate_rounded,
                      title: l10n.languageTitle,
                      subtitle: prefs.language.nativeLabel,
                      onTap: () {
                        WindChimeHaptics.tap();
                        final next = prefs.language == WindChimeLanguage.zh
                            ? WindChimeLanguage.en
                            : WindChimeLanguage.zh;
                        unawaited(
                          ref.read(uiPrefsProvider.notifier).setLanguage(next),
                        );
                      },
                    ),
                    const Divider(height: 8, color: AgileUiColors.line),
                    _navRow(
                      icon: Icons.folder_copy_outlined,
                      title: l10n.folderManagerTitle,
                      subtitle: l10n.folderManagerSubtitle,
                      onTap: () {
                        WindChimeHaptics.tap();
                        ref
                            .read(shellNavigationProvider.notifier)
                            .openSettingsSubPage(SettingsSubPage.folderManager);
                      },
                    ),
                    const Divider(height: 8, color: AgileUiColors.line),
                    _navRow(
                      icon: Icons.tune_rounded,
                      title: l10n.softwareSettingsTitle,
                      subtitle: l10n.softwareSettingsSubtitle,
                      onTap: () {
                        WindChimeHaptics.tap();
                        ref
                            .read(shellNavigationProvider.notifier)
                            .openSettingsSubPage(
                              SettingsSubPage.softwareSettings,
                            );
                      },
                    ),
                    const Divider(height: 8, color: AgileUiColors.line),
                    _navRow(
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
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAudioSub(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final opts = prefs.audioOptions;
    void update(AudioAdvancedOptionsDto next) =>
        unawaited(ref.read(uiPrefsProvider.notifier).setAudioDspOptions(next));

    Widget pillChoice(String label, bool active, VoidCallback? onTap) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: active
                ? AgileUiColors.text
                : (onTap == null
                      ? AgileUiColors.surface.withValues(alpha: 0.04)
                      : AgileUiColors.surface),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active
                  ? const Color(0xFF000000)
                  : (onTap == null
                        ? AgileUiColors.textSub.withValues(alpha: 0.45)
                        : AgileUiColors.textSub),
            ),
          ),
        ),
      );
    }

    return Column(
      key: const ValueKey<String>('agile_set_audio'),
      children: [
        _subHeader(l10n.audioDiagnosticsTitle, topPad),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, bottomPad),
            children: [
              _card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.backendFallbackTitle,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        pillChoice(
                          l10n.backendOptionLabel(
                            AudioBackendPreferenceDto.aAudio,
                          ),
                          prefs.audioBackendPref ==
                              AudioBackendPreferenceDto.aAudio,
                          prefs.supportsAAudio
                              ? () => unawaited(
                                    ref
                                        .read(uiPrefsProvider.notifier)
                                        .setAudioBackendPreference(
                                          AudioBackendPreferenceDto.aAudio,
                                        ),
                                  )
                              : null,
                        ),
                        pillChoice(
                          l10n.backendOptionLabel(
                            AudioBackendPreferenceDto.openSlEs,
                          ),
                          prefs.audioBackendPref ==
                              AudioBackendPreferenceDto.openSlEs,
                          () => unawaited(
                            ref
                                .read(uiPrefsProvider.notifier)
                                .setAudioBackendPreference(
                                  AudioBackendPreferenceDto.openSlEs,
                                ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.backendFallbackHintForDevice(
                        supportsAAudio: prefs.supportsAAudio,
                      ),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AgileUiColors.textSub,
                      ),
                    ),
                  ],
                ),
              ),
              _card(
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.audioFadeTitle),
                      subtitle: Text(
                        l10n.audioFadeSubtitle,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AgileUiColors.textSub,
                        ),
                      ),
                      value: opts.fadeEnabled,
                      onChanged: (v) => update(
                        AudioAdvancedOptionsDto(
                          fadeEnabled: v,
                          fadeDurationMs: opts.fadeDurationMs,
                          gaplessEnabled: opts.gaplessEnabled,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: opts.srcMode,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.audioGaplessTitle),
                      subtitle: Text(
                        l10n.audioGaplessSubtitle,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AgileUiColors.textSub,
                        ),
                      ),
                      value: opts.gaplessEnabled,
                      onChanged: (v) => update(
                        AudioAdvancedOptionsDto(
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          gaplessEnabled: v,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: opts.srcMode,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.shuffleKeepCurrentFirstTitle),
                      subtitle: Text(
                        l10n.shuffleKeepCurrentFirstSubtitle,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AgileUiColors.textSub,
                        ),
                      ),
                      value: opts.shuffleKeepCurrentFirst,
                      onChanged: (v) => update(
                        AudioAdvancedOptionsDto(
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          gaplessEnabled: opts.gaplessEnabled,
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
              _card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.audioBufferTitle,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final p in AudioBufferPresetDto.values)
                          pillChoice(
                            l10n.audioBufferLabel(p),
                            opts.bufferPreset == p,
                            () => update(
                              AudioAdvancedOptionsDto(
                                fadeEnabled: opts.fadeEnabled,
                                fadeDurationMs: opts.fadeDurationMs,
                                gaplessEnabled: opts.gaplessEnabled,
                                bufferPreset: p,
                                customBufferMs: opts.customBufferMs,
                                srcMode: opts.srcMode,
                                shuffleKeepCurrentFirst:
                                    opts.shuffleKeepCurrentFirst,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (opts.bufferPreset == AudioBufferPresetDto.custom)
                      Slider(
                        value: opts.customBufferMs.toDouble().clamp(20, 500),
                        min: 20,
                        max: 500,
                        divisions: 48,
                        label: '${opts.customBufferMs}ms',
                        onChanged: (v) => update(
                          AudioAdvancedOptionsDto(
                            fadeEnabled: opts.fadeEnabled,
                            fadeDurationMs: opts.fadeDurationMs,
                            gaplessEnabled: opts.gaplessEnabled,
                            bufferPreset: opts.bufferPreset,
                            customBufferMs: v.round(),
                            srcMode: opts.srcMode,
                            shuffleKeepCurrentFirst:
                                opts.shuffleKeepCurrentFirst,
                          ),
                        ),
                      ),
                    const SizedBox(height: 14),
                    Text(
                      l10n.audioSrcTitle,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final src in AudioSrcModeDto.values)
                          pillChoice(
                            l10n.audioSrcLabel(src),
                            opts.srcMode == src,
                            () => update(
                              AudioAdvancedOptionsDto(
                                fadeEnabled: opts.fadeEnabled,
                                fadeDurationMs: opts.fadeDurationMs,
                                gaplessEnabled: opts.gaplessEnabled,
                                bufferPreset: opts.bufferPreset,
                                customBufferMs: opts.customBufferMs,
                                srcMode: src,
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

  Widget _buildFolderSub(
    UiPrefsState prefs,
    WindChimeL10n l10n,
    double topPad,
    double bottomPad,
  ) {
    final sync = ref.watch(librarySyncProvider);
    return Column(
      key: const ValueKey<String>('agile_set_folders'),
      children: [
        _subHeader(l10n.folderManagerTitle, topPad),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, bottomPad),
            children: [
              _card(
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.scanOnLaunchTitle),
                      subtitle: Text(
                        l10n.scanOnLaunchSubtitle,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AgileUiColors.textSub,
                        ),
                      ),
                      value: prefs.scanOnLaunch,
                      onChanged: (v) => unawaited(
                        ref.read(uiPrefsProvider.notifier).setScanOnLaunch(v),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: () => unawaited(_pickAndAddFolder(l10n)),
                            child: Container(
                              height: 44,
                              decoration: BoxDecoration(
                                color: AgileUiColors.text,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                l10n.pickLocalFolder,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF000000),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: sync.scanning
                              ? null
                              : () => unawaited(
                                    rust_lib.startScan(fullRescan: false),
                                  ),
                          child: Container(
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              color: AgileUiColors.surface,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              l10n.quickScan,
                              style: const TextStyle(
                                fontSize: 13.5,
                                color: AgileUiColors.text,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (_loadingFolders)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else if (_folderStats.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    l10n.noConfiguredFolders,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AgileUiColors.textSub),
                  ),
                )
              else
                for (final stat in _folderStats)
                  _card(
                    child: Row(
                      children: [
                        const Icon(
                          Icons.folder_outlined,
                          color: AgileUiColors.textSub,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                stat.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                stat.path,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AgileUiColors.textSub,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l10n.folderDetailMetrics(
                                  tracks: stat.trackCount,
                                  externalPlaylists: stat.externalPlaylistCount,
                                  sizeText: _formatBytes(
                                    stat.totalSizeBytes.toInt(),
                                  ),
                                ),
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AgileUiColors.textSub,
                                ),
                              ),
                            ],
                          ),
                        ),
                        AgileIconButton(
                          size: 34,
                          iconSize: 18,
                          color: AgileUiColors.textSub,
                          icon: Icons.delete_outline_rounded,
                          onTap: () async {
                            await rust_lib.removeLibraryRoot(rootId: stat.id);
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
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAdvancedSub(WindChimeL10n l10n, double topPad, double bottomPad) {
    return Column(
      key: const ValueKey<String>('agile_set_advanced'),
      children: [
        _subHeader(l10n.softwareSettingsTitle, topPad),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, bottomPad),
            children: [
              _card(
                child: Column(
                  children: [
                    _navRow(
                      icon: Icons.upload_file_outlined,
                      title: l10n.exportDataTitle,
                      subtitle: l10n.exportDataSubtitle,
                      onTap: () => unawaited(_exportBackup(l10n)),
                    ),
                    const Divider(height: 8, color: AgileUiColors.line),
                    _navRow(
                      icon: Icons.download_outlined,
                      title: l10n.importDataTitle,
                      subtitle: l10n.importDataSubtitle,
                      onTap: () => unawaited(_importBackup(l10n)),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                onTap: () => unawaited(_confirmReset(l10n)),
                child: Container(
                  height: 50,
                  decoration: BoxDecoration(
                    color: AgileUiColors.dangerBg,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    l10n.resetAppTitle,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AgileUiColors.dangerText,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAboutSub(WindChimeL10n l10n, double topPad, double bottomPad) {
    return Column(
      key: const ValueKey<String>('agile_set_about'),
      children: [
        _subHeader(l10n.aboutTitle, topPad),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(20, 12, 20, bottomPad),
            children: [
              Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/images/icon_round.png',
                    width: 76,
                    height: 76,
                    cacheWidth: 160,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                l10n.appName,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              const Text(
                WindChimeCopy.appVersion,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AgileUiColors.textSub),
              ),
              const SizedBox(height: 10),
              Text(
                l10n.aboutSlogan,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  color: AgileUiColors.textSub,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                WindChimeCopy.asciiCat,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  color: AgileUiColors.textSub,
                ),
              ),
              const SizedBox(height: 20),
              _card(
                child: Column(
                  children: [
                    _navRow(
                      icon: Icons.group_outlined,
                      title: l10n.communityLabel,
                      subtitle: l10n.communitySubtitle,
                      onTap: () async {
                        await Clipboard.setData(
                          const ClipboardData(text: WindChimeCopy.qqGroupNumber),
                        );
                        ref
                            .read(toastProvider.notifier)
                            .show(l10n.qqGroupCopiedToast);
                      },
                    ),
                    const Divider(height: 8, color: AgileUiColors.line),
                    _navRow(
                      icon: Icons.code_rounded,
                      title: l10n.projectRepoLabel,
                      subtitle: l10n.projectRepoSubtitle,
                      onTap: () async {
                        final ok = await WindChimePlatformBridge.instance
                            .openExternalUrl(WindChimeCopy.githubRepoUrl);
                        if (!ok) {
                          await Clipboard.setData(
                            const ClipboardData(
                              text: WindChimeCopy.githubRepoUrl,
                            ),
                          );
                          ref
                              .read(toastProvider.notifier)
                              .show(l10n.linkOpenFailedToast);
                        }
                      },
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
}
