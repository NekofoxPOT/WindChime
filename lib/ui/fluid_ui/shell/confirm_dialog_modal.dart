import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';

/// Liquid Glass Confirm Dialog Modal (wires Full Rescan & destructive actions, fixing B8!).
class WindChimeConfirmDialogModal extends ConsumerWidget {
  const WindChimeConfirmDialogModal({super.key, required this.payload});

  final ConfirmDialogPayload payload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            color: Colors.transparent,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: GestureDetector(
              onTap: () {},
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.85, end: 1.0),
                duration: WindChimeMotion.standard,
                curve: WindChimeMotion.jelly,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: WindChimeGlassContainer(
                  width: 310,
                  borderRadius: BorderRadius.circular(25),
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        payload.title,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: payload.isDestructive
                              ? glass.warningColor
                              : glass.foregroundStrongColor,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        payload.message,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.45,
                          color: glass.foregroundColor,
                        ),
                      ),
                      if (payload.imageAsset != null &&
                          payload.imageAsset!.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 220),
                            child: Image.asset(
                              payload.imageAsset!,
                              fit: BoxFit.contain,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          if (payload.showCancel) ...[
                            Expanded(
                              child: WindChimeTactileButton(
                                useGlassContainer: true,
                                width: double.infinity,
                                height: 42,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                borderRadius: BorderRadius.circular(21),
                                onTap: () => ref
                                    .read(shellNavigationProvider.notifier)
                                    .closeModal(),
                                builder: (_, fg, _) => Text(
                                  l10n.cancel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              width: double.infinity,
                              height: 42,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              borderRadius: BorderRadius.circular(21),
                              isActive: !payload.isDestructive,
                              onTap: () {
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .closeModal();
                                payload.onConfirm();
                              },
                              builder: (_, fg, _) => Text(
                                payload.confirmLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: payload.isDestructive
                                      ? glass.warningColor
                                      : fg,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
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
