import 'dart:async';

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
import 'package:windchime/core/ui_host/theme_transition_controller.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/src/rust/api/commands/app.dart' as rust_app;
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/settings.dart' as rust_set;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';

/// Tab 3 (`设置` / Settings) for `native_ui` (简约):
///
/// - Native Android Material 3 pure-black Settings list with simple horizontal fade/slide
///   sub-pages driven by `shellNavigationProvider.settingsSubPage`.
/// - Includes instant 1-tap theme switching (`液态 / 简约 / 灵动 / 个性化`), accent swatches,
///   haptics, language, audio engine options, folder management, `.nwce` backup & About.
class NativeSettingsPage extends ConsumerStatefulWidget {
  const NativeSettingsPage({super.key});

  @override
  ConsumerState<NativeSettingsPage> createState() => _NativeSettingsPageState();
}

class _NativeSettingsPageState extends ConsumerState<NativeSettingsPage>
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
  WindChimeUiMode? _pendingThemeMode;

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
    final name = clean.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? clean;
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
      ref.read(toastProvider.notifier).show(l10n.folderAddFailedToast(l10n.formatError(e)));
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

  Future<void> _confirmResetApp(WindChimeL10n l10n) async {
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
              backgroundColor: NativeUiColors.danger,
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

    ref.listen<SettingsSubPage>(
      shellNavigationProvider.select((s) => s.settingsSubPage),
      (_, next) {
        if (next == SettingsSubPage.folderManager) {
          unawaited(_loadFolders());
        }
      },
    );

    final Widget activeView = switch (subPage) {
      SettingsSubPage.audioDiagnostics => _buildAudioSubPage(
        key: const ValueKey<String>('native_set_audio'),
        prefs: prefs,
        l10n: l10n,
      ),
      SettingsSubPage.folderManager => _buildFolderSubPage(
        key: const ValueKey<String>('native_set_folders'),
        prefs: prefs,
        l10n: l10n,
      ),
      SettingsSubPage.softwareSettings => _buildAdvancedSubPage(
        key: const ValueKey<String>('native_set_advanced'),
        l10n: l10n,
      ),
      SettingsSubPage.about => _buildAboutSubPage(
        key: const ValueKey<String>('native_set_about'),
        l10n: l10n,
      ),
      _ => _buildRootPage(
        key: const ValueKey<String>('native_set_root'),
        prefs: prefs,
        l10n: l10n,
      ),
    };

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0.04, 0),
            end: Offset.zero,
          ).animate(anim),
          child: child,
        ),
      ),
      child: activeView,
    );
  }

  Widget _buildRootPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: AppBar(
        title: Text(l10n.settingsTitle),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 0.8, color: NativeUiColors.divider),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _sectionTitle(l10n.switchThemeTitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final mode in WindChimeUiMode.values)
                          ChoiceChip(
                            key: ValueKey<String>(
                              'native_theme_mode_${mode.key}',
                            ),
                            label: Text(l10n.uiThemeModeLabel(mode)),
                            selected:
                                (_pendingThemeMode ?? prefs.uiMode) == mode,
                            onSelected: (_) {
                              WindChimeHaptics.tap();
                              setState(() => _pendingThemeMode = mode);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      key: const ValueKey<String>('native_confirm_theme_btn'),
                      onPressed:
                          (_pendingThemeMode ?? prefs.uiMode) != prefs.uiMode
                          ? () {
                              WindChimeHaptics.impact();
                              ref
                                  .read(themeTransitionProvider.notifier)
                                  .requestSwitch(
                                    _pendingThemeMode ?? prefs.uiMode,
                                  );
                            }
                          : null,
                      child: Text(
                        (_pendingThemeMode ?? prefs.uiMode) != prefs.uiMode
                            ? l10n.confirmSwitchThemeBtn
                            : l10n.themeAlreadyActiveBtn,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          _sectionTitle(l10n.accentColorTitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                for (final color in _accentPresets) ...[
                  GestureDetector(
                    onTap: () {
                      WindChimeHaptics.tap();
                      unawaited(
                        ref.read(uiPrefsProvider.notifier).setAccentColor(color),
                      );
                    },
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: prefs.accentColor.toARGB32() == color.toARGB32()
                              ? Colors.white
                              : NativeUiColors.divider,
                          width: prefs.accentColor.toARGB32() == color.toARGB32()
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
          ),

          SwitchListTile(
            title: Text(l10n.hapticFeedbackTitle),
            subtitle: Text(
              l10n.hapticFeedbackSubtitle(
                enabled: prefs.hapticEnabled,
                percent: (prefs.hapticStrength * 100).round(),
              ),
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            value: prefs.hapticEnabled,
            onChanged: (v) => unawaited(
              ref.read(uiPrefsProvider.notifier).setHapticEnabled(v),
            ),
          ),
          if (prefs.hapticEnabled)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Slider(
                value: prefs.hapticStrength,
                min: WindChimeHaptics.minStrength,
                max: WindChimeHaptics.maxStrength,
                onChanged: (v) => ref
                    .read(uiPrefsProvider.notifier)
                    .setHapticStrengthPreview(v),
                onChangeEnd: (v) => unawaited(
                  ref.read(uiPrefsProvider.notifier).commitHapticStrength(v),
                ),
              ),
            ),

          const Divider(height: 16, color: NativeUiColors.divider),

          ListTile(
            leading: const Icon(Icons.graphic_eq_rounded),
            title: Text(l10n.audioDiagnosticsTitle),
            subtitle: Text(
              l10n.backendOptionLabel(prefs.audioBackendPref),
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.audioDiagnostics);
            },
          ),
          ListTile(
            leading: const Icon(Icons.translate_rounded),
            title: Text(l10n.languageTitle),
            subtitle: Text(
              prefs.language.nativeLabel,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            onTap: () {
              WindChimeHaptics.tap();
              final next = prefs.language == WindChimeLanguage.zh
                  ? WindChimeLanguage.en
                  : WindChimeLanguage.zh;
              unawaited(ref.read(uiPrefsProvider.notifier).setLanguage(next));
            },
          ),
          ListTile(
            leading: const Icon(Icons.folder_copy_outlined),
            title: Text(l10n.folderManagerTitle),
            subtitle: Text(
              l10n.folderManagerSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.folderManager);
            },
          ),
          ListTile(
            leading: const Icon(Icons.tune_rounded),
            title: Text(l10n.softwareSettingsTitle),
            subtitle: Text(
              l10n.softwareSettingsSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.softwareSettings);
            },
          ),
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: Text(l10n.aboutTitle),
            subtitle: const Text(
              WindChimeCopy.appVersion,
              style: TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {
              WindChimeHaptics.tap();
              ref
                  .read(shellNavigationProvider.notifier)
                  .openSettingsSubPage(SettingsSubPage.about);
            },
          ),
        ],
      ),
    );
  }

  Widget _buildAudioSubPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    final opts = prefs.audioOptions;
    void updateAudio(AudioAdvancedOptionsDto next) {
      unawaited(ref.read(uiPrefsProvider.notifier).setAudioDspOptions(next));
    }

    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => ref
              .read(shellNavigationProvider.notifier)
              .openSettingsSubPage(SettingsSubPage.root),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: Text(l10n.audioDiagnosticsTitle),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 0.8, color: NativeUiColors.divider),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _sectionTitle(l10n.backendFallbackTitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: Text(l10n.backendOptionLabel(AudioBackendPreferenceDto.aAudio)),
                  selected: prefs.audioBackendPref == AudioBackendPreferenceDto.aAudio,
                  onSelected: prefs.supportsAAudio
                      ? (_) {
                          WindChimeHaptics.tap();
                          unawaited(
                            ref
                                .read(uiPrefsProvider.notifier)
                                .setAudioBackendPreference(
                                  AudioBackendPreferenceDto.aAudio,
                                ),
                          );
                        }
                      : null,
                ),
                ChoiceChip(
                  label: Text(l10n.backendOptionLabel(AudioBackendPreferenceDto.openSlEs)),
                  selected: prefs.audioBackendPref == AudioBackendPreferenceDto.openSlEs,
                  onSelected: (_) {
                    WindChimeHaptics.tap();
                    unawaited(
                      ref
                          .read(uiPrefsProvider.notifier)
                          .setAudioBackendPreference(
                            AudioBackendPreferenceDto.openSlEs,
                          ),
                    );
                  },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              l10n.backendFallbackHintForDevice(
                supportsAAudio: prefs.supportsAAudio,
              ),
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textMuted,
              ),
            ),
          ),
          SwitchListTile(
            title: Text(l10n.audioFadeTitle),
            subtitle: Text(
              l10n.audioFadeSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            value: opts.fadeEnabled,
            onChanged: (v) => updateAudio(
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
            title: Text(l10n.audioGaplessTitle),
            subtitle: Text(
              l10n.audioGaplessSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            value: opts.gaplessEnabled,
            onChanged: (v) => updateAudio(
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
            title: Text(l10n.shuffleKeepCurrentFirstTitle),
            subtitle: Text(
              l10n.shuffleKeepCurrentFirstSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            value: opts.shuffleKeepCurrentFirst,
            onChanged: (v) => updateAudio(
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
          _sectionTitle(l10n.audioBufferTitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in AudioBufferPresetDto.values)
                  ChoiceChip(
                    label: Text(l10n.audioBufferLabel(preset)),
                    selected: opts.bufferPreset == preset,
                    onSelected: (_) {
                      WindChimeHaptics.tap();
                      updateAudio(
                        AudioAdvancedOptionsDto(
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          gaplessEnabled: opts.gaplessEnabled,
                          bufferPreset: preset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: opts.srcMode,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
          if (opts.bufferPreset == AudioBufferPresetDto.custom)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: opts.customBufferMs.toDouble().clamp(20.0, 500.0),
                      min: 20,
                      max: 500,
                      divisions: 48,
                      onChanged: (v) => updateAudio(
                        AudioAdvancedOptionsDto(
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          gaplessEnabled: opts.gaplessEnabled,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: v.round(),
                          srcMode: opts.srcMode,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      ),
                    ),
                  ),
                  Text(
                    '${opts.customBufferMs}ms',
                    style: const TextStyle(
                      fontSize: 12,
                      color: NativeUiColors.textSecondary,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          _sectionTitle(l10n.audioSrcTitle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final src in AudioSrcModeDto.values)
                  ChoiceChip(
                    label: Text(l10n.audioSrcLabel(src)),
                    selected: opts.srcMode == src,
                    onSelected: (_) {
                      WindChimeHaptics.tap();
                      updateAudio(
                        AudioAdvancedOptionsDto(
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          gaplessEnabled: opts.gaplessEnabled,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: src,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFolderSubPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    final sync = ref.watch(librarySyncProvider);
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => ref
              .read(shellNavigationProvider.notifier)
              .openSettingsSubPage(SettingsSubPage.root),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: Text(l10n.folderManagerTitle),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 0.8, color: NativeUiColors.divider),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          SwitchListTile(
            title: Text(l10n.scanOnLaunchTitle),
            subtitle: Text(
              l10n.scanOnLaunchSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            value: prefs.scanOnLaunch,
            onChanged: (v) =>
                unawaited(ref.read(uiPrefsProvider.notifier).setScanOnLaunch(v)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => unawaited(_pickAndAddFolder(l10n)),
                    icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                    label: Text(l10n.pickLocalFolder),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: sync.scanning
                      ? null
                      : () => unawaited(rust_lib.startScan(fullRescan: false)),
                  child: Text(l10n.quickScan),
                ),
              ],
            ),
          ),
          _sectionTitle(l10n.configuredFoldersHeader(_folderStats.length)),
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
                style: const TextStyle(color: NativeUiColors.textSecondary),
              ),
            )
          else
            for (final stat in _folderStats)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(
                  stat.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${stat.path}\n${l10n.folderDetailMetrics(tracks: stat.trackCount, externalPlaylists: stat.externalPlaylistCount, sizeText: _formatBytes(stat.totalSizeBytes.toInt()))}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: NativeUiColors.textSecondary,
                  ),
                ),
                isThreeLine: true,
                trailing: IconButton(
                  tooltip: l10n.removeFolderSemantic,
                  onPressed: () async {
                    WindChimeHaptics.tap();
                    await rust_lib.removeLibraryRoot(rootId: stat.id);
                    ref
                        .read(toastProvider.notifier)
                        .show(l10n.folderRemovedToast(stat.displayName));
                    unawaited(_loadFolders());
                  },
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    color: NativeUiColors.textMuted,
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildAdvancedSubPage({
    required Key key,
    required WindChimeL10n l10n,
  }) {
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => ref
              .read(shellNavigationProvider.notifier)
              .openSettingsSubPage(SettingsSubPage.root),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: Text(l10n.softwareSettingsTitle),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 0.8, color: NativeUiColors.divider),
        ),
      ),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.upload_file_outlined),
            title: Text(l10n.exportDataTitle),
            subtitle: Text(
              l10n.exportDataSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            enabled: !_backupBusy,
            onTap: () => unawaited(_exportBackup(l10n)),
          ),
          ListTile(
            leading: const Icon(Icons.download_outlined),
            title: Text(l10n.importDataTitle),
            subtitle: Text(
              l10n.importDataSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            enabled: !_backupBusy,
            onTap: () => unawaited(_importBackup(l10n)),
          ),
          const Divider(color: NativeUiColors.divider),
          ListTile(
            leading: const Icon(
              Icons.restart_alt_rounded,
              color: NativeUiColors.danger,
            ),
            title: Text(
              l10n.resetAppTitle,
              style: const TextStyle(color: NativeUiColors.danger),
            ),
            subtitle: Text(
              l10n.resetAppSubtitle,
              style: const TextStyle(
                fontSize: 12,
                color: NativeUiColors.textSecondary,
              ),
            ),
            onTap: () => unawaited(_confirmResetApp(l10n)),
          ),
        ],
      ),
    );
  }

  Widget _buildAboutSubPage({
    required Key key,
    required WindChimeL10n l10n,
  }) {
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => ref
              .read(shellNavigationProvider.notifier)
              .openSettingsSubPage(SettingsSubPage.root),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: Text(l10n.aboutTitle),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, thickness: 0.8, color: NativeUiColors.divider),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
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
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: NativeUiColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            WindChimeCopy.appVersion,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: NativeUiColors.textSecondary),
          ),
          const SizedBox(height: 10),
          Text(
            l10n.aboutSlogan,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              color: NativeUiColors.textSecondary,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            WindChimeCopy.asciiCat,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              color: NativeUiColors.textMuted,
            ),
          ),
          const SizedBox(height: 20),
          const Divider(color: NativeUiColors.divider),
          ListTile(
            leading: const Icon(Icons.group_outlined),
            title: Text(l10n.communityLabel),
            subtitle: Text(l10n.communitySubtitle),
            onTap: () async {
              await Clipboard.setData(
                const ClipboardData(text: WindChimeCopy.qqGroupNumber),
              );
              ref.read(toastProvider.notifier).show(l10n.qqGroupCopiedToast);
            },
          ),
          ListTile(
            leading: const Icon(Icons.code_rounded),
            title: Text(l10n.projectRepoLabel),
            subtitle: Text(l10n.projectRepoSubtitle),
            onTap: () async {
              final ok = await WindChimePlatformBridge.instance.openExternalUrl(
                WindChimeCopy.githubRepoUrl,
              );
              if (!ok) {
                await Clipboard.setData(
                  const ClipboardData(text: WindChimeCopy.githubRepoUrl),
                );
                ref
                    .read(toastProvider.notifier)
                    .show(l10n.linkOpenFailedToast);
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: NativeUiColors.textMuted,
        ),
      ),
    );
  }
}
