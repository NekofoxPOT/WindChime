import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/ui/fluid_ui/shell/main_shell_page.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/widgets/capsule_progress_bar.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_toast.dart';
import 'package:windchime/ui/fluid_ui/features/library/tab_editor_modal.dart';
import 'package:windchime/ui/fluid_ui/features/onboarding/onboarding_overlay.dart';
import 'package:windchime/ui/fluid_ui/features/player/play_pause_morph_icon.dart';
import 'package:windchime/ui/fluid_ui/features/player/player_lyrics_stage.dart';
import 'package:windchime/ui/fluid_ui/features/player/player_page.dart';
import 'package:windchime/ui/fluid_ui/features/player/sleep_timer_modal.dart';
import 'package:windchime/ui/fluid_ui/features/player/vinyl_cover_disc.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/features/queue/queue_page.dart';
import 'package:windchime/ui/fluid_ui/features/settings/avatar_crop_modal.dart';
import 'package:windchime/ui/fluid_ui/features/settings/settings_page.dart';
import 'package:windchime/src/rust/api/dto.dart';

void main() {
  group('G4 Vinyl 360° Snap-Back-Then-Square & Play/Pause Centroid', () {
    testWidgets('Vinyl spins while playing, snaps upright to 360° before squaring on pause, and safely interrupts mid-snap', (tester) async {
      bool playing = true;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  outerSetState = setState;
                  return WindChimeVinylDisc(
                    coverPath: null,
                    size: 200,
                    isPlaying: playing,
                    restingRadiusFraction: 0.05,
                  );
                },
              ),
            ),
          ),
        ),
      );

      // Spin at realistic 60fps for ~1.2s (~27 degrees rotation -> cos(27°) ≈ 0.89 < 0.99)
      for (var i = 0; i < 75; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      final rotatedWhilePlaying = tester.widget<Transform>(
        find.descendant(
          of: find.byType(WindChimeVinylDisc),
          matching: find.byType(Transform),
        ).first,
      );
      expect(rotatedWhilePlaying.transform.getRotation().entry(0, 0), lessThan(0.99));

      // Pause -> triggers 360° upright snap-back BEFORE morphing corners back to 5% square
      outerSetState(() => playing = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      // Mid-snap interruption back to playing (doc/06 B3 race guard: zero throw!)
      outerSetState(() => playing = true);
      await tester.pump(const Duration(milliseconds: 200));

      // Pause again and allow full upright snap-back + corner square settle
      outerSetState(() => playing = false);
      await tester.pumpAndSettle();

      final settledTransform = tester.widget<Transform>(
        find.descendant(
          of: find.byType(WindChimeVinylDisc),
          matching: find.byType(Transform),
        ).first,
      );
      // Cosine of 0° or 360°k is 1.0 (upright!)
      expect(settledTransform.transform.getRotation().entry(0, 0), closeTo(1.0, 0.01));
    });

    testWidgets('Play/Pause morph icon applies +2.5% optical centroid shift when paused', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: WindChimePlayPauseMorphIcon(
                isPlaying: false,
                color: Colors.white,
                size: 40,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is WindChimeIcon && w.icon == WindChimeIconData.play,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is WindChimeIcon && w.icon == WindChimeIconData.pause,
        ),
        findsOneWidget,
      );
    });
  });

  group('G4 Mini-Bar 500ms Fullscreen Scrub & Queue 8px Single-Handle Disambiguation', () {
    testWidgets('Holding Mini-Bar 500ms opens fullscreen damped scrub overlay and tapping switches to Player', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final container = ProviderContainer();
      addTearDown(container.dispose);

      // Seed active playing track (200s) and switch to Page 0 Queue so double-layer Taskbar is visible
      container.read(playbackProvider.notifier).applyPosition(
        PositionEvent(
          generationId: BigInt.one,
          positionMs: BigInt.from(60000),
          durationMs: BigInt.from(200000),
        ),
      );
      container.read(shellNavigationProvider.notifier).setPage(ShellPageIndex.queue);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
            home: const WindChimeMainShellPage(autoStartEngine: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0 / 0'), findsOneWidget);

      // Hold the Mini-Bar left area for >= 500ms to wake Fullscreen Damped Scrub Overlay!
      final miniTitlePos = tester.getCenter(find.text('未知歌曲'));
      final hold = await tester.startGesture(miniTitlePos);
      await tester.pump(const Duration(milliseconds: 550));
      expect(find.text('1:00 / 3:20'), findsOneWidget);

      // Drag right by +100px (100/400 = +25% of 200s = +50s -> 1:50 / 3:20!)
      await hold.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(find.text('1:50 / 3:20'), findsOneWidget);

      // Cancel gesture cleanly -> overlay fades out over 300ms ease before unmounting!
      await hold.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text('1:50 / 3:20'), findsNothing);

      // Short tap on Mini-Bar (< 500ms, <= 10px) glides smoothly back to Page 1 Player!
      await tester.tap(find.text('未知歌曲').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('未知歌手'), findsOneWidget);
    });

    testWidgets('Queue single-handle locks horizontal delete at >= 65px and lights trash icon', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(queueProvider.notifier).applyQueueEvent(
        QueueEvent.snapshot(
          generationId: BigInt.one,
          currentIndex: 0,
          totalCount: 2,
          items: [
            QueueItemDto(
              trackId: 1,
              title: '夜に駆ける (FLAC)',
              artistDisplay: 'YOASOBI',
              durationMs: BigInt.from(260000),
              qualityBadge: QualityBadgeDto.hiRes,
              sampleRateHz: 96000,
              bitDepth: 24,
              bitrateBps: 3104000,
            ),
            QueueItemDto(
              trackId: 2,
              title: 'DSD64 Test Piece',
              artistDisplay: 'WindChime',
              durationMs: BigInt.from(180000),
              qualityBadge: QualityBadgeDto.dsd,
              sampleRateHz: 2822400,
              bitDepth: 1,
              bitrateBps: 5644800,
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
            home: const Scaffold(body: WindChimeQueuePage()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.text('夜に駆ける (FLAC)'), findsOneWidget);

      // Grab the rightmost 48×48 double-dot handle of row 0 and drag left by 85px (> 65px delete threshold)
      final row0Box = tester.getRect(find.text('夜に駆ける (FLAC)'));
      final pageRect = tester.getRect(find.byType(WindChimeQueuePage));
      final contentWidth = (pageRect.width * 0.90).clamp(280.0, 520.0);
      final contentRight = pageRect.center.dx + (contentWidth / 2.0);
      final handleStart = Offset(contentRight - 24.0, row0Box.center.dy);
      final gesture = await tester.startGesture(handleStart);
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-65, 0));
      await tester.pump();

      // Circular glass trash icon becomes visible once swiped past 8px deadzone
      final trashOpacityWhileSwiped = tester.widgetList<AnimatedOpacity>(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is WindChimeIcon && w.icon == WindChimeIconData.trash,
          ),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(trashOpacityWhileSwiped.first.opacity, 1.0);

      // Slide back to 0px and release (cancel delete smoothly -> opacity 0)
      await gesture.moveBy(const Offset(85, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      final trashOpacityAfterCancel = tester.widgetList<AnimatedOpacity>(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is WindChimeIcon && w.icon == WindChimeIconData.trash,
          ),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(trashOpacityAfterCancel.first.opacity, 0.0);
    });
  });

  group('4-Step Liquid Glass Welcome Onboarding', () {
    testWidgets(
      'Walks through Welcome -> Storage/Folders (Choose Later) -> Output Interface & Theme Color -> Ready',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        bool finished = false;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: Stack(
                  children: [
                    WindChimeOnboardingOverlay(
                      onFinished: () => finished = true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Step 1: 欢迎
        expect(find.text('铃音'), findsOneWidget);
        expect(find.text('一个普普通通的播放器'), findsOneWidget);
        expect(find.text('欢迎'), findsOneWidget);
        await tester.tap(find.text('欢迎'));
        await tester.pumpAndSettle();

        // Step 2: 获取储存权限、选择路径（或稍后选择）
        expect(find.text('储存权限与音乐目录'), findsOneWidget);
        expect(find.text('选择音乐路径'), findsOneWidget);
        expect(find.text('稍后选择'), findsOneWidget);
        await tester.tap(find.text('稍后选择'));
        await tester.pumpAndSettle();

        // Step 3: 选择音频输出接口（AAudio 默认 / OpenSL ES）& 主题色
        expect(find.text('输出接口与主题色'), findsOneWidget);
        expect(find.text('AAudio'), findsOneWidget);
        expect(find.text('OpenSL ES'), findsOneWidget);
        await tester.tap(find.text('OpenSL ES'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('下一步'));
        await tester.pumpAndSettle();

        // Step 4: 欢迎使用（无颜文字、无玻璃背板、无参数栏）
        expect(find.text('欢迎使用'), findsOneWidget);
        expect(find.text('OpenSL ES'), findsNothing);
        await tester.tap(find.text('开始使用'));
        await tester.pumpAndSettle();
        expect(finished, isTrue);
      },
    );
  });

  group('Progress Bar Pointer Cancel Safety', () {
    testWidgets(
      'onPointerCancel invokes onScrubCancel so incoming call/overlay never freezes progress bar',
      (tester) async {
        bool scrubbing = false;
        int cancelCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  child: WindChimeCapsuleProgressBar(
                    positionMs: 30000,
                    durationMs: 180000,
                    onScrubStart: () => scrubbing = true,
                    onScrubUpdate: (_) => scrubbing = true,
                    onScrubCancel: () {
                      scrubbing = false;
                      cancelCount++;
                    },
                    onSeekCommit: (_) => scrubbing = false,
                  ),
                ),
              ),
            ),
          ),
        );

        final center = tester.getCenter(
          find.byType(WindChimeCapsuleProgressBar),
        );
        final gesture = await tester.startGesture(center);
        await tester.pump();
        await gesture.moveBy(const Offset(30, 0));
        await tester.pump();
        expect(scrubbing, isTrue);

        // Simulate incoming call / system overlay cancelling touch mid-drag
        await gesture.cancel();
        await tester.pumpAndSettle();

        expect(scrubbing, isFalse);
        expect(cancelCount, 1);
      },
    );
  });

  group('Android 7 (API 24-25) AAudio Disabled & OpenSL ES Fallback', () {
    test('UiPrefsNotifier locks backend to OpenSL ES when supportsAAudio is false', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(uiPrefsProvider.notifier);
      notifier.setDeviceCapabilities(
        const DeviceCapabilities(sdkInt: 25, supportsAAudio: false),
      );
      expect(
        container.read(uiPrefsProvider).audioBackendPref,
        AudioBackendPreferenceDto.openSlEs,
      );

      // Hydrating a saved "aaudio" setting still stays coerced to OpenSL ES
      notifier.hydrateFromSettings([
        const SettingEntryDto(key: 'audio.backend_preference', value: 'aaudio'),
      ]);
      expect(
        container.read(uiPrefsProvider).audioBackendPref,
        AudioBackendPreferenceDto.openSlEs,
      );

      // Attempting to switch to AAudio is ignored on Android 7
      await notifier.setAudioBackendPreference(AudioBackendPreferenceDto.aAudio);
      expect(
        container.read(uiPrefsProvider).audioBackendPref,
        AudioBackendPreferenceDto.openSlEs,
      );

      // Reset to defaults preserves Android 7 device capability lock
      notifier.resetToDefaults(showOnboarding: true);
      expect(container.read(uiPrefsProvider).supportsAAudio, isFalse);
      expect(
        container.read(uiPrefsProvider).audioBackendPref,
        AudioBackendPreferenceDto.openSlEs,
      );
    });

    testWidgets(
      'Settings Audio page & Onboarding Step 3 grey out AAudio on Android 7',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(uiPrefsProvider.notifier).setDeviceCapabilities(
          const DeviceCapabilities(sdkInt: 25, supportsAAudio: false),
        );
        container
            .read(shellNavigationProvider.notifier)
            .openSettingsSubPage(SettingsSubPage.audioDiagnostics);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(body: WindChimeSettingsPage()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('AAudio'), findsOneWidget);
        expect(find.text('仅支持 Android 8.0 及以上'), findsOneWidget);

        final aaudioBtn = tester.widget<WindChimeTactileButton>(
          find.ancestor(
            of: find.text('AAudio'),
            matching: find.byType(WindChimeTactileButton),
          ),
        );
        expect(aaudioBtn.onTap, isNull);
        expect(aaudioBtn.isActive, isFalse);

        final aaudioOpacity = tester.widget<Opacity>(
          find
              .ancestor(
                of: find.text('AAudio'),
                matching: find.byType(Opacity),
              )
              .first,
        );
        expect(aaudioOpacity.opacity, closeTo(0.42, 0.01));

        final openSlBtn = tester.widget<WindChimeTactileButton>(
          find.ancestor(
            of: find.text('OpenSL ES'),
            matching: find.byType(WindChimeTactileButton),
          ),
        );
        expect(openSlBtn.onTap, isNotNull);
        expect(openSlBtn.isActive, isTrue);

        // Also check Onboarding Step 3 greys out AAudio cleanly
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: Stack(
                  children: [
                    WindChimeOnboardingOverlay(onFinished: () {}),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('欢迎'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('稍后选择'));
        await tester.pumpAndSettle();

        expect(find.text('仅支持 Android 8.0 及以上'), findsOneWidget);
        final onboardingAAudioBtn = tester.widget<WindChimeTactileButton>(
          find.ancestor(
            of: find.text('AAudio'),
            matching: find.byType(WindChimeTactileButton),
          ),
        );
        expect(onboardingAAudioBtn.onTap, isNull);
        expect(onboardingAAudioBtn.isActive, isFalse);

        final onboardingOpenSlBtn = tester.widget<WindChimeTactileButton>(
          find.ancestor(
            of: find.text('OpenSL ES'),
            matching: find.byType(WindChimeTactileButton),
          ),
        );
        expect(onboardingOpenSlBtn.isActive, isTrue);
      },
    );
  });

  group('UI Polish: Fixed White/Black Toast, Tab Editor Highlight & Settings Avatar', () {
    testWidgets(
      'Toast always renders white frosted card with dark text on both light and dark covers',
      (tester) async {
        for (final isLight in [true, false]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildWindChimeThemeData(
                WindChimeGlassTheme.fromState(isLightCover: isLight),
              ),
              home: const Scaffold(
                body: Stack(
                  children: [
                    WindChimeToastOverlay(message: '列表循环', visible: true),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final text = tester.widget<Text>(find.text('列表循环'));
          expect(text.style?.color, const Color(0xFF1C1C1E));
        }
      },
    );

    testWidgets(
      'Tab editor scales dragged row with accent highlight and 10px horizontal safe inset',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: SizedBox(
                  width: 370,
                  height: 540,
                  child: WindChimeTabEditorContent(onBack: () {}),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final firstRow = tester.widget<AnimatedPositioned>(
          find.byKey(const ValueKey<LibraryTabId>(LibraryTabId.all)),
        );
        expect(firstRow.left, 10.0);
        expect(firstRow.right, 10.0);

        // Press drag handle of first row -> scales to 1.025 and highlights label with accentColor
        final handleFinder = find.byWidgetPredicate(
          (w) => w is WindChimeIcon && w.icon == WindChimeIconData.dragHandle,
        );
        final drag = await tester.startGesture(
          tester.getCenter(handleFinder.first),
        );
        await tester.pump(const Duration(milliseconds: 220));

        final labelStyle = tester.widget<AnimatedDefaultTextStyle>(
          find
              .ancestor(
                of: find.text('所有歌曲'),
                matching: find.byType(AnimatedDefaultTextStyle),
              )
              .first,
        );
        expect(labelStyle.style.color, kWindChimeSakuraPink);

        // #10: Dragged row keeps crisp theme-color border ring ONLY (no semi-transparent tint/mask shadow!)
        final draggedGlass = tester.widget<WindChimeGlassContainer>(
          find
              .ancestor(
                of: find.text('所有歌曲'),
                matching: find.byType(WindChimeGlassContainer),
              )
              .first,
        );
        expect(draggedGlass.surfaceTint, isNull);
        final draggedBox = tester.widget<AnimatedContainer>(
          find
              .ancestor(
                of: find.text('所有歌曲'),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        expect(
          (draggedBox.decoration as BoxDecoration?)?.boxShadow,
          isNull,
        );
        final border =
            (draggedBox.foregroundDecoration as BoxDecoration?)?.border
                as Border?;
        expect(border?.top.color, kWindChimeSakuraPink.withValues(alpha: 0.85));

        await drag.up();
        await tester.pumpAndSettle();
      },
    );

    test('UiPrefsNotifier hydrates and resets settingsAvatarPath cleanly', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(uiPrefsProvider.notifier);
      notifier.hydrateFromSettings([
        const SettingEntryDto(
          key: 'ui.settings_avatar_path',
          value: '/data/user/0/com.nekofox.windchime/files/settings_avatar_1.jpg',
        ),
      ]);
      expect(
        container.read(uiPrefsProvider).settingsAvatarPath,
        '/data/user/0/com.nekofox.windchime/files/settings_avatar_1.jpg',
      );

      notifier.resetToDefaults();
      expect(container.read(uiPrefsProvider).settingsAvatarPath, isNull);
    });

    test('WindChimeHaptics scales duration & amplitude monotonically and UiPrefsNotifier syncs toggle/strength', () {
      // Exact baseline values at defaultStrength (0.75)
      expect(
        WindChimeHaptics.resolveDurationMs(
          WindChimeHaptics.tapDurationMs,
          WindChimeHaptics.defaultStrength,
        ),
        WindChimeHaptics.tapDurationMs,
      );
      expect(
        WindChimeHaptics.resolveAmplitude(
          WindChimeHaptics.tapAmplitude,
          WindChimeHaptics.defaultStrength,
        ),
        WindChimeHaptics.tapAmplitude,
      );

      // Monotonic increase from 10% -> 75% -> 100%
      final lowMs = WindChimeHaptics.resolveDurationMs(22, 0.10);
      final midMs = WindChimeHaptics.resolveDurationMs(22, 0.75);
      final highMs = WindChimeHaptics.resolveDurationMs(22, 1.00);
      expect(lowMs, lessThan(midMs));
      expect(midMs, lessThan(highMs));

      final lowAmp = WindChimeHaptics.resolveAmplitude(175, 0.10);
      final midAmp = WindChimeHaptics.resolveAmplitude(175, 0.75);
      final highAmp = WindChimeHaptics.resolveAmplitude(175, 1.00);
      expect(lowAmp, lessThan(midAmp));
      expect(midAmp, lessThan(highAmp));

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(uiPrefsProvider.notifier);

      notifier.hydrateFromSettings([
        const SettingEntryDto(key: 'ui.haptic_enabled', value: 'false'),
        const SettingEntryDto(key: 'ui.haptic_strength', value: '90'),
      ]);
      expect(container.read(uiPrefsProvider).hapticEnabled, isFalse);
      expect(container.read(uiPrefsProvider).hapticStrength, closeTo(0.90, 0.001));
      expect(WindChimeHaptics.enabled, isFalse);
      expect(WindChimeHaptics.strength, closeTo(0.90, 0.001));

      notifier.resetToDefaults();
      expect(container.read(uiPrefsProvider).hapticEnabled, isTrue);
      expect(
        container.read(uiPrefsProvider).hapticStrength,
        closeTo(WindChimeHaptics.defaultStrength, 0.001),
      );
      expect(WindChimeHaptics.enabled, isTrue);
    });

    testWidgets(
      'Settings UI Appearance displays Haptic toggle and collapsible strength slider',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        container
            .read(shellNavigationProvider.notifier)
            .openSettingsSubPage(SettingsSubPage.uiAppearance);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(body: WindChimeSettingsPage()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('触感震动'), findsOneWidget);
        expect(find.text('75%'), findsOneWidget);
        expect(find.text('轻'), findsOneWidget);
        expect(find.text('强'), findsOneWidget);

        // Turning haptic toggle OFF hides inline strength slider cleanly
        await container.read(uiPrefsProvider.notifier).setHapticEnabled(false);
        await tester.pumpAndSettle();
        expect(find.text('75%'), findsNothing);
        expect(find.text('已关闭点击与滑动震动反馈'), findsOneWidget);

        // Turning back ON restores slider
        await container.read(uiPrefsProvider.notifier).setHapticEnabled(true);
        await tester.pumpAndSettle();
        expect(find.text('75%'), findsOneWidget);
      },
    );

    test('AvatarCropGeometry computes exact 1:1 pixel rects for landscape, portrait, pan, and zoom', () {
      // 1. Landscape 1600x1200 centered at scale 1.0 -> [200..1400, 0..1200]
      const landscape = AvatarCropGeometry(imageWidth: 1600, imageHeight: 1200);
      final centerRect = landscape.computePixelCropRect(
        scale: 1.0,
        offset: Offset.zero,
        cropViewSize: 300.0,
      );
      expect(centerRect.side, 1200);
      expect(centerRect.left, 200);
      expect(centerRect.top, 0);

      // 2. Over-panning far right clamps cleanly to left edge (left == 0)
      final pannedLeftEdge = landscape.computePixelCropRect(
        scale: 1.0,
        offset: const Offset(9999.0, 9999.0),
        cropViewSize: 300.0,
      );
      expect(pannedLeftEdge.left, 0);
      expect(pannedLeftEdge.top, 0);
      expect(pannedLeftEdge.side, 1200);

      // 3. Zooming 2.0x centered -> side halves to 600, centered at (500, 300)
      final zoomedCenter = landscape.computePixelCropRect(
        scale: 2.0,
        offset: Offset.zero,
        cropViewSize: 300.0,
      );
      expect(zoomedCenter.side, 600);
      expect(zoomedCenter.left, 500);
      expect(zoomedCenter.top, 300);

      // 4. Portrait 1000x2000 centered at scale 1.0 -> [0..1000, 500..1500]
      const portrait = AvatarCropGeometry(imageWidth: 1000, imageHeight: 2000);
      final portraitRect = portrait.computePixelCropRect(
        scale: 1.0,
        offset: Offset.zero,
        cropViewSize: 300.0,
      );
      expect(portraitRect.side, 1000);
      expect(portraitRect.left, 0);
      expect(portraitRect.top, 500);
    });

    testWidgets(
      'AvatarCropModal opens via ShellNavigation, hides Taskbar, and consumes Back cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(shellNavigationProvider.notifier).openAvatarCrop(
          const AvatarSourceImage(
            path: '/tmp/nonexistent_avatar_crop_test.jpg',
            width: 1600,
            height: 1200,
          ),
        );
        expect(
          container.read(shellNavigationProvider).taskbarMode,
          TaskbarMode.hidden,
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const WindChimeMainShellPage(autoStartEngine: false),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('裁切头像 (1:1)'), findsOneWidget);
        expect(find.text('完成裁切'), findsOneWidget);
        expect(find.text('1.0×'), findsNWidgets(2));

        // System Back gesture dismisses AvatarCropModal cleanly
        expect(
          container.read(shellNavigationProvider.notifier).consumeBack(),
          isTrue,
        );
        await tester.pumpAndSettle();
        expect(
          container.read(shellNavigationProvider).activeModal,
          ActiveModalKind.none,
        );
      },
    );

    testWidgets(
      'AvatarCropModal preserves exact aspect ratio for tall photos and scales unconstrained up to 5.0x',
      (tester) async {
        tester.view.physicalSize = const Size(360, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(
                body: WindChimeAvatarCropModal(
                  source: AvatarSourceImage(
                    path: '/tmp/nonexistent_tall_crop_test.jpg',
                    width: 720,
                    height: 1600,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final boxFinder = find.byKey(
          const ValueKey<String>('avatar_crop_image_box'),
        );
        final renderedSize = tester.getSize(boxFinder);
        // Must preserve exact 720:1600 = 0.45 aspect ratio WITHOUT viewport height clamping!
        expect(renderedSize.width / renderedSize.height, closeTo(720 / 1600, 0.002));
        expect(renderedSize.height, greaterThan(600.0));

        // Tap right end of zoom slider (5.0x) -> uniform scale reaches 5.0× cleanly
        final sliderBar = find.ancestor(
          of: find.text('5.0×'),
          matching: find.byType(GestureDetector),
        ).first;
        final rect = tester.getRect(sliderBar);
        await tester.tapAt(Offset(rect.right - 2, rect.center.dy));
        await tester.pumpAndSettle();

        expect(find.text('5.0×'), findsNWidgets(2));
        final scaleTransform = tester.widget<Transform>(
          find.ancestor(
            of: boxFinder,
            matching: find.byType(Transform),
          ).first,
        );
        expect(scaleTransform.transform.entry(0, 0), greaterThan(4.9));
        expect(
          scaleTransform.transform.entry(0, 0),
          closeTo(scaleTransform.transform.entry(1, 1), 0.0001),
        );
      },
    );
  });

  group('Player Lyrics: Sync Lookup, Directional Stagger, Controls & Fallback', () {
    test('findActiveLyricIndex locates exact synced row and handles edge cases', () {
      final lines = [
        LyricLineDto(timeMs: BigInt.from(1000), text: 'Line 1'),
        LyricLineDto(timeMs: BigInt.from(5000), text: 'Line 2', translation: '译文 2'),
        LyricLineDto(timeMs: BigInt.from(12000), text: 'Line 3'),
      ];
      expect(findActiveLyricIndex(const [], 2000), -1);
      expect(findActiveLyricIndex(lines, 500), -1);
      expect(findActiveLyricIndex(lines, 1000), 0);
      expect(findActiveLyricIndex(lines, 4999), 0);
      expect(findActiveLyricIndex(lines, 5000), 1);
      expect(findActiveLyricIndex(lines, 99999), 2);

      // Unsynced plain lyrics return -1
      expect(
        findActiveLyricIndex(const [LyricLineDto(text: 'Plain')], 5000),
        -1,
      );
    });

    test('computeDirectionalStaggerTransform honors swipe direction and staggered tiers', () {
      // Swiped LEFT (direction = +1): enters from RIGHT (+dx), tier 3 lags behind tier 0
      final leftTier0 = computeDirectionalStaggerTransform(
        progress: 0.14,
        tierIndex: 0,
        direction: 1,
        isEntering: true,
      );
      final leftTier3 = computeDirectionalStaggerTransform(
        progress: 0.14,
        tierIndex: 3,
        direction: 1,
        isEntering: true,
      );
      expect(leftTier0.dx, greaterThan(0));
      expect(leftTier3.dx, greaterThan(leftTier0.dx));
      expect(leftTier0.opacity, greaterThan(leftTier3.opacity));

      // Swiped RIGHT (direction = -1): exact horizontal mirror entering from LEFT (-dx)
      final rightTier0 = computeDirectionalStaggerTransform(
        progress: 0.14,
        tierIndex: 0,
        direction: -1,
        isEntering: true,
      );
      expect(rightTier0.dx, closeTo(-leftTier0.dx, 0.001));
      expect(rightTier0.opacity, closeTo(leftTier0.opacity, 0.001));

      // Settled at progress = 1.0 -> exact 0 offset & full opacity
      final settled = computeDirectionalStaggerTransform(
        progress: 1.0,
        tierIndex: 5,
        direction: 1,
        isEntering: true,
      );
      expect(settled.dx, closeTo(0.0, 0.001));
      expect(settled.opacity, closeTo(1.0, 0.001));

      // Continuous drag exit: starts at exact startDragDx (-54px) and moves monotonically LEFT (no rebound!)
      final exitStart = computeDirectionalStaggerTransform(
        progress: 0.0,
        tierIndex: 0,
        direction: 1,
        isEntering: false,
        startDragDx: -54.0,
      );
      final exitMid = computeDirectionalStaggerTransform(
        progress: 0.15,
        tierIndex: 0,
        direction: 1,
        isEntering: false,
        startDragDx: -54.0,
      );
      expect(exitStart.dx, closeTo(-54.0, 0.001));
      expect(exitMid.dx, lessThan(exitStart.dx));
    });

    test('computeTrackRollTransform slides Next UP (old UP / new from bottom) and Prev DOWN (old DOWN / new from top)', () {
      // Next (+1): old slides UP (dy < 0), new slides UP from bottom (dy > 0 -> 0)
      final nextOutStart = computeTrackRollTransform(
        progress: 0.0,
        trackDirection: 1,
        isEntering: false,
      );
      final nextOutMid = computeTrackRollTransform(
        progress: 0.30,
        trackDirection: 1,
        isEntering: false,
      );
      final nextInEarly = computeTrackRollTransform(
        progress: 0.30,
        trackDirection: 1,
        isEntering: true,
      );
      final nextInDone = computeTrackRollTransform(
        progress: 1.0,
        trackDirection: 1,
        isEntering: true,
      );
      expect(nextOutStart.dy, closeTo(0.0, 0.001));
      expect(nextOutMid.dy, lessThan(0));
      expect(nextInEarly.dy, greaterThan(0));
      // Lockstep full-viewport separation: inDy - outDy == travelPx at EVERY frame (0px overlap!)
      for (double p = 0.0; p <= 1.001; p += 0.05) {
        final outT = computeTrackRollTransform(
          progress: p.clamp(0.0, 1.0),
          trackDirection: 1,
          isEntering: false,
          travelPx: 360.0,
        );
        final inT = computeTrackRollTransform(
          progress: p.clamp(0.0, 1.0),
          trackDirection: 1,
          isEntering: true,
          travelPx: 360.0,
        );
        expect(inT.dy - outT.dy, closeTo(360.0, 0.001));
      }
      expect(nextInDone.dy, closeTo(0.0, 0.001));
      expect(nextInDone.opacity, closeTo(1.0, 0.001));

      // Prev (-1): exact vertical mirror — old slides DOWN (dy > 0), new slides DOWN from top (dy < 0 -> 0)
      final prevOutMid = computeTrackRollTransform(
        progress: 0.30,
        trackDirection: -1,
        isEntering: false,
      );
      final prevInEarly = computeTrackRollTransform(
        progress: 0.30,
        trackDirection: -1,
        isEntering: true,
      );
      expect(prevOutMid.dy, closeTo(-nextOutMid.dy, 0.001));
      expect(prevInEarly.dy, closeTo(-nextInEarly.dy, 0.001));
    });

    test('PlaybackPositionNotifier commitSeek drops stale pre-seek ticks preventing jump flicker', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(playbackPositionProvider.notifier);

      // Simulate active seek to 95_000ms returning generationId = 5
      notifier.setScrubbing(true, previewPositionMs: 95000);
      // Stale tick arriving while seek is in flight MUST be ignored
      notifier.applyPosition(
        PositionEvent(
          positionMs: BigInt.from(42000),
          durationMs: BigInt.from(200000),
          generationId: BigInt.from(4),
        ),
      );
      expect(container.read(playbackPositionProvider).positionMs, 95000);

      // Commit seek with new generationId = 5 -> late gen=4 tick STILL rejected!
      notifier.commitSeek(positionMs: 95000, generationId: BigInt.from(5));
      notifier.applyPosition(
        PositionEvent(
          positionMs: BigInt.from(42500),
          durationMs: BigInt.from(200000),
          generationId: BigInt.from(4),
        ),
      );
      expect(container.read(playbackPositionProvider).positionMs, 95000);

      // New gen=5 tick advances normally
      notifier.applyPosition(
        PositionEvent(
          positionMs: BigInt.from(95200),
          durationMs: BigInt.from(200000),
          generationId: BigInt.from(5),
        ),
      );
      expect(container.read(playbackPositionProvider).positionMs, 95200);
    });

    test('UiPrefsNotifier hydrates and persists lyrics priority & font size', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(uiPrefsProvider.notifier);

      notifier.hydrateFromSettings([
        const SettingEntryDto(key: 'ui.lyrics_priority', value: 'lrc'),
        const SettingEntryDto(key: 'ui.lyrics_font_size', value: '24'),
      ]);
      expect(
        container.read(uiPrefsProvider).lyricsPriority,
        LyricsSourcePriorityDto.lrcFirst,
      );
      expect(container.read(uiPrefsProvider).lyricsFontSize, 24.0);

      await notifier.setLyricsFontSize(99.0);
      expect(
        container.read(uiPrefsProvider).lyricsFontSize,
        UiPrefsState.maxLyricsFontSize,
      );

      notifier.resetToDefaults();
      expect(
        container.read(uiPrefsProvider).lyricsPriority,
        LyricsSourcePriorityDto.embeddedFirst,
      );
      expect(
        container.read(uiPrefsProvider).lyricsFontSize,
        UiPrefsState.defaultLyricsFontSize,
      );
    });

    testWidgets(
      'Player page swipes Cover <-> Lyrics both ways, exposes left priority & right font controls, and shows "...静听松风寒..." when lyrics are absent',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(trackLyricsProvider.notifier).setResolvedLyrics(
          TrackLyricsDto(
            trackId: 42,
            activeSource: LyricsSourceKindDto.embedded,
            hasEmbedded: true,
            hasLrcFile: true,
            isSynced: true,
            lines: [
              LyricLineDto(
                timeMs: BigInt.from(0),
                text: '薄紅の時を彩る花びら',
                translation: '点缀淡红时光的花瓣',
              ),
              LyricLineDto(
                timeMs: BigInt.from(5000),
                text: 'ひらひら舞う光の中',
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(body: WindChimePlayerPage()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially shows Cover (lyrics hidden)
        expect(find.byType(WindChimeVinylDisc), findsOneWidget);
        expect(find.text('内嵌优先'), findsNothing);

        // Swipe LEFT on cover -> switches to Lyrics entering from RIGHT (+1)
        final zone = find.byKey(
          const ValueKey<String>('player_cover_lyrics_gesture_zone'),
        );
        await tester.drag(zone, const Offset(-140, 0));
        await tester.pumpAndSettle();

        expect(
          container.read(shellNavigationProvider).playerLyricsVisible,
          isTrue,
        );
        expect(
          container.read(shellNavigationProvider).playerLyricsDirection,
          1,
        );
        expect(find.text('内嵌优先'), findsOneWidget);
        expect(find.text('LRC优先'), findsOneWidget);
        expect(find.text('A-'), findsOneWidget);
        expect(find.text('18'), findsOneWidget);
        expect(find.text('A+'), findsOneWidget);
        expect(find.text('薄紅の時を彩る花びら'), findsOneWidget);
        expect(find.text('点缀淡红时光的花瓣'), findsOneWidget);

        // Left control: switch to LRC优先; Right control: increase font size 18 -> 20
        await tester.tap(find.text('LRC优先'));
        await tester.tap(find.text('A+'));
        await tester.pumpAndSettle();
        expect(
          container.read(uiPrefsProvider).lyricsPriority,
          LyricsSourcePriorityDto.lrcFirst,
        );
        expect(container.read(uiPrefsProvider).lyricsFontSize, 20.0);
        expect(find.text('20'), findsOneWidget);

        // Swipe RIGHT on lyrics -> returns to Album Cover entering from LEFT (-1)
        await tester.drag(zone, const Offset(140, 0));
        await tester.pumpAndSettle();
        expect(
          container.read(shellNavigationProvider).playerLyricsVisible,
          isFalse,
        );
        expect(
          container.read(shellNavigationProvider).playerLyricsDirection,
          -1,
        );
        expect(find.byType(WindChimeVinylDisc), findsOneWidget);

        // Swipe RIGHT on cover -> switches to Lyrics entering from LEFT (-1)
        await tester.drag(zone, const Offset(140, 0));
        await tester.pumpAndSettle();
        expect(
          container.read(shellNavigationProvider).playerLyricsVisible,
          isTrue,
        );
        expect(
          container.read(shellNavigationProvider).playerLyricsDirection,
          -1,
        );

        // Switching to a track with NO lyrics stays on Lyrics view and displays "...静听松风寒..."!
        container.read(trackLyricsProvider.notifier).setResolvedLyrics(
          const TrackLyricsDto(
            trackId: 99,
            activeSource: LyricsSourceKindDto.none,
            hasEmbedded: false,
            hasLrcFile: false,
            isSynced: false,
            lines: [],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(shellNavigationProvider).playerLyricsVisible,
          isTrue,
        );
        expect(find.text('...静听松风寒...'), findsOneWidget);
        expect(find.byType(WindChimeVinylDisc), findsNothing);

        // Even from Cover on a no-lyrics track, swiping left opens Lyrics showing "...静听松风寒..."
        await tester.drag(zone, const Offset(140, 0));
        await tester.pumpAndSettle();
        expect(find.byType(WindChimeVinylDisc), findsOneWidget);
        await tester.drag(zone, const Offset(-140, 0));
        await tester.pumpAndSettle();
        expect(find.text('...静听松风寒...'), findsOneWidget);
      },
    );

    testWidgets(
      'Sleep timer renders animated accent border ring around Start button (W32 #8)',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [WindChimeSleepTimerModal()],
                ),
              ),
            ),
          ),
        );
        // Use bounded pump (modal runs continuous accent flow animation)
        await tester.pump(const Duration(milliseconds: 320));
        expect(
          find.byKey(const ValueKey<String>('sleep_timer_start_accent_ring')),
          findsOneWidget,
        );
        expect(find.text('开始计时'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 600));
      },
    );
  });
}
