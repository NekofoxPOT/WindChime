import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';

/// Liquid Glass Confirm Dialog Modal (wires Full Rescan & destructive actions, fixing B8!).
class WindChimeConfirmDialogModal extends ConsumerWidget {
  const WindChimeConfirmDialogModal({super.key, required this.payload});

  final ConfirmDialogPayload payload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final glass = WindChimeGlassTheme.of(context);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            color: Colors.black.withValues(alpha: 0.34),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: GestureDetector(
              onTap: () {},
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.88, end: 1.0),
                duration: WindChimeMotion.medium,
                curve: WindChimeMotion.jelly,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: WindChimeGlassContainer(
                  width: 310,
                  borderRadius: BorderRadius.circular(24),
                  padding: const EdgeInsets.all(20),
                  surfaceTint: glass.isLightCover
                      ? Colors.white.withValues(alpha: 0.35)
                      : Colors.black.withValues(alpha: 0.32),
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
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: WindChimeTactileButton(
                              useGlassContainer: true,
                              height: 42,
                              borderRadius: BorderRadius.circular(21),
                              onTap: () => ref
                                  .read(shellNavigationProvider.notifier)
                                  .closeModal(),
                              builder: (_, fg, _) => Text(
                                '取消',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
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
                              isActive: !payload.isDestructive,
                              onTap: () {
                                ref
                                    .read(shellNavigationProvider.notifier)
                                    .closeModal();
                                payload.onConfirm();
                              },
                              builder: (_, fg, _) => Text(
                                payload.confirmLabel,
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
