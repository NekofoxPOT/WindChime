import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/playlist_exporter.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';

/// Card-scoped Liquid Glass overlay for creating a new internal playlist or
/// importing an `.m3u` / `.m3u8` file as an independent internal playlist (W34 #7 / W42):
///
/// - Smoothly morphs straight out of the floating `+ 创建播放列表` pill (`originRect`)
///   into the centered form panel with progressive `0 ↔ 10px` card blur, and cushions
///   softly back down into the floating pill on dismiss!
class WindChimeCreatePlaylistOverlay extends ConsumerStatefulWidget {
  const WindChimeCreatePlaylistOverlay({
    super.key,
    required this.visible,
    required this.onClose,
    this.originRect,
    this.onRenderedChanged,
    this.onCreatedOrImported,
  });

  final bool visible;
  final VoidCallback onClose;
  final Rect? originRect;
  final ValueChanged<bool>? onRenderedChanged;
  final VoidCallback? onCreatedOrImported;

  @override
  ConsumerState<WindChimeCreatePlaylistOverlay> createState() =>
      _WindChimeCreatePlaylistOverlayState();
}

class _WindChimeCreatePlaylistOverlayState
    extends ConsumerState<WindChimeCreatePlaylistOverlay>
    with SingleTickerProviderStateMixin {
  final TextEditingController _nameCtrl = TextEditingController();
  late final AnimationController _animCtrl;
  bool _mountedLayer = false;
  Rect? _cachedOriginRect;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: WindChimeMotion.standard,
      reverseDuration: const Duration(milliseconds: 240),
    )..addStatusListener(_handleAnimStatus);

    if (widget.visible) {
      _mountedLayer = true;
      _cachedOriginRect = widget.originRect;
      _animCtrl.value = 1.0;
    }
  }

  void _handleAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible && mounted) {
      setState(() => _mountedLayer = false);
      widget.onRenderedChanged?.call(false);
    }
  }

  @override
  void didUpdateWidget(covariant WindChimeCreatePlaylistOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) {
      _nameCtrl.clear();
      _busy = false;
      _cachedOriginRect = widget.originRect;
      if (!_mountedLayer) {
        setState(() => _mountedLayer = true);
      }
      widget.onRenderedChanged?.call(true);
      _animCtrl.forward();
    } else if (!widget.visible && oldWidget.visible && _mountedLayer) {
      FocusManager.instance.primaryFocus?.unfocus();
      _animCtrl.reverse();
    }
  }

  @override
  void dispose() {
    _animCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleCreate(WindChimeL10n l10n) async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ref.read(toastProvider.notifier).show(l10n.playlistNameEmptyToast);
      return;
    }
    if (_busy) return;
    WindChimeHaptics.tap();
    setState(() => _busy = true);
    try {
      final created = await rust_lib.createPlaylist(name: name);
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.playlistCreatedToast(created.name));
      widget.onCreatedOrImported?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleImport(WindChimeL10n l10n) async {
    if (_busy) return;
    WindChimeHaptics.tap();
    setState(() => _busy = true);
    try {
      final stagedPath = await pickM3uPlaylistDocumentWithSaf();
      if (stagedPath == null || stagedPath.isEmpty) {
        return;
      }
      if (!isAllowedM3uPlaylistPath(stagedPath)) {
        if (mounted) {
          ref
              .read(toastProvider.notifier)
              .show(l10n.playlistImportedInvalidToast);
        }
        return;
      }
      final customName = _nameCtrl.text.trim();
      final report = await rust_lib.importM3UAsInternalPlaylist(
        filePath: stagedPath,
        customName: customName.isNotEmpty ? customName : null,
      );
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.playlistImportedToast(report.name, report.matchedTracks));
      widget.onCreatedOrImported?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _buildFormContent(WindChimeGlassTheme glass, WindChimeL10n l10n) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.createPlaylistTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            color: glass.foregroundStrongColor,
          ),
        ),
        const SizedBox(height: 14),
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: glass.activeChipSurfaceColor,
          ),
          alignment: Alignment.center,
          child: TextField(
            key: const ValueKey<String>('create_playlist_input'),
            controller: _nameCtrl,
            style: TextStyle(
              fontSize: 13.5,
              color: glass.foregroundStrongColor,
            ),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: l10n.playlistNameHint,
              hintStyle: TextStyle(
                fontSize: 13,
                color: glass.foregroundMutedColor,
              ),
            ),
            onSubmitted: (_) => unawaited(_handleCreate(l10n)),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: double.infinity,
                height: 38,
                minTouchSize: 38,
                borderRadius: BorderRadius.circular(19),
                onTap: widget.onClose,
                builder: (_, fg, _) => Text(
                  l10n.cancel,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: WindChimeTactileButton(
                key: const ValueKey<String>('confirm_create_playlist_button'),
                useGlassContainer: true,
                width: double.infinity,
                height: 38,
                minTouchSize: 38,
                isActive: true,
                borderRadius: BorderRadius.circular(19),
                onTap: () => unawaited(_handleCreate(l10n)),
                builder: (_, fg, _) => Text(
                  l10n.createBtn,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Container(height: 1, color: glass.dividerColor),
        ),
        WindChimeTactileButton(
          key: const ValueKey<String>('import_playlist_button'),
          useGlassContainer: true,
          width: double.infinity,
          height: 40,
          minTouchSize: 40,
          borderRadius: BorderRadius.circular(20),
          onTap: () => unawaited(_handleImport(l10n)),
          builder: (_, fg, _) => Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.file_open_rounded, size: 16, color: fg),
              const SizedBox(width: 6),
              Text(
                l10n.importPlaylistBtn,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_mountedLayer) return const SizedBox.shrink();
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final origin = _cachedOriginRect;
    final formBody = _buildFormContent(glass, l10n);

    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !widget.visible,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onClose,
          child: LayoutBuilder(
              builder: (context, constraints) {
                final cardW = constraints.maxWidth;
                final cardH = constraints.maxHeight;
                final targetW = math.min(286.0, cardW - 32.0);
                final targetH = math.min(254.0, cardH - 36.0);
                final targetRect = Rect.fromCenter(
                  center: Offset(cardW * 0.5, cardH * 0.5),
                  width: targetW,
                  height: targetH,
                );

                return AnimatedBuilder(
                  animation: _animCtrl,
                  builder: (context, _) {
                    final rawT = _animCtrl.value.clamp(0.0, 1.0);
                    final isReversing =
                        _animCtrl.status == AnimationStatus.reverse;

                    final double posT;
                    final double sigma;
                    final double pillAlpha;
                    final double bodyAlpha;

                    if (isReversing) {
                      final rev = 1.0 - rawT;
                      posT = 1.0 - WindChimeMotion.jelly.transform(rev);
                      sigma = 10.0 * (1.0 - Curves.easeOut.transform(rev));
                      bodyAlpha = (1.0 -
                              Curves.easeOut.transform(
                                (rev / 0.36).clamp(0.0, 1.0),
                              ))
                          .clamp(0.0, 1.0);
                      pillAlpha = Curves.easeOut.transform(
                        ((rev - 0.50) / 0.42).clamp(0.0, 1.0),
                      );
                    } else {
                      posT = WindChimeMotion.jelly.transform(rawT);
                      sigma = 10.0 * Curves.easeOut.transform(rawT);
                      pillAlpha = (1.0 -
                              Curves.easeIn.transform(
                                (rawT / 0.24).clamp(0.0, 1.0),
                              ))
                          .clamp(0.0, 1.0);
                      bodyAlpha = Curves.easeOut.transform(
                        ((rawT - 0.22) / 0.46).clamp(0.0, 1.0),
                      );
                    }

                    // Standalone fallback (when no originRect measured, e.g. isolated widget test)
                    if (origin == null || origin.isEmpty) {
                      final scale =
                          lerpDouble(0.86, 1.0, posT.clamp(-0.08, 1.08)) ?? 1.0;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          if (sigma > 0.05)
                            Positioned.fill(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(25),
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(
                                    sigmaX: sigma,
                                    sigmaY: sigma,
                                  ),
                                  child: ColoredBox(
                                    color: Colors.black.withValues(
                                      alpha: 0.02 * rawT,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          Center(
                            child: Opacity(
                              opacity: rawT,
                              child: Transform.scale(
                                scale: scale,
                                child: GestureDetector(
                                  onTap: () {},
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 290,
                                      minWidth: 248,
                                    ),
                                    child: WindChimeGlassContainer(
                                      borderRadius: BorderRadius.circular(20),
                                      padding: const EdgeInsets.fromLTRB(
                                        18,
                                        20,
                                        18,
                                        18,
                                      ),
                                      child: formBody,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    }

                    final curCenter =
                        Offset.lerp(origin.center, targetRect.center, posT) ??
                        targetRect.center;
                    final curW =
                        (lerpDouble(origin.width, targetRect.width, posT) ??
                                targetRect.width)
                            .clamp(origin.width * 0.88, cardW * 1.04);
                    final curH =
                        (lerpDouble(origin.height, targetRect.height, posT) ??
                                targetRect.height)
                            .clamp(origin.height * 0.86, cardH * 1.04);
                    final curRect = Rect.fromCenter(
                      center: curCenter,
                      width: curW,
                      height: curH,
                    );
                    final maxRadius = math.max(0.0, curH * 0.5);
                    final curRadius =
                        (lerpDouble(
                                  origin.height * 0.5,
                                  20.0,
                                  posT.clamp(0.0, 1.0),
                                ) ??
                                20.0)
                            .clamp(0.0, maxRadius);

                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        // Layer 1: Isolated card-scoped blur with 0.02 alpha fill (prevents
                        // Impeller transparent-backdrop tearing artifacts!)
                        if (sigma > 0.05)
                          Positioned.fill(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(25),
                              child: BackdropFilter(
                                filter: ImageFilter.blur(
                                  sigmaX: sigma,
                                  sigmaY: sigma,
                                ),
                                child: ColoredBox(
                                  color: Colors.black.withValues(
                                    alpha: 0.02 * rawT,
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // Layer 2: Floating `+ 创建播放列表` pill itself morphing smoothly into form card
                        Positioned.fromRect(
                          rect: curRect,
                          child: RepaintBoundary(
                            child: GestureDetector(
                              onTap: () {},
                              child: WindChimeGlassContainer(
                                borderRadius: BorderRadius.circular(curRadius),
                                child: ClipRRect(
                                  borderRadius:
                                      BorderRadius.circular(curRadius),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      if (pillAlpha > 0.01)
                                        Opacity(
                                          opacity: pillAlpha,
                                          child: OverflowBox(
                                            alignment: Alignment.center,
                                            minWidth: origin.width,
                                            maxWidth: origin.width,
                                            minHeight: origin.height,
                                            maxHeight: origin.height,
                                            child: SizedBox(
                                              width: origin.width,
                                              height: origin.height,
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.fromLTRB(
                                                      7,
                                                      0,
                                                      20,
                                                      0,
                                                    ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    WindChimeGlassContainer(
                                                      width: 34,
                                                      height: 34,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            17,
                                                          ),
                                                      alignment:
                                                          Alignment.center,
                                                      child: WindChimeIcon(
                                                        WindChimeIconData.plus,
                                                        size: 15,
                                                        color: glass
                                                            .foregroundStrongColor,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 12),
                                                    Text(
                                                      l10n.createPlaylistBtn,
                                                      style: TextStyle(
                                                        fontSize: 14,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color: glass
                                                            .foregroundStrongColor,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (bodyAlpha > 0.01)
                                        Opacity(
                                          opacity: bodyAlpha,
                                          child: OverflowBox(
                                            alignment: Alignment.center,
                                            minWidth: targetW,
                                            maxWidth: targetW,
                                            minHeight: targetH,
                                            maxHeight: targetH,
                                            child: SizedBox(
                                              width: targetW,
                                              height: targetH,
                                              child: Center(
                                                child: SingleChildScrollView(
                                                  physics:
                                                      const NeverScrollableScrollPhysics(),
                                                  padding:
                                                      const EdgeInsets.fromLTRB(
                                                        18,
                                                        18,
                                                        18,
                                                        16,
                                                      ),
                                                  child: formBody,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
        ),
      ),
    );
  }
}

/// Card-scoped Liquid Glass options overlay for an **internal** playlist (W34 #7 / W42):
/// Export (`.m3u8` via SAF), Rename (inline), and Delete (with confirmation),
/// wrapped in progressive `0 ↔ 10px` Gaussian blur and smooth liquid enter/exit motion.
class WindChimePlaylistDetailOverlay extends ConsumerStatefulWidget {
  const WindChimePlaylistDetailOverlay({
    super.key,
    required this.playlist,
    required this.onClose,
    this.onMutated,
  });

  final PlaylistSummaryDto? playlist;
  final VoidCallback onClose;
  final VoidCallback? onMutated;

  @override
  ConsumerState<WindChimePlaylistDetailOverlay> createState() =>
      _WindChimePlaylistDetailOverlayState();
}

class _WindChimePlaylistDetailOverlayState
    extends ConsumerState<WindChimePlaylistDetailOverlay>
    with SingleTickerProviderStateMixin {
  final TextEditingController _renameCtrl = TextEditingController();
  late final AnimationController _animCtrl;
  PlaylistSummaryDto? _cachedPlaylist;
  bool _lastRenaming = false;
  bool _lastExportPicking = false;
  bool _lastDeletingConfirm = false;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: WindChimeMotion.standard,
      reverseDuration: const Duration(milliseconds: 240),
    )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed &&
            widget.playlist == null &&
            mounted) {
          setState(() {
            _cachedPlaylist = null;
            _lastRenaming = false;
            _lastExportPicking = false;
            _lastDeletingConfirm = false;
          });
        }
      });

    if (widget.playlist != null) {
      _cachedPlaylist = widget.playlist;
      _renameCtrl.text = widget.playlist!.name;
      _animCtrl.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant WindChimePlaylistDetailOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playlist != null) {
      if (widget.playlist!.id != oldWidget.playlist?.id) {
        _renameCtrl.text = widget.playlist!.name;
      }
      _cachedPlaylist = widget.playlist;
      if (oldWidget.playlist == null) {
        _animCtrl.forward();
      }
    } else if (oldWidget.playlist != null && _cachedPlaylist != null) {
      FocusManager.instance.primaryFocus?.unfocus();
      _animCtrl.reverse();
    }
  }

  @override
  void dispose() {
    _animCtrl.dispose();
    _renameCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleExportWithMode(
    PlaylistSummaryDto pl,
    WindChimeL10n l10n, {
    required bool relativePaths,
  }) async {
    WindChimeHaptics.tap();
    try {
      final outcome = await exportInternalPlaylistM3u(
        playlist: pl,
        relativePaths: relativePaths,
      );
      if (!mounted) return;
      switch (outcome) {
        case PlaylistExportOutcome.exported:
          ref.read(toastProvider.notifier).show(l10n.playlistExportedToast);
          widget.onClose();
        case PlaylistExportOutcome.empty:
          ref.read(toastProvider.notifier).show(l10n.playlistExportEmptyToast);
        case PlaylistExportOutcome.cancelled:
          break;
      }
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  Future<void> _handleRenameSubmit(
    PlaylistSummaryDto pl,
    WindChimeL10n l10n,
  ) async {
    final nextName = _renameCtrl.text.trim();
    if (nextName.isEmpty) {
      ref.read(toastProvider.notifier).show(l10n.playlistNameEmptyToast);
      return;
    }
    WindChimeHaptics.tap();
    try {
      await rust_lib.renamePlaylist(playlistId: pl.id, newName: nextName);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.playlistRenamedToast);
      widget.onMutated?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  void _handleDelete(PlaylistSummaryDto pl, WindChimeL10n l10n) {
    // Fluid #3: Delete confirmation stays cleanly inline inside the current modal card
    // instead of opening a fullscreen dialog!
    WindChimeHaptics.heavy();
    ref
        .read(shellNavigationProvider.notifier)
        .setPlaylistDeletingConfirm(true);
  }

  Future<void> _executeDelete(int playlistId, WindChimeL10n l10n) async {
    try {
      await rust_lib.deletePlaylist(playlistId: playlistId);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.playlistDeletedToast);
      widget.onMutated?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pl = _cachedPlaylist;
    if (pl == null) return const SizedBox.shrink();
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final bool liveRenaming = ref.watch(
      shellNavigationProvider.select(
        (s) =>
            s.activeModal == ActiveModalKind.playlistDetail &&
            s.playlistRenaming,
      ),
    );
    final bool liveExportPicking = ref.watch(
      shellNavigationProvider.select(
        (s) =>
            s.activeModal == ActiveModalKind.playlistDetail &&
            s.playlistExportPicking,
      ),
    );
    final bool liveDeletingConfirm = ref.watch(
      shellNavigationProvider.select(
        (s) =>
            s.activeModal == ActiveModalKind.playlistDetail &&
            s.playlistDeletingConfirm,
      ),
    );
    // Freeze last visible body while closing so the closing fade doesn't abruptly swap
    // back to the menu mid-shrink; unfocus keyboard when stepping back from rename.
    final bool renaming = widget.playlist != null ? liveRenaming : _lastRenaming;
    final bool exportPicking = widget.playlist != null
        ? liveExportPicking
        : _lastExportPicking;
    final bool deletingConfirm = widget.playlist != null
        ? liveDeletingConfirm
        : _lastDeletingConfirm;
    if (widget.playlist != null) {
      if (_lastRenaming && !liveRenaming) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      _lastRenaming = liveRenaming;
      _lastExportPicking = liveExportPicking;
      _lastDeletingConfirm = liveDeletingConfirm;
    }

    final double keyboardLift = (MediaQuery.viewInsetsOf(context).bottom * 0.35)
        .clamp(0.0, 140.0);

    return Positioned.fill(
      child: IgnorePointer(
        ignoring: widget.playlist == null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onClose,
          child: AnimatedBuilder(
              animation: _animCtrl,
              builder: (context, child) {
                final rawT = _animCtrl.value.clamp(0.0, 1.0);
                final isReversing =
                    _animCtrl.status == AnimationStatus.reverse;
                final double eased;
                final double sigma;
                if (isReversing) {
                  final rev = 1.0 - rawT;
                  eased = 1.0 - Curves.easeOutCubic.transform(rev);
                  sigma = 10.0 * (1.0 - Curves.easeOut.transform(rev));
                } else {
                  eased = Curves.easeOutCubic.transform(rawT);
                  sigma = 10.0 * Curves.easeOut.transform(rawT);
                }
                final scale = lerpDouble(0.90, 1.0, eased) ?? 1.0;

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (sigma > 0.05)
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(25),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(
                              sigmaX: sigma,
                              sigmaY: sigma,
                            ),
                            child: ColoredBox(
                              color: Colors.black.withValues(
                                alpha: 0.02 * rawT,
                              ),
                            ),
                          ),
                        ),
                      ),
                    AnimatedPadding(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      padding: EdgeInsets.fromLTRB(18, 0, 18, keyboardLift),
                      child: Center(
                        child: Opacity(
                          opacity: rawT,
                          child: Transform.scale(scale: scale, child: child),
                        ),
                      ),
                    ),
                  ],
                );
              },
              child: GestureDetector(
                onTap: () {},
                // Fixed width eliminates horizontal morph/deformation when switching
                // between Menu / Rename / Export / Inline Delete views (Fluid #2)!
                child: SizedBox(
                  width: 280,
                  child: WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(20),
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                    child: AnimatedSize(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: renaming
                          ? KeyedSubtree(
                              key: const ValueKey<String>('pl_rename_body'),
                              child: _buildRenameBody(pl, glass, l10n),
                            )
                          : exportPicking
                          ? KeyedSubtree(
                              key: const ValueKey<String>('pl_export_body'),
                              child: _buildExportModeBody(pl, glass, l10n),
                            )
                          : deletingConfirm
                          ? KeyedSubtree(
                              key: const ValueKey<String>('pl_delete_body'),
                              child: _buildDeleteConfirmBody(pl, glass, l10n),
                            )
                          : KeyedSubtree(
                              key: const ValueKey<String>('pl_menu_body'),
                              child: _buildMenuBody(pl, glass, l10n),
                            ),
                    ),
                  ),
                ),
              ),
            ),
        ),
      ),
    );
  }

  Widget _buildDeleteConfirmBody(
    PlaylistSummaryDto pl,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            WindChimeTactileButton(
              useGlassContainer: true,
              width: 30,
              height: 30,
              minTouchSize: 32,
              circularHitTest: true,
              borderRadius: BorderRadius.circular(15),
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () {
                WindChimeHaptics.tap();
                ref
                    .read(shellNavigationProvider.notifier)
                    .setPlaylistDeletingConfirm(false);
              },
              builder: (_, fg, _) => WindChimeIcon(
                WindChimeIconData.chevronBack,
                size: 16,
                color: fg,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.confirmDeletePlaylistTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          l10n.confirmDeletePlaylistMessage(pl.name),
          style: TextStyle(
            fontSize: 12.5,
            height: 1.45,
            color: glass.foregroundMutedColor,
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: WindChimeTactileButton(
                useGlassContainer: true,
                width: double.infinity,
                height: 38,
                minTouchSize: 38,
                borderRadius: BorderRadius.circular(19),
                onTap: () {
                  WindChimeHaptics.tap();
                  ref
                      .read(shellNavigationProvider.notifier)
                      .setPlaylistDeletingConfirm(false);
                },
                builder: (_, _, _) => Text(
                  l10n.cancel,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.foregroundStrongColor,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: WindChimeTactileButton(
                key: const ValueKey<String>('playlist_confirm_delete_btn'),
                useGlassContainer: true,
                width: double.infinity,
                height: 38,
                minTouchSize: 38,
                borderRadius: BorderRadius.circular(19),
                onTap: () {
                  WindChimeHaptics.heavy();
                  unawaited(_executeDelete(pl.id, l10n));
                },
                builder: (_, _, _) => const Text(
                  '删除',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFE05263),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMenuBody(
    PlaylistSummaryDto pl,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          pl.name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            color: glass.foregroundStrongColor,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.trackCountLabel(pl.trackCount),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: glass.foregroundMutedColor),
        ),
        const SizedBox(height: 16),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_action_export'),
          icon: Icons.file_upload_outlined,
          label: l10n.exportPlaylistBtn,
          glass: glass,
          onTap: () {
            WindChimeHaptics.tap();
            ref
                .read(shellNavigationProvider.notifier)
                .setPlaylistExportPicking(true);
          },
        ),
        const SizedBox(height: 10),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_action_rename'),
          icon: Icons.edit_outlined,
          label: l10n.renamePlaylistBtn,
          glass: glass,
          onTap: () {
            WindChimeHaptics.tap();
            _renameCtrl.text = pl.name;
            ref
                .read(shellNavigationProvider.notifier)
                .setPlaylistRenaming(true);
          },
        ),
        const SizedBox(height: 10),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_action_delete'),
          icon: Icons.delete_outline_rounded,
          label: l10n.deletePlaylistBtn,
          glass: glass,
          destructive: true,
          onTap: () => _handleDelete(pl, l10n),
        ),
      ],
    );
  }

  Widget _buildExportModeBody(
    PlaylistSummaryDto pl,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            WindChimeTactileButton(
              useGlassContainer: true,
              width: 30,
              height: 30,
              minTouchSize: 32,
              circularHitTest: true,
              borderRadius: BorderRadius.circular(15),
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () {
                WindChimeHaptics.tap();
                ref
                    .read(shellNavigationProvider.notifier)
                    .setPlaylistExportPicking(false);
              },
              builder: (_, fg, _) => WindChimeIcon(
                WindChimeIconData.chevronBack,
                size: 16,
                color: fg,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.exportPlaylistModeTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_export_relative'),
          icon: Icons.subdirectory_arrow_right_rounded,
          label: l10n.exportPlaylistRelativeBtn,
          glass: glass,
          onTap: () => unawaited(
            _handleExportWithMode(pl, l10n, relativePaths: true),
          ),
        ),
        const SizedBox(height: 10),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_export_absolute'),
          icon: Icons.folder_open_rounded,
          label: l10n.exportPlaylistAbsoluteBtn,
          glass: glass,
          onTap: () => unawaited(
            _handleExportWithMode(pl, l10n, relativePaths: false),
          ),
        ),
      ],
    );
  }

  Widget _buildRenameBody(
    PlaylistSummaryDto pl,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            WindChimeTactileButton(
              useGlassContainer: true,
              width: 30,
              height: 30,
              minTouchSize: 32,
              circularHitTest: true,
              borderRadius: BorderRadius.circular(15),
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () {
                WindChimeHaptics.tap();
                FocusManager.instance.primaryFocus?.unfocus();
                ref
                    .read(shellNavigationProvider.notifier)
                    .setPlaylistRenaming(false);
              },
              builder: (_, fg, _) => WindChimeIcon(
                WindChimeIconData.chevronBack,
                size: 16,
                color: fg,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.renamePlaylistBtn,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: glass.activeChipSurfaceColor,
          ),
          alignment: Alignment.center,
          child: TextField(
            controller: _renameCtrl,
            style: TextStyle(
              fontSize: 13.5,
              color: glass.foregroundStrongColor,
            ),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: l10n.playlistNameHint,
              hintStyle: TextStyle(
                fontSize: 13,
                color: glass.foregroundMutedColor,
              ),
            ),
            onSubmitted: (_) => unawaited(_handleRenameSubmit(pl, l10n)),
          ),
        ),
        const SizedBox(height: 12),
        WindChimeTactileButton(
          useGlassContainer: true,
          width: double.infinity,
          height: 38,
          minTouchSize: 38,
          borderRadius: BorderRadius.circular(19),
          onTap: () => unawaited(_handleRenameSubmit(pl, l10n)),
          builder: (_, _, _) => Text(
            l10n.saveBtn,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
        ),
      ],
    );
  }

  Widget _detailActionBtn({
    required Key key,
    required IconData icon,
    required String label,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    final color = destructive
        ? const Color(0xFFE05263)
        : glass.foregroundStrongColor;
    return WindChimeTactileButton(
      key: key,
      useGlassContainer: true,
      width: double.infinity,
      height: 40,
      minTouchSize: 40,
      borderRadius: BorderRadius.circular(20),
      pressedScale: 0.95,
      onTap: onTap,
      builder: (_, fg, _) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: destructive ? color : fg),
          const SizedBox(width: 7),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: destructive ? color : fg,
            ),
          ),
        ],
      ),
    );
  }
}
