import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/ui_host/theme_transition_controller.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';

/// Shared 2×2 Theme Switcher submenu grid with real homepage screenshot previews
/// and a mandatory secondary "确认切换" confirmation dialog before triggering the
/// pure-white fade transition (W49).
class WindChimeThemePickerGrid extends ConsumerStatefulWidget {
  const WindChimeThemePickerGrid({
    super.key,
    required this.accentColor,
    required this.cardColor,
    required this.borderColor,
    required this.textPrimary,
    required this.textSecondary,
    required this.buttonKeyPrefix,
    this.onRequestConfirmDialog,
    this.confirmButtonBuilder,
  });

  final Color accentColor;
  final Color cardColor;
  final Color borderColor;
  final Color textPrimary;
  final Color textSecondary;
  final String buttonKeyPrefix;

  /// Optional custom confirmation dialog presenter (e.g. Fluid UI Liquid Glass confirm modal).
  /// When null, displays a native Material 3 [AlertDialog].
  final void Function(WindChimeUiMode targetMode, VoidCallback onConfirmed)?
  onRequestConfirmDialog;

  /// Optional custom Confirm Switch button builder for theme-specific styling.
  final Widget Function(
    BuildContext context,
    bool enabled,
    String label,
    VoidCallback? onTap,
  )?
  confirmButtonBuilder;

  @override
  ConsumerState<WindChimeThemePickerGrid> createState() =>
      _WindChimeThemePickerGridState();
}

class _WindChimeThemePickerGridState
    extends ConsumerState<WindChimeThemePickerGrid> {
  WindChimeUiMode? _selected;

  String? _previewAssetFor(WindChimeUiMode mode) {
    return switch (mode) {
      WindChimeUiMode.fluid => 'assets/images/themes/preview_fluid.jpg',
      WindChimeUiMode.native => 'assets/images/themes/preview_native.jpg',
      WindChimeUiMode.agile => 'assets/images/themes/preview_agile.jpg',
      WindChimeUiMode.web => null,
    };
  }

  void _triggerConfirmDialog(WindChimeUiMode target, WindChimeL10n l10n) {
    void commitSwitch() {
      WindChimeHaptics.impact();
      ref.read(themeTransitionProvider.notifier).requestSwitch(target);
    }

    if (widget.onRequestConfirmDialog != null) {
      widget.onRequestConfirmDialog!(target, commitSwitch);
      return;
    }

    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.confirmSwitchDialogTitle),
        content: Text(
          l10n.confirmSwitchDialogMessage(l10n.uiThemeModeLabel(target)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: ValueKey<String>(
              '${widget.buttonKeyPrefix}_confirm_dialog_ok',
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.confirmSwitchDialogTitle),
          ),
        ],
      ),
    ).then((ok) {
      if (ok == true && mounted) {
        commitSwitch();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final currentMode = ref.watch(uiPrefsProvider.select((s) => s.uiMode));
    final l10n = ref.watch(windChimeL10nProvider);
    final selected = _selected ?? currentMode;
    final canSwitch = selected != currentMode;

    const modes = WindChimeUiMode.values;
    final confirmLabel = canSwitch
        ? l10n.confirmSwitchThemeBtn
        : l10n.themeAlreadyActiveBtn;

    final VoidCallback? onConfirmTap = canSwitch
        ? () {
            WindChimeHaptics.tap();
            _triggerConfirmDialog(selected, l10n);
          }
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 2×2 Preview Card Grid
        Row(
          children: [
            Expanded(
              child: _buildCard(modes[0], selected, currentMode, l10n),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildCard(modes[1], selected, currentMode, l10n),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildCard(modes[2], selected, currentMode, l10n),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildCard(modes[3], selected, currentMode, l10n),
            ),
          ],
        ),
        const SizedBox(height: 18),

        // Confirm Switch Button -> opens secondary "确认切换" dialog
        if (widget.confirmButtonBuilder != null)
          widget.confirmButtonBuilder!(
            context,
            canSwitch,
            confirmLabel,
            onConfirmTap,
          )
        else
          SizedBox(
            height: 46,
            child: FilledButton(
              key: ValueKey<String>(
                '${widget.buttonKeyPrefix}_confirm_theme_btn',
              ),
              onPressed: onConfirmTap,
              child: Text(confirmLabel),
            ),
          ),
      ],
    );
  }

  Widget _buildCard(
    WindChimeUiMode mode,
    WindChimeUiMode selected,
    WindChimeUiMode current,
    WindChimeL10n l10n,
  ) {
    final isSelected = selected == mode;
    final isCurrent = current == mode;
    final previewAsset = _previewAssetFor(mode);

    return GestureDetector(
      key: ValueKey<String>('${widget.buttonKeyPrefix}_theme_mode_${mode.key}'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        WindChimeHaptics.tap();
        setState(() => _selected = mode);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: widget.cardColor,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isSelected ? widget.accentColor : widget.borderColor,
            width: isSelected ? 2.0 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Homepage screenshot preview container (clean ~9:14 portrait aspect)
            AspectRatio(
              aspectRatio: 0.62,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (previewAsset != null)
                      Image.asset(
                        previewAsset,
                        fit: BoxFit.cover,
                        cacheWidth: 360,
                        filterQuality: FilterQuality.medium,
                      )
                    else
                      DecoratedBox(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF1F2229), Color(0xFF121318)],
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.code_rounded,
                              size: 28,
                              color: Colors.white.withValues(alpha: 0.65),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              l10n.themePreviewSoon,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.white.withValues(alpha: 0.55),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (isCurrent)
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.68),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            l10n.themeCurrentBadge,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (isSelected) ...[
                  Icon(
                    Icons.check_circle_rounded,
                    size: 14,
                    color: widget.accentColor,
                  ),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    l10n.uiThemeModeLabel(mode),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: isSelected
                          ? widget.accentColor
                          : widget.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
