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
import 'package:windchime/src/rust/api/commands/app.dart' as rust_app;
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/settings.dart' as rust_set;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';
import 'package:windchime/ui/shared/custom_color_dialog.dart';
import 'package:windchime/ui/shared/theme_picker_grid.dart';

/// Tab 3 (`设置` / Settings) for `native_ui` (简约 — W51):
///
/// - Clean official Android Material 3 Settings hierarchy (`ListTile` grouped hub ->
///   self-contained subpages for UI Settings, 2×2 Theme Switcher, Audio Settings,
///   Library Folders, Advanced Settings, and About).
/// - Every subpage transition resolves strictly inside this page; the bottom Mini Bar
///   and `NavigationBar` never move or hide (简约 #3 & #4).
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
    Color(0xFF80DEEA),
    Color(0xFFA5D6A7),
    Color(0xFFFFCC80),
    Color(0xFFCE93D8),
    Color(0xFFFFFFFF),
  ];

  List<LibraryRootStatsDto> _folderStats = const [];
  bool _loadingFolders = false;
  bool _backupBusy = false;
  int _lastHapticBucket = -1;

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
      SettingsSubPage.uiAppearance => _buildUiSubPage(
        key: const ValueKey<String>('native_set_ui'),
        prefs: prefs,
        l10n: l10n,
      ),
      SettingsSubPage.themePicker => _buildThemePickerSubPage(
        key: const ValueKey<String>('native_set_theme_picker'),
        l10n: l10n,
      ),
      SettingsSubPage.audioDiagnostics => _buildAudioSubPage(
        key: const ValueKey<String>('native_set_audio'),
        prefs: prefs,
        l10n: l10n,
      ),
      SettingsSubPage.language => _buildLanguageSubPage(
        key: const ValueKey<String>('native_set_language'),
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

  // -------------------------------------------------------------------------
  // Root Page: Clean Top-Left Header + Stacked UI/Audio Card (Native #5)
  // -------------------------------------------------------------------------

  Widget _buildRootPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    final accent = Theme.of(context).colorScheme.primary;

    Widget navCard({
      Key? cardKey,
      required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap,
    }) {
      return Card(
        child: ListTile(
          key: cardKey,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          leading: Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 20, color: accent),
          ),
          title: Text(
            title,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: NativeUiColors.textPrimary,
            ),
          ),
          subtitle: Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              color: NativeUiColors.textSecondary,
            ),
          ),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: NativeUiColors.textSecondary,
          ),
          onTap: onTap,
        ),
      );
    }

    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          children: [
            // Top-left large bold `设置` header (NO avatar/gear icon — Native #5!)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 18),
              child: Text(
                l10n.settingsTitle,
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  color: NativeUiColors.textPrimary,
                ),
              ),
            ),

            // Stacked UI Settings & Audio Settings inside ONE card (Native #5!)
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  ListTile(
                    key: const ValueKey<String>('native_open_ui_settings'),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    leading: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: WindChimeIcon(
                        WindChimeIconData.monitorUi,
                        size: 20,
                        color: accent,
                      ),
                    ),
                    title: Text(
                      l10n.uiAppearanceTitle,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: NativeUiColors.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      l10n.uiThemeModeLabel(prefs.uiMode),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: NativeUiColors.textSecondary,
                      ),
                    ),
                    trailing: const Icon(
                      Icons.chevron_right_rounded,
                      color: NativeUiColors.textSecondary,
                    ),
                    onTap: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .openSettingsSubPage(SettingsSubPage.uiAppearance);
                    },
                  ),
                  const Divider(
                    height: 1,
                    indent: 68,
                    color: NativeUiColors.divider,
                  ),
                  ListTile(
                    key: const ValueKey<String>('native_open_audio_settings'),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    leading: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: WindChimeIcon(
                        WindChimeIconData.audioWave,
                        size: 20,
                        color: accent,
                      ),
                    ),
                    title: Text(
                      l10n.audioDiagnosticsTitle,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: NativeUiColors.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      l10n.backendOptionLabel(
                        (!prefs.supportsAAudio ||
                                prefs.audioBackendPref ==
                                    AudioBackendPreferenceDto.openSlEs)
                            ? AudioBackendPreferenceDto.openSlEs
                            : AudioBackendPreferenceDto.aAudio,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: NativeUiColors.textSecondary,
                      ),
                    ),
                    trailing: const Icon(
                      Icons.chevron_right_rounded,
                      color: NativeUiColors.textSecondary,
                    ),
                    onTap: () {
                      WindChimeHaptics.tap();
                      ref
                          .read(shellNavigationProvider.notifier)
                          .openSettingsSubPage(
                            SettingsSubPage.audioDiagnostics,
                          );
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Dedicated Language Submenu Card (Global #1)
            navCard(
              cardKey: const ValueKey<String>('native_open_language'),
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
            const SizedBox(height: 12),

            // Multi-Folder Library Manager Card
            navCard(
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
            const SizedBox(height: 12),

            // Advanced Settings (`.nwce` Backup / Reset)
            navCard(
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
            const SizedBox(height: 12),

            // About WindChime
            navCard(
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
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: UI Settings (Switch Theme entry -> 2×2 Submenu, Accent, Haptics, Lyrics)
  // -------------------------------------------------------------------------

  Widget _buildUiSubPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    final strengthPct = (prefs.hapticStrength * 100).round().clamp(10, 100);

    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: _subAppBar(l10n.uiAppearanceTitle, SettingsSubPage.root),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Card(
            child: ListTile(
              key: const ValueKey<String>('native_open_theme_picker'),
              leading: Icon(Icons.layers_outlined, color: accent),
              title: Text(l10n.switchThemeTitle),
              subtitle: Text(
                l10n.switchThemeSubtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: NativeUiColors.textSecondary,
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.uiThemeModeLabel(prefs.uiMode),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
              onTap: () {
                WindChimeHaptics.tap();
                ref
                    .read(shellNavigationProvider.notifier)
                    .openSettingsSubPage(SettingsSubPage.themePicker);
              },
            ),
          ),

          const SizedBox(height: 16),
          _sectionHeader(l10n.accentColorTitle),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final color in _accentPresets)
                        GestureDetector(
                          onTap: () {
                            WindChimeHaptics.tap();
                            unawaited(
                              ref
                                  .read(uiPrefsProvider.notifier)
                                  .setAccentColor(color),
                            );
                          },
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color:
                                    prefs.accentColor.toARGB32() ==
                                        color.toARGB32()
                                    ? Colors.white
                                    : Colors.transparent,
                                width: 2.5,
                              ),
                            ),
                          ),
                        ),
                      GestureDetector(
                        key: const ValueKey<String>('native_custom_accent_btn'),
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
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: NativeUiColors.surfaceElevated,
                            border: Border.all(
                              color: NativeUiColors.textSecondary.withValues(
                                alpha: 0.55,
                              ),
                              width: 1.5,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: const Icon(
                            Icons.colorize_rounded,
                            size: 16,
                            color: NativeUiColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Divider(color: NativeUiColors.divider),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.accentFromCoverTitle),
                    subtitle: Text(
                      l10n.accentFromCoverSubtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: NativeUiColors.textSecondary,
                      ),
                    ),
                    value: prefs.accentFromCover,
                    onChanged: (v) {
                      WindChimeHaptics.tap();
                      unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setAccentFromCover(v),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),
          _sectionHeader(l10n.hapticFeedbackTitle),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: Text(l10n.hapticFeedbackTitle),
                  subtitle: Text(
                    l10n.hapticFeedbackSubtitle(
                      enabled: prefs.hapticEnabled,
                      percent: strengthPct,
                    ),
                    style: const TextStyle(
                      fontSize: 12,
                      color: NativeUiColors.textSecondary,
                    ),
                  ),
                  value: prefs.hapticEnabled,
                  onChanged: (v) {
                    unawaited(
                      ref.read(uiPrefsProvider.notifier).setHapticEnabled(v),
                    );
                  },
                ),
                if (prefs.hapticEnabled)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Slider(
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
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: Dedicated Language Switcher (Global #1)
  // -------------------------------------------------------------------------

  Widget _buildLanguageSubPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: _subAppBar(l10n.languageTitle, SettingsSubPage.root),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (int i = 0; i < WindChimeLanguage.values.length; i++) ...[
                  if (i > 0)
                    const Divider(height: 1, color: NativeUiColors.divider),
                  ListTile(
                    key: ValueKey<String>(
                      'native_lang_opt_${WindChimeLanguage.values[i].code}',
                    ),
                    title: Text(
                      WindChimeLanguage.values[i].nativeLabel,
                      style: TextStyle(
                        fontWeight:
                            prefs.language == WindChimeLanguage.values[i]
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: prefs.language == WindChimeLanguage.values[i]
                            ? accent
                            : NativeUiColors.textPrimary,
                      ),
                    ),
                    trailing: prefs.language == WindChimeLanguage.values[i]
                        ? Icon(Icons.check_rounded, color: accent)
                        : null,
                    onTap: () {
                      WindChimeHaptics.tap();
                      unawaited(
                        ref
                            .read(uiPrefsProvider.notifier)
                            .setLanguage(WindChimeLanguage.values[i]),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: Dedicated 2×2 Theme Switcher (W49)
  // -------------------------------------------------------------------------

  Widget _buildThemePickerSubPage({
    required Key key,
    required WindChimeL10n l10n,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: _subAppBar(l10n.switchThemeTitle, SettingsSubPage.uiAppearance),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        child: WindChimeThemePickerGrid(
          accentColor: accent,
          cardColor: NativeUiColors.surface,
          borderColor: NativeUiColors.divider,
          textPrimary: NativeUiColors.textPrimary,
          textSecondary: NativeUiColors.textSecondary,
          buttonKeyPrefix: 'native',
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: Audio Settings
  // -------------------------------------------------------------------------

  Widget _buildAudioSubPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    final opts = prefs.audioOptions;
    final supportsAAudio = prefs.supportsAAudio;
    final selectedBackend =
        (!supportsAAudio ||
            prefs.audioBackendPref == AudioBackendPreferenceDto.openSlEs)
        ? AudioBackendPreferenceDto.openSlEs
        : AudioBackendPreferenceDto.aAudio;

    void saveOpts(AudioAdvancedOptionsDto next) {
      WindChimeHaptics.tap();
      unawaited(ref.read(uiPrefsProvider.notifier).setAudioDspOptions(next));
    }

    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: _subAppBar(l10n.audioDiagnosticsTitle, SettingsSubPage.root),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          _sectionHeader(l10n.backendFallbackTitle),
          Card(
            child: Column(
              children: [
                for (final opt in const [
                  AudioBackendPreferenceDto.aAudio,
                  AudioBackendPreferenceDto.openSlEs,
                ])
                  ListTile(
                    enabled:
                        !(opt == AudioBackendPreferenceDto.aAudio &&
                            !supportsAAudio),
                    title: Text(l10n.backendOptionLabel(opt)),
                    subtitle: Text(
                      (opt == AudioBackendPreferenceDto.aAudio &&
                              !supportsAAudio)
                          ? l10n.aAudioUnsupportedAndroid7Desc
                          : l10n.backendOptionDesc(opt),
                      style: const TextStyle(
                        fontSize: 12,
                        color: NativeUiColors.textSecondary,
                      ),
                    ),
                    trailing: selectedBackend == opt
                        ? Icon(
                            Icons.check_circle_rounded,
                            color: Theme.of(context).colorScheme.primary,
                          )
                        : const Icon(
                            Icons.radio_button_unchecked_rounded,
                            color: NativeUiColors.textMuted,
                          ),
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
                                .show(l10n.backendSwitchedToast(opt));
                          },
                  ),
              ],
            ),
          ),

          const SizedBox(height: 16),
          _sectionHeader(l10n.isEn ? 'Playback DSP' : '播放控制'),
          Card(
            child: Column(
              children: [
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
                const Divider(height: 1, color: NativeUiColors.divider),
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
                const Divider(height: 1, color: NativeUiColors.divider),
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

          const SizedBox(height: 16),
          _sectionHeader(l10n.audioBufferTitle),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in AudioBufferPresetDto.values)
                        ChoiceChip(
                          label: Text(l10n.audioBufferLabel(preset)),
                          selected: opts.bufferPreset == preset,
                          onSelected: (_) => saveOpts(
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
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          '${opts.customBufferMs} ms',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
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
          ),

          const SizedBox(height: 16),
          _sectionHeader(l10n.audioSrcTitle),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final mode in AudioSrcModeDto.values)
                    ChoiceChip(
                      label: Text(l10n.audioSrcLabel(mode)),
                      selected: opts.srcMode == mode,
                      onSelected: (_) => saveOpts(
                        AudioAdvancedOptionsDto(
                          gaplessEnabled: opts.gaplessEnabled,
                          fadeEnabled: opts.fadeEnabled,
                          fadeDurationMs: opts.fadeDurationMs,
                          bufferPreset: opts.bufferPreset,
                          customBufferMs: opts.customBufferMs,
                          srcMode: mode,
                          shuffleKeepCurrentFirst: opts.shuffleKeepCurrentFirst,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: Library Folders
  // -------------------------------------------------------------------------

  Widget _buildFolderSubPage({
    required Key key,
    required UiPrefsState prefs,
    required WindChimeL10n l10n,
  }) {
    final sync = ref.watch(librarySyncProvider);

    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: _subAppBar(l10n.folderManagerTitle, SettingsSubPage.root),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Card(
            child: SwitchListTile(
              title: Text(l10n.scanOnLaunchTitle),
              subtitle: Text(
                l10n.scanOnLaunchSubtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: NativeUiColors.textSecondary,
                ),
              ),
              value: prefs.scanOnLaunch,
              onChanged: (v) {
                WindChimeHaptics.tap();
                unawaited(
                  ref.read(uiPrefsProvider.notifier).setScanOnLaunch(v),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: sync.scanning
                      ? null
                      : () {
                          WindChimeHaptics.impact();
                          unawaited(rust_lib.startScan(fullRescan: false));
                        },
                  icon: const Icon(Icons.bolt_rounded, size: 18),
                  label: Text(l10n.quickScan),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: sync.scanning
                      ? null
                      : () {
                          WindChimeHaptics.impact();
                          unawaited(rust_lib.startScan(fullRescan: true));
                        },
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(l10n.fullRescan),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: () => unawaited(_pickAndAddFolder(l10n)),
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: Text(l10n.pickLocalFolder),
          ),
          const SizedBox(height: 16),
          _sectionHeader(l10n.configuredFoldersHeader(_folderStats.length)),
          if (_loadingFolders)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_folderStats.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(
                  l10n.noConfiguredFolders,
                  style: const TextStyle(color: NativeUiColors.textSecondary),
                ),
              ),
            )
          else
            for (final stat in _folderStats) ...[
              Card(
                child: ListTile(
                  leading: Icon(
                    Icons.folder_rounded,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  title: Text(stat.displayName),
                  subtitle: Text(
                    '${stat.path}\n${l10n.folderDetailMetrics(tracks: stat.trackCount, externalPlaylists: stat.externalPlaylistCount, sizeText: _formatBytes(stat.totalSizeBytes.toInt()))}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: NativeUiColors.textSecondary,
                    ),
                  ),
                  isThreeLine: true,
                  trailing: IconButton(
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      color: NativeUiColors.danger,
                    ),
                    onPressed: () async {
                      WindChimeHaptics.tap();
                      await rust_lib.removeLibraryRoot(rootId: stat.id);
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.folderRemovedToast(stat.displayName));
                      unawaited(_loadFolders());
                    },
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: Advanced Settings
  // -------------------------------------------------------------------------

  Widget _buildAdvancedSubPage({
    required Key key,
    required WindChimeL10n l10n,
  }) {
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: _subAppBar(l10n.softwareSettingsTitle, SettingsSubPage.root),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.file_upload_outlined),
                  title: Text(l10n.exportDataTitle),
                  subtitle: Text(
                    l10n.exportDataSubtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: NativeUiColors.textSecondary,
                    ),
                  ),
                  onTap: () => unawaited(_exportBackup(l10n)),
                ),
                const Divider(height: 1, color: NativeUiColors.divider),
                ListTile(
                  leading: const Icon(Icons.file_download_outlined),
                  title: Text(l10n.importDataTitle),
                  subtitle: Text(
                    l10n.importDataSubtitle,
                    style: const TextStyle(
                      fontSize: 12,
                      color: NativeUiColors.textSecondary,
                    ),
                  ),
                  onTap: () => unawaited(_importBackup(l10n)),
                ),
                const Divider(height: 1, color: NativeUiColors.divider),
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
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Subpage: About WindChime
  // -------------------------------------------------------------------------

  Widget _buildAboutSubPage({
    required Key key,
    required WindChimeL10n l10n,
  }) {
    return Scaffold(
      key: key,
      backgroundColor: NativeUiColors.background,
      appBar: _subAppBar(l10n.aboutTitle, SettingsSubPage.root),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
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
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    WindChimeCopy.appVersion,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: NativeUiColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.aboutSlogan,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: NativeUiColors.textSecondary,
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
                        color: NativeUiColors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Divider(color: NativeUiColors.divider),
                  const SizedBox(height: 8),
                  Text(
                    l10n.aboutCredits,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.group_outlined),
                  title: Text(l10n.communityLabel),
                  subtitle: Text(l10n.communitySubtitle),
                  onTap: () async {
                    WindChimeHaptics.tap();
                    final opened = await WindChimePlatformBridge.instance
                        .openExternalUrl(
                          'mqqapi://card/show_pslcard?src_type=internal&version=1&card_type=group&uin=${WindChimeCopy.qqGroupNumber}',
                          fallbackUrl:
                              'https://qun.qq.com/universal-share/share?ac=1&authKey=&busi_data=&data=&svctype=4&tempid=h5_group_info&uin=${WindChimeCopy.qqGroupNumber}',
                        );
                    if (!opened && mounted) {
                      await Clipboard.setData(
                        const ClipboardData(text: WindChimeCopy.qqGroupNumber),
                      );
                      ref
                          .read(toastProvider.notifier)
                          .show(l10n.qqGroupCopiedToast);
                    }
                  },
                ),
                const Divider(height: 1, color: NativeUiColors.divider),
                ListTile(
                  leading: const Icon(Icons.code_rounded),
                  title: Text(l10n.projectRepoLabel),
                  subtitle: Text(l10n.projectRepoSubtitle),
                  onTap: () async {
                    WindChimeHaptics.tap();
                    final opened = await WindChimePlatformBridge.instance
                        .openExternalUrl(WindChimeCopy.githubRepoUrl);
                    if (!opened && mounted) {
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
          ),
        ],
      ),
    );
  }

  AppBar _subAppBar(String title, SettingsSubPage parent) {
    return AppBar(
      leading: IconButton(
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: () {
          WindChimeHaptics.tap();
          ref.read(shellNavigationProvider.notifier).openSettingsSubPage(parent);
        },
      ),
      title: Text(title),
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(
          height: 1,
          thickness: 0.8,
          color: NativeUiColors.divider,
        ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
