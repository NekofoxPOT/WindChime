import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/windchime_app.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/l10n/windchime_copywriting.dart';
import 'package:windchime/core/ui_host/windchime_ui_mode.dart';
import 'package:windchime/core/ui_host/windchime_ui_registry.dart';
import 'package:windchime/ui/agile_ui/widgets/agile_spring_scroll.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/ui/fluid_ui/widgets/capsule_progress_bar.dart';
import 'package:windchime/ui/fluid_ui/widgets/frosted_backdrop_host.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_scrollbar.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_toggle.dart';
import 'package:windchime/ui/fluid_ui/widgets/marquee_text.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';
import 'package:windchime/ui/fluid_ui/features/player/player_page.dart';
import 'package:windchime/ui/fluid_ui/features/library/library_page.dart';
import 'package:windchime/ui/fluid_ui/features/library/library_search_card.dart';
import 'package:windchime/ui/fluid_ui/features/library/playlist_overlays.dart';
import 'package:windchime/ui/fluid_ui/features/library/track_detail_modal.dart';
import 'package:windchime/ui/fluid_ui/features/player/audio_pipeline_overlay.dart';
import 'package:windchime/ui/fluid_ui/features/player/player_lyrics_stage.dart';
import 'package:windchime/ui/fluid_ui/features/player/sleep_timer_modal.dart';
import 'package:windchime/ui/fluid_ui/features/queue/queue_page.dart';
import 'package:windchime/ui/fluid_ui/features/settings/settings_page.dart';
import 'package:windchime/src/rust/api/dto.dart';

void main() {
  group('WindChime Design Tokens & Motion Math', () {
    test('Theme tokens honor Sakura Pink, light-cover readability, and Material D blur rule', () {
      final darkGlass = WindChimeGlassTheme.fromState(
        isLightCover: false,
        blurIntensity: 50.0,
      );
      expect(darkGlass.accentColor, kWindChimeSakuraPink);
      expect(darkGlass.useSecondaryBackdropBlur, isFalse);
      expect(darkGlass.foregroundColor.a, greaterThan(0.65));

      final sharpLightGlass = WindChimeGlassTheme.fromState(
        isLightCover: true,
        blurIntensity: 10.0,
      );
      expect(sharpLightGlass.useSecondaryBackdropBlur, isTrue);
      // Readability decision: rgba(0, 0, 0, 0.55) on light covers
      expect(sharpLightGlass.foregroundColor.r, closeTo(0.0, 0.01));
      expect(sharpLightGlass.foregroundColor.a, closeTo(0.55, 0.01));

      final mid = darkGlass.lerp(sharpLightGlass, 0.5);
      expect(mid.blurIntensity, closeTo(30.0, 0.01));
    });

    test('formatDurationMs strictly floors seconds and never renders :60', () {
      expect(formatDurationMs(0), '0:00');
      expect(formatDurationMs(59_999), '0:59');
      expect(formatDurationMs(60_000), '1:00');
      expect(formatDurationMs(119_950), '1:59');
      expect(formatDurationMs(3_661_999), '1:01:01');
    });

    test('formatAudioSpecLines renders PCM Hi-Res and DSD specs accurately', () {
      final hiRes = formatAudioSpecLines(
        sampleRateHz: 96000,
        bitDepth: 24,
        bitrateBps: 3104000,
        badge: QualityBadgeDto.hiRes,
      );
      expect(hiRes.line1, '96khz');
      expect(hiRes.line2, '24bit');
      expect(hiRes.line3, '3104.0kbps');

      final dsd = formatAudioSpecLines(
        sampleRateHz: 2822400,
        bitDepth: 1,
        bitrateBps: 5644800,
        badge: QualityBadgeDto.dsd,
      );
      expect(dsd.line1, 'DSD64');
      expect(dsd.line2, '1bit');
      expect(dsd.line3, '5644.8kbps');
    });

    test('computeVinylSnapBack always lands on nearest 360° within <= 1.0s', () {
      final r1 = WindChimeMotion.computeVinylSnapBack(35.0);
      expect(r1.snapAngleDeg, 0.0);
      expect(r1.duration.inMilliseconds, inInclusiveRange(120, 1000));

      final r2 = WindChimeMotion.computeVinylSnapBack(545.0);
      expect(r2.snapAngleDeg, 720.0);
      expect(r2.duration.inMilliseconds, inInclusiveRange(120, 1000));
    });

    test('boundedSlideCurve caps pixel overshoot gracefully across short and long tab jumps', () {
      for (final delta in [1.0, 2.0, 4.0, 7.0]) {
        final curve = WindChimeMotion.boundedSlideCurve(delta);
        expect(curve.transform(0.0), closeTo(0.0, 1e-6));
        expect(curve.transform(1.0), closeTo(1.0, 1e-6));
        double maxVal = 0.0;
        for (int i = 1; i < 100; i++) {
          final v = curve.transform(i / 100.0);
          if (v > maxVal) maxVal = v;
        }
        // Overshoot scaled by page count stays bounded under ~0.04 page widths (~16px on 412px)
        final overshootPages = (maxVal - 1.0) * delta;
        expect(overshootPages, greaterThan(0.0));
        expect(overshootPages, lessThan(0.04));
      }
    });

    test('All cat-fox copy lines and ToastCodeDto mappings stay intact', () {
      expect(WindChimeCopy.toastLikeAdded, '(*´∀`)~♥');
      expect(WindChimeCopy.menuAboutEasterEgg, 'ヽ(=^･ω･^=)丿');
      expect(WindChimeCopy.asciiCat.split('\n').length, 4);

      for (final code in ToastCodeDto.values) {
        final text = WindChimeCopy.messageForToast(ToastEvent(code: code));
        expect(text.trim(), isNotEmpty);
      }
    });
  });

  group('Riverpod State Guard Invariants', () {
    test('PlaybackNotifier drops out-of-order stale generation_id events', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(playbackProvider.notifier);
      notifier.applyPlaybackState(
        PlaybackStateEvent(
          status: PlaybackStatusDto.playing,
          playMode: PlayModeDto.shuffle,
          isFavorite: true,
          volume: 0.8,
          generationId: BigInt.from(5),
        ),
      );
      // Stale generation 4 packet must be rejected
      notifier.applyPlaybackState(
        PlaybackStateEvent(
          status: PlaybackStatusDto.paused,
          playMode: PlayModeDto.sequential,
          isFavorite: false,
          volume: 0.2,
          generationId: BigInt.from(4),
        ),
      );
      notifier.applyPosition(
        PositionEvent(
          generationId: BigInt.from(3),
          positionMs: BigInt.from(9999),
          durationMs: BigInt.from(120000),
        ),
      );

      final state = container.read(playbackProvider);
      expect(state.generationId, BigInt.from(5));
      expect(state.status, PlaybackStatusDto.playing);
      expect(state.isFavorite, isTrue);
      expect(state.positionMs, 0);
    });

    test('UiPrefsNotifier refuses to disable the final remaining visible tab (B7 fix)', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(uiPrefsProvider.notifier);
      final allTabs = container.read(uiPrefsProvider).tabs;
      // Disable all but the first tab
      for (var i = 1; i < allTabs.length; i++) {
        final ok = await notifier.toggleLibraryTab(allTabs[i].id, false);
        expect(ok, isTrue);
      }
      expect(container.read(uiPrefsProvider).visibleTabs.length, 1);

      // Disabling the last remaining tab MUST be blocked
      final blocked = await notifier.toggleLibraryTab(allTabs.first.id, false);
      expect(blocked, isFalse);
      expect(container.read(uiPrefsProvider).visibleTabs.length, 1);
    });

    test('QueueNotifier optimistic reorder does not double-swap on Rust confirmation', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final q = container.read(queueProvider.notifier);

      QueueItemDto mk(int id, String title) => QueueItemDto(
        trackId: id,
        title: title,
        artistDisplay: 'Artist',
        durationMs: BigInt.from(180000),
        qualityBadge: QualityBadgeDto.standard,
        sampleRateHz: 48000,
        bitDepth: 16,
        bitrateBps: 320000,
      );

      q.applyQueueEvent(
        QueueEvent.snapshot(
          items: [mk(1, 'A'), mk(2, 'B'), mk(3, 'C')],
          totalCount: 3,
          currentIndex: 0,
          generationId: BigInt.from(1),
        ),
      );
      q.reorderOptimistic(0, 1);
      expect(
        container.read(queueProvider).items.map((e) => e.title).toList(),
        ['B', 'A', 'C'],
      );
      expect(container.read(queueProvider).currentIndex, 1);

      // Rust confirms the exact same (0 -> 1) move: order MUST stay ['B', 'A', 'C']!
      q.applyQueueEvent(
        QueueEvent.reordered(
          fromIndex: 0,
          toIndex: 1,
          currentIndex: 1,
          generationId: BigInt.from(2),
        ),
      );
      expect(
        container.read(queueProvider).items.map((e) => e.title).toList(),
        ['B', 'A', 'C'],
      );
      expect(container.read(queueProvider).currentIndex, 1);
    });

    test('Brand localization rule (zh = 铃音, en = WindChime), idle isPlaying guard & default tab sync', () {
      const zh = WindChimeL10n(WindChimeLanguage.zh);
      const en = WindChimeL10n(WindChimeLanguage.en);
      expect(zh.appName, '铃音');
      expect(en.appName, 'WindChime');
      expect(en.localizeArtist('未知歌手'), 'Unknown Artist');
      expect(zh.localizeArtist(''), '未知歌手');

      // Idle playback with no loaded track must NEVER report isPlaying == true
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(playbackProvider.notifier).applyPlaybackState(
        PlaybackStateEvent(
          status: PlaybackStatusDto.playing,
          playMode: PlayModeDto.listLoop,
          isFavorite: false,
          volume: 1.0,
          generationId: BigInt.one,
        ),
      );
      expect(container.read(playbackProvider).isPlaying, isFalse);

      // Persisted custom first library tab takes effect until user manually selects a tab
      final nav = container.read(shellNavigationProvider.notifier);
      nav.syncDefaultLibraryTab(LibraryTabId.playlists);
      expect(
        container.read(shellNavigationProvider).activeLibraryTab,
        LibraryTabId.playlists,
      );
      nav.selectLibraryTab(LibraryTabId.artists);
      nav.syncDefaultLibraryTab(LibraryTabId.all);
      expect(
        container.read(shellNavigationProvider).activeLibraryTab,
        LibraryTabId.artists,
      );
    });

    test('Multi-theme UI host registry and UiPrefsNotifier hydrate/reset ui.theme_mode (D14)', () {
      expect(WindChimeUiMode.fromKey('fluid_ui'), WindChimeUiMode.fluid);
      expect(WindChimeUiMode.fromKey('native_ui'), WindChimeUiMode.native);
      expect(WindChimeUiMode.fromKey('simple_ui'), WindChimeUiMode.native);
      expect(WindChimeUiMode.fromKey('agile_ui'), WindChimeUiMode.agile);
      expect(WindChimeUiMode.fromKey('web_ui'), WindChimeUiMode.web);
      expect(WindChimeUiMode.fromKey('unknown_mode'), WindChimeUiMode.fluid);

      expect(
        WindChimeUiRegistry.entries.map((e) => e.mode).toList(),
        const [
          WindChimeUiMode.fluid,
          WindChimeUiMode.native,
          WindChimeUiMode.agile,
          WindChimeUiMode.web,
        ],
      );
      expect(WindChimeUiRegistry.entryFor(WindChimeUiMode.fluid).isImplemented, isTrue);
      expect(WindChimeUiRegistry.entryFor(WindChimeUiMode.native).isImplemented, isTrue);
      expect(WindChimeUiRegistry.entryFor(WindChimeUiMode.native).supportsGlassBlur, isFalse);
      expect(WindChimeUiRegistry.entryFor(WindChimeUiMode.agile).isImplemented, isTrue);
      expect(WindChimeUiRegistry.entryFor(WindChimeUiMode.web).isImplemented, isFalse);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(uiPrefsProvider.notifier);
      expect(container.read(uiPrefsProvider).uiMode, WindChimeUiMode.fluid);

      notifier.hydrateFromSettings([
        const SettingEntryDto(key: 'ui.theme_mode', value: 'simple_ui'),
      ]);
      expect(container.read(uiPrefsProvider).uiMode, WindChimeUiMode.native);

      notifier.resetToDefaults();
      expect(container.read(uiPrefsProvider).uiMode, WindChimeUiMode.fluid);
    });
  });

  group('Liquid Glass Native Optical Widgets', () {
    testWidgets('All 4 glass materials render cleanly with Material D BackdropFilter switch', (tester) async {
      Widget buildHarness(double blur) {
        final glass = WindChimeGlassTheme.fromState(
          isLightCover: blur <= 10.0,
          blurIntensity: blur,
        );
        return MaterialApp(
          theme: buildWindChimeThemeData(glass),
          home: Scaffold(
            body: Column(
              children: const [
                WindChimeGlassContainer(
                  material: WindChimeGlassMaterial.standard,
                  child: Text('Material A'),
                ),
                WindChimeGlassContainer(
                  material: WindChimeGlassMaterial.borderlessGlow,
                  child: Text('Material A Borderless'),
                ),
                WindChimeGlassContainer(
                  material: WindChimeGlassMaterial.lens,
                  child: Text('Material B Lens'),
                ),
                WindChimeGlassContainer(
                  material: WindChimeGlassMaterial.recessed,
                  child: Text('Material C Recessed'),
                ),
              ],
            ),
          ),
        );
      }

      // High background blur (> 10): zero local BackdropFilters
      await tester.pumpWidget(buildHarness(50.0));
      expect(find.byType(BackdropFilter), findsNothing);

      // Sharp cover (<= 10): after AnimatedTheme settles, Material A & Borderless activate
      // local BackdropFilters while Material B Lens (`.taskbar_page_screen`) stays strictly
      // zero-blur per D13 (`taskbar.css:83-127`) and Material C Recessed stays zero-blur.
      await tester.pumpWidget(buildHarness(8.0));
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNWidgets(2));
    });

    testWidgets('Double-capsule progress bar, toggle, and tactile button handle interaction', (tester) async {
      int? committedSeek;
      bool toggled = false;
      bool tapped = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
          home: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  width: 300,
                  child: WindChimeCapsuleProgressBar(
                    positionMs: 120, // 0.1% extreme low progress check
                    durationMs: 120000,
                    onSeekCommit: (ms) => committedSeek = ms,
                  ),
                ),
                WindChimeGlassToggle(
                  value: toggled,
                  onChanged: (v) => toggled = v,
                ),
                WindChimeTactileButton(
                  onTap: () => tapped = true,
                  builder: (_, fg, _) => Text('Play', style: TextStyle(color: fg)),
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('0:00'), findsOneWidget);
      expect(find.text('2:00'), findsOneWidget);

      await tester.tap(find.byType(WindChimeCapsuleProgressBar));
      await tester.pumpAndSettle();
      expect(committedSeek, isNotNull);
      expect(committedSeek!, inInclusiveRange(45000, 75000));

      await tester.tap(find.byType(WindChimeGlassToggle));
      expect(toggled, isTrue);

      await tester.tap(find.text('Play'));
      expect(tapped, isTrue);
    });

    testWidgets('WindChimeGlassScrollbar appears on scroll, supports drag scrub, and fades out', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 400,
              child: WindChimeGlassScrollbar(
                controller: controller,
                child: ListView.builder(
                  controller: controller,
                  itemExtent: 50,
                  itemCount: 40,
                  itemBuilder: (_, i) => Text('Row $i'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      AnimatedOpacity readOpacity() => tester.widget<AnimatedOpacity>(
        find
            .descendant(
              of: find.byType(WindChimeGlassScrollbar),
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      );

      // Hidden at rest
      expect(readOpacity().opacity, 0.0);

      // Scrolling reveals the rimless liquid-glass capsule thumb immediately
      await tester.drag(find.byType(ListView), const Offset(0, -240));
      await tester.pump();
      expect(readOpacity().opacity, 1.0);
      expect(controller.offset, greaterThan(0.0));

      // Auto-fades out cleanly after 1.15s inactivity
      await tester.pump(const Duration(milliseconds: 1250));
      await tester.pump(const Duration(milliseconds: 400));
      expect(readOpacity().opacity, 0.0);
    });

    testWidgets('Player page renders only a single active play-mode icon at rest (zero overlap)', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
            home: const Scaffold(body: WindChimePlayerPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final modeIcons = find.byWidgetPredicate(
        (w) =>
            w is WindChimeIcon &&
            (w.icon == WindChimeIconData.playLoop ||
                w.icon == WindChimeIconData.playSingleLoop ||
                w.icon == WindChimeIconData.playOrder ||
                w.icon == WindChimeIconData.playShuffle),
      );
      expect(modeIcons, findsOneWidget);
    });

    testWidgets(
      'WindChimeMarqueeText preserves non-zero height and sibling artist inside unbounded Column rows',
      (tester) async {
        const veryLongTitle =
            '【超长测试标题】这是一首标题非常非常长一定会超出屏幕宽度的交响曲 Remastered 2026 Hi-Res 192kHz/24bit';
        const veryLongArtist =
            '超级长的合作艺术家列表 feat. 某某交响乐团 & 合唱团 & 特别嘉宾指挥';

        await tester.pumpWidget(
          MaterialApp(
            theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
            home: const Scaffold(
              body: SizedBox(
                width: 240,
                height: 62,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    WindChimeMarqueeText(
                      text: veryLongTitle,
                      style: TextStyle(fontSize: 15, height: 1.25),
                    ),
                    SizedBox(height: 2),
                    WindChimeMarqueeText(
                      text: veryLongArtist,
                      style: TextStyle(fontSize: 12, height: 1.2),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        final marquees = find.byType(WindChimeMarqueeText);
        expect(marquees, findsNWidgets(2));
        final titleSize = tester.getSize(marquees.first);
        final artistSize = tester.getSize(marquees.last);
        expect(titleSize.width, closeTo(240.0, 1.0));
        expect(titleSize.height, greaterThan(12.0));
        expect(artistSize.width, closeTo(240.0, 1.0));
        expect(artistSize.height, greaterThan(10.0));
      },
    );

    test('HardwareVolumeSnapshot maps standard 15/30-step and normalized 10x OEM volume scales accurately', () {
      const std15 = HardwareVolumeSnapshot(current: 7, max: 15);
      expect(std15.span, 15);
      expect(std15.stepUnit, 1);
      expect(std15.ratio, closeTo(7 / 15, 0.001));

      // Xiaomi MIUI/HyperOS 0..150 (+10/notch) normalized to 15 discrete hardware levels
      const hyperOs15x10 = HardwareVolumeSnapshot(
        current: 8,
        max: 15,
        stepUnit: 10,
      );
      expect(hyperOs15x10.span, 15);
      expect(hyperOs15x10.stepUnit, 10);
      expect(hyperOs15x10.ratio, closeTo(8 / 15, 0.001));

      const offsetMin = HardwareVolumeSnapshot(min: 1, current: 8, max: 15);
      expect(offsetMin.span, 14);
      expect(offsetMin.ratio, closeTo(0.5, 0.001));
    });

    testWidgets(
      'Sleep timer modal renders 6 quick presets above swapped Cancel/Start buttons and persists stopAfterCurrent',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(
                body: Stack(children: [WindChimeSleepTimerModal()]),
              ),
            ),
          ),
        );
        // Bounded pumps (sleep timer modal runs a continuous accent flow border animation)
        await tester.pump(const Duration(milliseconds: 400));

        // All 6 quick presets render above the Cancel / Start action buttons
        const presets = ['10min', '30min', '60min', '120min', '180min', '360min'];
        final cancelFinder = find.text('取消');
        final startFinder = find.text('开始计时');
        expect(cancelFinder, findsOneWidget);
        expect(startFinder, findsOneWidget);

        // Cancel is on the LEFT, Start Timer is on the RIGHT
        final cancelPos = tester.getTopLeft(cancelFinder);
        final startPos = tester.getTopLeft(startFinder);
        expect(cancelPos.dx, lessThan(startPos.dx));

        for (final label in presets) {
          final presetFinder = find.text(label);
          expect(presetFinder, findsOneWidget);
          expect(
            tester.getBottomLeft(presetFinder).dy,
            lessThan(cancelPos.dy),
          );
        }

        // Tapping `120min` animates wheels cleanly without throwing and activates `120min`
        await tester.tap(find.text('120min'));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('360min'));
        await tester.pump(const Duration(milliseconds: 400));

        // Toggling stop-after-current persists cleanly into uiPrefsProvider
        expect(container.read(uiPrefsProvider).sleepStopAfterCurrent, isFalse);
        await tester.tap(find.byType(WindChimeGlassToggle));
        await tester.pump(const Duration(milliseconds: 400));
        expect(container.read(uiPrefsProvider).sleepStopAfterCurrent, isTrue);

        // Settings accent color subtitle matches exact requested Chinese copy
        const zhL10n = WindChimeL10n(WindChimeLanguage.zh);
        expect(zhL10n.accentColorSubtitle, '修改ui的主题高亮颜色');

        // Hydrating `sleep.stop_after_current` restores persisted toggle cleanly
        final hydratedContainer = ProviderContainer();
        addTearDown(hydratedContainer.dispose);
        hydratedContainer.read(uiPrefsProvider.notifier).hydrateFromSettings(
          const [
            SettingEntryDto(key: 'sleep.stop_after_current', value: 'true'),
          ],
        );
        expect(
          hydratedContainer.read(uiPrefsProvider).sleepStopAfterCurrent,
          isTrue,
        );
      },
    );

    testWidgets(
      'Ambient backdrop keeps constant 1.0x scale at blur=0 and blur>0 (zero scale pop)',
      (tester) async {
        Widget buildBackdrop(double blur) {
          return MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  WindChimeAmbientBackdrop(
                    coverPath: null,
                    blurIntensity: blur,
                    accentColor: kWindChimeSakuraPink,
                  ),
                ],
              ),
            ),
          );
        }

        final backdropTransform = find.descendant(
          of: find.byType(WindChimeAmbientBackdrop),
          matching: find.byType(Transform),
        );

        await tester.pumpWidget(buildBackdrop(25.0));
        expect(find.byType(ImageFiltered), findsOneWidget);
        expect(backdropTransform, findsNothing);

        await tester.pumpWidget(buildBackdrop(0.0));
        expect(find.byType(ImageFiltered), findsNothing);
        expect(backdropTransform, findsNothing);
      },
    );

    testWidgets(
      'Settings Level-1 preserves ShaderMask feathering AND uses viewport frosted fill ONLY when blur <= 10',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final backdropKey = GlobalKey();
        Widget buildSettings(double blur) {
          final glass = WindChimeGlassTheme.fromState(
            isLightCover: true,
            blurIntensity: blur,
          );
          return ProviderScope(
            child: MaterialApp(
              theme: buildWindChimeThemeData(glass),
              home: Scaffold(
                body: WindChimeFrostedBackdropHost(
                  coverPath: null,
                  blurIntensity: blur,
                  backdropKey: backdropKey,
                  child: Stack(
                    key: backdropKey,
                    fit: StackFit.expand,
                    children: const [WindChimeSettingsPage()],
                  ),
                ),
              ),
            ),
          );
        }

        // High blur (> 10): vertical feather ShaderMask active, ZERO secondary frosted blur on Level-1 cards
        await tester.pumpWidget(buildSettings(50.0));
        await tester.pumpAndSettle();
        expect(find.byType(ShaderMask), findsWidgets);
        expect(find.byType(WindChimeViewportBlurredFill), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        // Low blur (<= 10): vertical feather ShaderMask STILL active AND Level-1 cards use viewport frosted fill!
        await tester.pumpWidget(buildSettings(0.0));
        await tester.pumpAndSettle();
        expect(find.byType(ShaderMask), findsWidgets);
        expect(find.byType(WindChimeViewportBlurredFill), findsWidgets);
      },
    );

    test('Library empty-state copy differentiates Favorites and Playlists from general library', () {
      const zh = WindChimeL10n(WindChimeLanguage.zh);
      expect(zh.noFavoritesTitle, isNot(zh.noTracksTitle));
      expect(zh.noPlaylistsTitle, isNot(zh.noTracksTitle));
      expect(zh.noFavoritesHint, isNot(zh.noTracksHint));
      expect(zh.noPlaylistsHint, isNot(zh.noTracksHint));

      const en = WindChimeL10n(WindChimeLanguage.en);
      expect(en.noFavoritesTitle, isNot(en.noTracksTitle));
      expect(en.noPlaylistsTitle, isNot(en.noTracksTitle));
    });

    test('UiPrefsNotifier hydrates and toggles queue.shuffle_lock (W33)', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(uiPrefsProvider).queueShuffleLocked, isFalse);
      container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
        SettingEntryDto(key: 'queue.shuffle_lock', value: 'true'),
      ]);
      expect(container.read(uiPrefsProvider).queueShuffleLocked, isTrue);

      await container.read(uiPrefsProvider.notifier).setQueueShuffleLock(false);
      expect(container.read(uiPrefsProvider).queueShuffleLocked, isFalse);
      await container.read(uiPrefsProvider.notifier).setQueueShuffleLock(true);
      expect(container.read(uiPrefsProvider).queueShuffleLocked, isTrue);
    });

    test(
      'PlaybackPositionNotifier preserves positionMs when same trackId gets bumped generationId (W33)',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final pos = container.read(playbackPositionProvider.notifier);

        pos.applyTrackChanged(
          generationId: BigInt.from(2),
          durationMs: 240000,
          clearTrack: false,
          trackId: 42,
        );
        pos.applyPosition(
          PositionEvent(
            generationId: BigInt.from(2),
            positionMs: BigInt.from(65000),
            durationMs: BigInt.from(240000),
          ),
        );
        expect(container.read(playbackPositionProvider).positionMs, 65000);

        // Same trackId with bumped generationId (e.g. shuffle_queue) must NOT reset position to 0
        pos.applyTrackChanged(
          generationId: BigInt.from(5),
          durationMs: 240000,
          clearTrack: false,
          trackId: 42,
        );
        expect(container.read(playbackPositionProvider).positionMs, 65000);
        expect(
          container.read(playbackPositionProvider).generationId,
          BigInt.from(5),
        );

        // Switching to a different trackId resets position to 0
        pos.applyTrackChanged(
          generationId: BigInt.from(6),
          durationMs: 180000,
          clearTrack: false,
          trackId: 99,
        );
        expect(container.read(playbackPositionProvider).positionMs, 0);
      },
    );

    testWidgets(
      'Queue top bar renders shuffle button: short tap shows toast and long press toggles shuffle lock icon (W33)',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(body: WindChimeQueuePage()),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        final shuffleBtn = find.byKey(
          const ValueKey<String>('queue_shuffle_button'),
        );
        expect(shuffleBtn, findsOneWidget);

        WindChimeIcon currentIcon() => tester.widget<WindChimeIcon>(
          find.descendant(
            of: shuffleBtn,
            matching: find.byType(WindChimeIcon),
          ),
        );

        expect(currentIcon().icon, WindChimeIconData.playShuffle);
        expect(container.read(uiPrefsProvider).queueShuffleLocked, isFalse);

        // Short tap on empty queue shows insufficient-tracks toast without locking
        await tester.tap(shuffleBtn);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          container.read(toastProvider).message,
          const WindChimeL10n(WindChimeLanguage.zh).queueShuffleInsufficientToast,
        );
        expect(container.read(uiPrefsProvider).queueShuffleLocked, isFalse);

        // Long press (>500ms) locks auto-shuffle and switches icon even when queue is empty
        final gesture = await tester.startGesture(tester.getCenter(shuffleBtn));
        await tester.pump(const Duration(milliseconds: 550));
        await gesture.up();
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(uiPrefsProvider).queueShuffleLocked, isTrue);
        expect(currentIcon().icon, WindChimeIconData.shuffleLocked);
        expect(
          container.read(toastProvider).message,
          const WindChimeL10n(WindChimeLanguage.zh).shuffleLockEnabledToast,
        );

        // Second long press unlocks and restores playShuffle icon
        final gesture2 = await tester.startGesture(tester.getCenter(shuffleBtn));
        await tester.pump(const Duration(milliseconds: 550));
        await gesture2.up();
        await tester.pump(const Duration(milliseconds: 100));
        expect(container.read(uiPrefsProvider).queueShuffleLocked, isFalse);
        expect(currentIcon().icon, WindChimeIconData.playShuffle);
        expect(
          container.read(toastProvider).message,
          const WindChimeL10n(WindChimeLanguage.zh).shuffleLockDisabledToast,
        );
      },
    );

    testWidgets(
      'Track detail overlay renders 2-2-1 action capsules strictly between Genre and Filename and opens playlist picker (W34 #6)',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final detail = TrackDetailDto(
          id: 7,
          path: '/music/test.flac',
          fileName: 'Artist - Song.flac',
          fileSize: BigInt.from(123456),
          contentFingerprint: 'fp_test_7',
          title: 'Test Song',
          artistDisplay: 'Test Artist',
          artists: const ['Test Artist'],
          albumName: 'Test Album',
          albumArtist: 'Test Album Artist',
          genre: 'Ballad',
          format: AudioFormatDto.flac,
          codec: 'flac',
          qualityBadge: QualityBadgeDto.hiRes,
          channels: 2,
          sampleRateHz: 96000,
          bitDepth: 24,
          bitrateBps: 2400000,
          durationMs: BigInt.from(215000),
          isFavorite: false,
          playCount: BigInt.zero,
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    WindChimeTrackDetailCardOverlay(
                      trackId: 7,
                      onClose: () {},
                      initialDetailForTest: detail,
                      initialPlaylistsForTest: [
                        PlaylistSummaryDto(
                          id: 1,
                          name: '我的私藏',
                          kind: PlaylistKindDto.internal,
                          trackCount: 3,
                          updatedAtMs: 1000,
                          coverPaths: const [],
                        ),
                        PlaylistSummaryDto(
                          id: 2,
                          name: '外部歌单',
                          kind: PlaylistKindDto.external_,
                          sourceLabel: '小月库',
                          trackCount: 5,
                          updatedAtMs: 900,
                          coverPaths: const [],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        final genreY = tester.getBottomLeft(find.text('流派')).dy;
        final fileNameY = tester.getTopLeft(find.text('文件名')).dy;
        final appendRect = tester.getRect(
          find.byKey(const ValueKey<String>('track_action_append')),
        );
        final nextRect = tester.getRect(
          find.byKey(const ValueKey<String>('track_action_play_next')),
        );
        final shareRect = tester.getRect(
          find.byKey(const ValueKey<String>('track_action_share')),
        );
        final addPlRect = tester.getRect(
          find.byKey(const ValueKey<String>('track_action_add_playlist')),
        );
        final deleteRect = tester.getRect(
          find.byKey(const ValueKey<String>('track_action_delete')),
        );

        // Strictly positioned between Genre and Filename
        expect(appendRect.top, greaterThan(genreY));
        expect(deleteRect.bottom, lessThan(fileNameY));
        // Genuine 2-2-1 row layout
        expect(appendRect.center.dy, closeTo(nextRect.center.dy, 2.0));
        expect(shareRect.center.dy, closeTo(addPlRect.center.dy, 2.0));
        expect(deleteRect.width, greaterThan(appendRect.width * 1.6));

        // Tapping Add to Playlist shows internal playlists only (not external)
        await tester.tap(
          find.byKey(const ValueKey<String>('track_action_add_playlist')),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('添加到播放列表'), findsOneWidget);
        expect(find.text('我的私藏'), findsOneWidget);
        expect(find.text('外部歌单'), findsNothing);
        expect(find.text('新建并添加'), findsOneWidget);
      },
    );

    testWidgets(
      'Create/Import & Internal Playlist detail overlays expose required actions (W34 #7)',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    WindChimeCreatePlaylistOverlay(
                      visible: true,
                      onClose: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey<String>('create_playlist_input')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('confirm_create_playlist_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('import_playlist_button')),
          findsOneWidget,
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    WindChimePlaylistDetailOverlay(
                      playlist: PlaylistSummaryDto(
                        id: 11,
                        name: '深夜歌单',
                        kind: PlaylistKindDto.internal,
                        trackCount: 8,
                        updatedAtMs: 2000,
                        coverPaths: const [],
                      ),
                      onClose: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('导出播放列表'), findsOneWidget);
        expect(find.text('重命名播放列表'), findsOneWidget);
        expect(find.text('删除播放列表'), findsOneWidget);
      },
    );

    test(
      'ShellNavigationNotifier opens, back-consumes, and tab-collapses Library search (W35 #5)',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final nav = container.read(shellNavigationProvider.notifier);

        nav.setPage(ShellPageIndex.library);
        nav.setLibrarySearchOpen(true);
        nav.setLibrarySearchQuery('Sakura');
        expect(container.read(shellNavigationProvider).librarySearchOpen, isTrue);
        expect(
          container.read(shellNavigationProvider).librarySearchQuery,
          'Sakura',
        );

        // Back consumes search first before popping library page
        expect(nav.consumeBack(), isTrue);
        expect(
          container.read(shellNavigationProvider).librarySearchOpen,
          isFalse,
        );
        expect(container.read(shellNavigationProvider).librarySearchQuery, '');
        expect(
          container.read(shellNavigationProvider).activePage,
          ShellPageIndex.library,
        );

        // Tapping another category tab collapses search immediately
        nav.setLibrarySearchOpen(true);
        nav.setLibrarySearchQuery('Nocturne');
        nav.selectLibraryTab(LibraryTabId.albums);
        expect(
          container.read(shellNavigationProvider).librarySearchOpen,
          isFalse,
        );
        expect(container.read(shellNavigationProvider).librarySearchQuery, '');
        expect(
          container.read(shellNavigationProvider).activeLibraryTab,
          LibraryTabId.albums,
        );
      },
    );

    testWidgets(
      'Library search button expands to capsule and switches to Page 0; search card displays source badges (W35 #5)',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: const Scaffold(body: WindChimeLibraryPage()),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        final searchBtn = find.byKey(
          const ValueKey<String>('library_search_button'),
        );
        expect(searchBtn, findsOneWidget);

        await tester.tap(searchBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(container.read(shellNavigationProvider).librarySearchOpen, isTrue);
        expect(
          find.byKey(const ValueKey<String>('library_search_input')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('library_page_0_search')),
          findsOneWidget,
        );

        // Tapping a category tab collapses search capsule back to icon
        await tester.tap(find.text('所有歌曲'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          container.read(shellNavigationProvider).librarySearchOpen,
          isFalse,
        );
        expect(searchBtn, findsOneWidget);

        // Verify grouped search card renders top-left mode + top-right "来自 <name>" + actual
        // matched song rows (NOT group rows!), and tapping 3-dot detail NEVER triggers play!
        final sampleTrack = TrackSummaryDto(
          id: 1,
          title: 'Sakura Song',
          artistDisplay: 'Artist',
          albumName: 'Sakura LP',
          format: AudioFormatDto.flac,
          qualityBadge: QualityBadgeDto.hiRes,
          sampleRateHz: 96000,
          bitDepth: 24,
          bitrateBps: 2000000,
          durationMs: BigInt.from(200000),
          isFavorite: false,
        );
        int playCount = 0;
        TrackFilterDto? playedFilter;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: WindChimeLibrarySearchCard(
                  onPlayTrackForTest: (_, filter) {
                    playCount++;
                    playedFilter = filter;
                  },
                  initialResultForTest: GroupedSearchResultDto(
                    query: 'Sakura',
                    tracks: [sampleTrack],
                    playlists: [
                      SearchGroupMatchDto(
                        id: '10',
                        title: 'Sakura List',
                        trackCount: 4,
                        firstTrackId: 1,
                        matchedTracks: [sampleTrack],
                      ),
                    ],
                    albums: [
                      SearchGroupMatchDto(
                        id: 'Sakura LP',
                        title: 'Sakura LP',
                        trackCount: 8,
                        firstTrackId: 1,
                        matchedTracks: [sampleTrack],
                      ),
                    ],
                    artists: const [],
                    albumArtists: [
                      SearchGroupMatchDto(
                        id: 'Sakura AA',
                        title: 'Sakura AA',
                        trackCount: 2,
                        firstTrackId: 1,
                        matchedTracks: [sampleTrack],
                      ),
                    ],
                    genres: const [],
                    folders: const [],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('所有歌曲'), findsOneWidget);
        expect(find.text('来自 所有歌曲'), findsOneWidget);
        expect(find.text('播放列表'), findsOneWidget);
        expect(find.text('来自 Sakura List'), findsOneWidget);
        expect(find.text('专辑'), findsOneWidget);
        expect(find.text('来自 Sakura LP'), findsOneWidget);
        expect(find.text('Sakura Song'), findsAtLeastNWidgets(3));

        // Tap trailing 3-dot detail button -> opens trackDetail with ZERO play invocations!
        container.read(shellNavigationProvider.notifier).setLibrarySearchOpen(true);
        await tester.tap(
          find.byKey(const ValueKey<String>('search_track_detail_1')).first,
        );
        await tester.pump();
        expect(playCount, 0);
        expect(
          container.read(shellNavigationProvider).activeModal,
          ActiveModalKind.trackDetail,
        );
        expect(container.read(shellNavigationProvider).detailTrackId, 1);
        container.read(shellNavigationProvider.notifier).closeModal();
        await tester.pump();

        // Tap track title in "所有歌曲" -> fires play cleanly once
        await tester.tap(find.text('Sakura Song').first);
        await tester.pump();
        expect(playCount, 1);
        expect(playedFilter, const TrackFilterDto.all());
      },
    );

    test(
      'Clean etched theme omits white text halos, auto-accent falls back on default CD & monochrome covers, and fontDisplayMode overrides polarity (W36/W40)',
      () async {
        final stdLight = WindChimeGlassTheme.fromState(isLightCover: true);
        final hcLight = WindChimeGlassTheme.fromState(
          isLightCover: true,
          isHighContrastCover: true,
        );
        expect(hcLight.adaptiveTextShadows, isEmpty);
        expect(stdLight.adaptiveTextShadows, isEmpty);
        expect(
          WindChimeGlassTheme.fromState(isLightCover: true),
          equals(stdLight),
        );

        final hcDark = WindChimeGlassTheme.fromState(
          isLightCover: false,
          isHighContrastCover: true,
        );
        expect(hcDark.adaptiveTextShadows, isEmpty);

        const userAccent = kWindChimeSakuraPink;
        const vibrantTeal = 0xFF14B8A6;
        final palette = CoverPaletteDto(
          coverHash: 'abc',
          thumbPath: '/cache/thumb/abc.webp',
          mediumPath: '/cache/medium/abc.webp',
          avgLuma: 140,
          isLight: true,
          isHighContrast: true,
          lumaStd: 78.5,
          topLuma: 210,
          bottomLuma: 40,
          primaryColorArgb: 0xFF888888,
          dominantColorsArgb: Uint32List.fromList(const [
            0xFF888888,
            vibrantTeal,
            0xFF999999,
          ]),
        );

        // Fallback to userAccent when disabled, on default CD artwork, or on monochrome B&W covers
        final monoPalette = CoverPaletteDto(
          coverHash: 'mono',
          thumbPath: '/cache/thumb/mono.webp',
          mediumPath: '/cache/medium/mono.webp',
          avgLuma: 170,
          isLight: true,
          isHighContrast: true,
          lumaStd: 82.0,
          topLuma: 230,
          bottomLuma: 35,
          primaryColorArgb: 0xFFA8A8A8,
          dominantColorsArgb: Uint32List.fromList(const [
            0xFFA8A8A8,
            0xFF202020,
            0xFFE5E5E5,
          ]),
        );
        expect(
          resolveCoverAutoAccentColor(
            userAccent: userAccent,
            accentFromCover: true,
            hasCustomCover: true,
            palette: monoPalette,
            isLightCover: true,
          ),
          userAccent,
        );
        expect(
          resolveCoverAutoAccentColor(
            userAccent: userAccent,
            accentFromCover: false,
            hasCustomCover: true,
            palette: palette,
            isLightCover: true,
          ),
          userAccent,
        );
        expect(
          resolveCoverAutoAccentColor(
            userAccent: userAccent,
            accentFromCover: true,
            hasCustomCover: false,
            palette: palette,
            isLightCover: true,
          ),
          userAccent,
        );
        // Picks vibrant teal when enabled with real cover
        final picked = resolveCoverAutoAccentColor(
          userAccent: userAccent,
          accentFromCover: true,
          hasCustomCover: true,
          palette: palette,
          isLightCover: true,
        );
        expect(picked.toARGB32(), isNot(userAccent.toARGB32()));
        expect(HSLColor.fromColor(picked).hue, closeTo(173.0, 4.0));

        // UiPrefsNotifier hydration & windChimeGlassThemeProvider polarity overrides
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
          SettingEntryDto(key: 'ui.font_display_mode', value: 'light'),
          SettingEntryDto(key: 'ui.accent_from_cover', value: 'true'),
        ]);
        expect(container.read(uiPrefsProvider).fontDisplayMode, FontDisplayMode.light);
        expect(container.read(uiPrefsProvider).accentFromCover, isTrue);
        // Forced light text -> dark cover theme polarity (isLightCover == false)
        expect(container.read(windChimeGlassThemeProvider).isLightCover, isFalse);

        await container
            .read(uiPrefsProvider.notifier)
            .setFontDisplayMode(FontDisplayMode.dark);
        expect(container.read(windChimeGlassThemeProvider).isLightCover, isTrue);
      },
    );

    test(
      'formatProgressAudioBrief formats sample rate, bit depth, and truncates long device names to 10 chars (W37 #9)',
      () {
        const l10n = WindChimeL10n(WindChimeLanguage.zh);
        final brief = formatProgressAudioBrief(
          track: TrackDetailDto(
            id: 1,
            path: '/a.flac',
            fileName: 'a.flac',
            fileSize: BigInt.from(100),
            contentFingerprint: 'fp',
            title: 'A',
            artistDisplay: 'Artist',
            artists: const ['Artist'],
            albumName: 'Album',
            albumArtist: 'Artist',
            genre: 'Pop',
            format: AudioFormatDto.flac,
            codec: 'flac',
            qualityBadge: QualityBadgeDto.hiRes,
            channels: 2,
            sampleRateHz: 44100,
            bitDepth: 32,
            bitrateBps: 1411000,
            durationMs: BigInt.from(200000),
            isFavorite: false,
            playCount: BigInt.zero,
          ),
          diagnostics: AudioDiagnosticsDto(
            activeBackend: AudioBackendKindDto.aAudio,
            preferredBackend: AudioBackendPreferenceDto.aAudio,
            sourceSampleRateHz: 44100,
            actualOutputSampleRateHz: 44100,
            resamplingActive: false,
            gaplessEnabled: true,
            fadeEnabled: false,
            fadeDurationMs: 250,
            bufferPreset: AudioBufferPresetDto.balanced,
            customBufferMs: 80,
            srcMode: AudioSrcModeDto.disabled,
            shuffleKeepCurrentFirst: false,
            xrunCount: BigInt.zero,
          ),
          route: const AudioOutputRouteInfo(
            deviceName: 'MoondropMIAD01HiFi',
            kind: AudioOutputRouteKind.usbSystem,
          ),
          l10n: l10n,
        );
        expect(brief, '44.1kHz 32bit >>> MoondropMI…');
      },
    );

    testWidgets(
      'Progress bar supports hybrid/relative/absolute drag modes, 350ms long-press pipeline, and 4-stage modal (W37 #9)',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        int? committed;
        int longPressCount = 0;

        Widget buildBar(ProgressDragMode mode, {int posMs = 50000}) {
          return MaterialApp(
            theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  child: WindChimeCapsuleProgressBar(
                    positionMs: posMs,
                    durationMs: 100000,
                    dragMode: mode,
                    centerLabel: '44.1kHz 32bit >>> Speaker',
                    onLongPress: () => longPressCount++,
                    onSeekCommit: (ms) => committed = ms,
                  ),
                ),
              ),
            ),
          );
        }

        // 1. Hybrid: quick tap commits absolute position (~80%)
        await tester.pumpWidget(buildBar(ProgressDragMode.hybrid));
        final rect = tester.getRect(find.byType(WindChimeCapsuleProgressBar));
        await tester.tapAt(Offset(rect.left + rect.width * 0.8, rect.center.dy));
        await tester.pump(const Duration(milliseconds: 120));
        expect(committed, closeTo(80000, 1500));

        // 2. Hybrid: stationary 380ms hold fires onLongPress without committing seek
        committed = null;
        final hold = await tester.startGesture(
          Offset(rect.left + rect.width * 0.25, rect.center.dy),
        );
        await tester.pump(const Duration(milliseconds: 380));
        await hold.up();
        await tester.pump(const Duration(milliseconds: 50));
        expect(longPressCount, 1);
        expect(committed, isNull);

        // 3. Relative drag: start at left edge (20%), drag +30% right -> lands at ~80% (50% + 30%)
        committed = null;
        final drag = await tester.startGesture(
          Offset(rect.left + rect.width * 0.2, rect.center.dy),
        );
        await tester.pump(const Duration(milliseconds: 40));
        await drag.moveBy(Offset(rect.width * 0.3, 0));
        await tester.pump(const Duration(milliseconds: 40));
        await drag.up();
        await tester.pump(const Duration(milliseconds: 50));
        expect(committed, closeTo(80000, 2000));

        // 4. PowerAmp 4-stage pipeline modal renders all 4 stages
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: WindChimeAudioPipelineModal(
                  overrideDiagnosticsForTest: AudioDiagnosticsDto(
                    activeBackend: AudioBackendKindDto.aAudio,
                    preferredBackend: AudioBackendPreferenceDto.aAudio,
                    sourceSampleRateHz: 96000,
                    actualOutputSampleRateHz: 96000,
                    resamplingActive: false,
                    gaplessEnabled: true,
                    fadeEnabled: true,
                    fadeDurationMs: 250,
                    bufferPreset: AudioBufferPresetDto.balanced,
                    customBufferMs: 80,
                    srcMode: AudioSrcModeDto.disabled,
                    shuffleKeepCurrentFirst: false,
                    xrunCount: BigInt.zero,
                  ),
                  overrideRouteForTest: const AudioOutputRouteInfo(
                    deviceName: 'WH-1000XM5',
                    kind: AudioOutputRouteKind.bluetooth,
                    bluetoothCodec: 'LDAC',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('音频'), findsOneWidget);
        expect(find.text('音轨'), findsOneWidget);
        expect(find.text('输出接口'), findsOneWidget);
        expect(find.text('硬件输出'), findsOneWidget);
        expect(find.textContaining('LDAC'), findsOneWidget);
      },
    );

    testWidgets(
      'Settings 5-section overhaul, flattened UI Settings->blur back stack, folder stats without TextField, audio options, and advanced backup menu (W38/W40)',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        container
            .read(shellNavigationProvider.notifier)
            .setPage(ShellPageIndex.settings);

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

        // 1. Root 5 sections + About
        expect(find.text('UI 设置'), findsOneWidget);
        expect(find.text('音频设置'), findsOneWidget);
        expect(find.text('语言 / Language'), findsOneWidget);
        expect(find.text('曲库文件夹管理'), findsOneWidget);
        expect(find.text('高级设置'), findsOneWidget);
        expect(find.text('关于铃音'), findsOneWidget);

        // 2. Flattened UI 设置 -> 调节背景模糊 -> Back unwind (W40 #9)
        await tester.tap(find.text('UI 设置'));
        await tester.pumpAndSettle();
        expect(find.text('切换主题'), findsOneWidget);
        expect(find.text('修改主题色'), findsOneWidget);
        expect(find.text('根据歌曲封面自动配置'), findsOneWidget);
        expect(find.text('调节背景模糊'), findsOneWidget);
        expect(find.text('字体显示'), findsOneWidget);
        expect(find.text('触感震动'), findsOneWidget);

        await tester.tap(find.text('调节背景模糊'));
        await tester.pumpAndSettle();
        expect(
          container.read(shellNavigationProvider).settingsSubPage,
          SettingsSubPage.blurSlider,
        );

        expect(
          container.read(shellNavigationProvider.notifier).consumeBack(),
          isTrue,
        );
        expect(
          container.read(shellNavigationProvider).settingsSubPage,
          SettingsSubPage.uiAppearance,
        );
        expect(
          container.read(shellNavigationProvider.notifier).consumeBack(),
          isTrue,
        );
        expect(
          container.read(shellNavigationProvider).settingsSubPage,
          SettingsSubPage.root,
        );
        await tester.pumpAndSettle();

        // 3. 音频设置 controls (W40 #1 & #10)
        container
            .read(shellNavigationProvider.notifier)
            .openSettingsSubPage(SettingsSubPage.audioDiagnostics);
        await tester.pumpAndSettle();
        expect(find.text('淡出淡入设置'), findsOneWidget);
        expect(find.text('切换歌曲无间隙设置'), findsOneWidget);
        expect(find.text('打乱时将当前歌曲置顶'), findsOneWidget);
        expect(find.text('缓冲区设置'), findsOneWidget);
        expect(find.text('自定义'), findsOneWidget);
        expect(find.text('SRC 采样设置'), findsOneWidget);
        expect(find.text('禁用'), findsOneWidget);
        expect(find.text('44.1kHz'), findsOneWidget);
        expect(find.text('48kHz'), findsOneWidget);
        expect(find.text('96kHz'), findsOneWidget);
        expect(find.text('192kHz'), findsOneWidget);

        // 4. 曲库文件夹管理: launch scan toggle + NO manual TextField
        container
            .read(shellNavigationProvider.notifier)
            .openSettingsSubPage(SettingsSubPage.folderManager);
        await tester.pumpAndSettle();
        expect(find.text('打开软件执行快速扫描'), findsOneWidget);
        expect(find.text('选择本地文件夹'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);

        // 5. 高级设置: Export / Import .nwce + exact Reset subtitle
        container
            .read(shellNavigationProvider.notifier)
            .openSettingsSubPage(SettingsSubPage.softwareSettings);
        await tester.pumpAndSettle();
        expect(find.text('导出数据'), findsOneWidget);
        expect(find.text('导入数据'), findsOneWidget);
        expect(find.text('重置软件'), findsOneWidget);
        expect(find.text('将软件重置为初始状态'), findsOneWidget);
        expect(formatByteSize(1536), '1.5 KB');
        expect(formatByteSize(5 * 1024 * 1024), '5.0 MB');
      },
    );

    testWidgets(
      'PlayerCoverLyricsStage supports swipe-up & tap-cover-to-lyrics, edge return, disc-slide track swipe, and 8..32 font range (W38/W40)',
      (tester) async {
        expect(UiPrefsState.minLyricsFontSize, 8.0);
        expect(UiPrefsState.maxLyricsFontSize, 32.0);
        bool showLyrics = false;
        int? switchedDir;

        Widget buildStage({
          required bool tapToggle,
          required bool lyricsVisible,
        }) {
          return ProviderScope(
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: Center(
                  child: WindChimePlayerCoverLyricsStage(
                    width: 390,
                    height: 400,
                    contentWidth: 340,
                    coverSize: 260,
                    coverPath: null,
                    isPlaying: false,
                    trackId: 1,
                    trackSwitchDirection: 1,
                    showLyrics: lyricsVisible,
                    transitionDirection: 1,
                    tapCoverToggleLyrics: tapToggle,
                    onRequestSwitchTrack: (dir) => switchedDir = dir,
                    onRequestToggleLyrics: (next, _) => showLyrics = next,
                  ),
                ),
              ),
            ),
          );
        }

        // 1. Tap cover toggles lyrics ON when enabled
        await tester.pumpWidget(
          buildStage(tapToggle: true, lyricsVisible: false),
        );
        await tester.tap(find.byKey(const ValueKey<String>('player_cover_layer')));
        await tester.pump();
        expect(showLyrics, isTrue);

        // 2. Swipe UP on cover toggles lyrics ON even when tapToggle is disabled
        showLyrics = false;
        await tester.pumpWidget(
          buildStage(tapToggle: false, lyricsVisible: false),
        );
        await tester.drag(
          find.byKey(const ValueKey<String>('player_cover_lyrics_gesture_zone')),
          const Offset(0, -100),
        );
        await tester.pumpAndSettle();
        expect(showLyrics, isTrue);

        // 3. Horizontal swipe left on cover switches track (+1)
        showLyrics = false;
        switchedDir = null;
        await tester.drag(
          find.byKey(const ValueKey<String>('player_cover_lyrics_gesture_zone')),
          const Offset(-120, 0),
        );
        await tester.pumpAndSettle();
        expect(switchedDir, 1);
        expect(showLyrics, isFalse);

        // 4. Inside Lyrics: horizontal swipe right switches track (-1), left edge tap returns to cover
        showLyrics = true;
        switchedDir = null;
        await tester.pumpWidget(
          buildStage(tapToggle: false, lyricsVisible: true),
        );
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const ValueKey<String>('player_cover_lyrics_gesture_zone')),
          const Offset(120, 0),
        );
        await tester.pumpAndSettle();
        expect(switchedDir, -1);

        await tester.tap(
          find.byKey(const ValueKey<String>('lyrics_edge_back_left')),
        );
        await tester.pump();
        expect(showLyrics, isFalse);
      },
    );

    test(
      'Lyrics motion prefs hydrate/clamp cleanly, staggerStep toggles sync vs cascade, and renderedModal guards morph lifecycle (W41)',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
          SettingEntryDto(key: 'ui.lyrics_anim_speed', value: '1.6'),
          SettingEntryDto(key: 'ui.lyrics_line_stagger_ms', value: '60'),
        ]);
        expect(container.read(uiPrefsProvider).lyricsAnimSpeed, closeTo(1.6, 0.001));
        expect(container.read(uiPrefsProvider).lyricsLineStaggerMs, 60);

        // Out-of-range values clamp strictly to [0.5..2.0] and [0..80]
        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
          SettingEntryDto(key: 'ui.lyrics_anim_speed', value: '9.9'),
          SettingEntryDto(key: 'ui.lyrics_line_stagger_ms', value: '-20'),
        ]);
        expect(container.read(uiPrefsProvider).lyricsAnimSpeed, 2.0);
        expect(container.read(uiPrefsProvider).lyricsLineStaggerMs, 0);

        // staggerStep == 0.0 moves rows synchronously; staggerStep > 0 cascades tiers
        final syncRow0 = computeDirectionalStaggerTransform(
          progress: 0.25,
          tierIndex: 0,
          direction: 1,
          isEntering: true,
          staggerStep: 0.0,
        );
        final syncRow4 = computeDirectionalStaggerTransform(
          progress: 0.25,
          tierIndex: 4,
          direction: 1,
          isEntering: true,
          staggerStep: 0.0,
        );
        expect(syncRow0.dx, closeTo(syncRow4.dx, 0.001));

        final flowRow0 = computeDirectionalStaggerTransform(
          progress: 0.25,
          tierIndex: 0,
          direction: 1,
          isEntering: true,
          staggerStep: 0.07,
        );
        final flowRow4 = computeDirectionalStaggerTransform(
          progress: 0.25,
          tierIndex: 4,
          direction: 1,
          isEntering: true,
          staggerStep: 0.07,
        );
        expect(flowRow4.dx, greaterThan(flowRow0.dx));

        // renderedModal stays active across closeModal() until reverse morph completes
        final nav = container.read(shellNavigationProvider.notifier);
        nav.openModal(
          ActiveModalKind.audioPipeline,
          originRect: const Rect.fromLTWH(20, 680, 320, 25),
        );
        expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.audioPipeline);
        expect(container.read(shellNavigationProvider).renderedModal, ActiveModalKind.audioPipeline);
        nav.closeModal();
        expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.none);
        expect(container.read(shellNavigationProvider).renderedModal, ActiveModalKind.audioPipeline);
        nav.setRenderedModal(ActiveModalKind.none);
        expect(container.read(shellNavigationProvider).renderedModal, ActiveModalKind.none);

        // W43: Create Playlist & Playlist Detail overlays are consumed by Back gesture!
        nav.setPage(ShellPageIndex.library);
        nav.selectLibraryTab(LibraryTabId.playlists);
        nav.openCreatePlaylistModal();
        expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.createPlaylist);
        expect(nav.consumeBack(), isTrue);
        expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.none);
        expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.library);

        nav.openPlaylistDetailModal(
          const PlaylistSummaryDto(
            id: 7,
            name: 'My Mix',
            kind: PlaylistKindDto.internal,
            trackCount: 3,
            updatedAtMs: 0,
            coverPaths: [],
          ),
        );
        expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.playlistDetail);
        expect(container.read(shellNavigationProvider).playlistRenaming, isFalse);

        // Entering Rename steps Back up to Detail Menu first, NOT straight out to Playlists!
        nav.setPlaylistRenaming(true);
        expect(container.read(shellNavigationProvider).playlistRenaming, isTrue);
        expect(nav.consumeBack(), isTrue);
        expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.playlistDetail);
        expect(container.read(shellNavigationProvider).playlistRenaming, isFalse);
        expect(container.read(shellNavigationProvider).selectedPlaylist?.id, 7);

        // Second Back closes Playlist Detail cleanly back to Playlists list.
        expect(nav.consumeBack(), isTrue);
        expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.none);
        expect(container.read(shellNavigationProvider).selectedPlaylist, isNull);
      },
    );

    testWidgets(
      'AudioPipeline reverse jelly morph completes 1.0 -> 0.0 without clamp ArgumentError',
      (tester) async {
        final ctrl = AnimationController(
          vsync: tester,
          duration: const Duration(milliseconds: 300),
          reverseDuration: const Duration(milliseconds: 240),
          value: 1.0,
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildWindChimeThemeData(WindChimeGlassTheme.fromState()),
              home: Scaffold(
                body: SizedBox(
                  width: 390,
                  height: 844,
                  child: WindChimeAudioPipelineModal(
                    animation: ctrl,
                    originRect: const Rect.fromLTWH(20, 720, 350, 25),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Step across every ~16ms frame during reverse (including rev 0.45..0.95 jelly overshoot)
        ctrl.reverse();
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.takeException(), isNull);
        }
        expect(ctrl.status, AnimationStatus.dismissed);
      },
    );

    test(
      'computePlayerHeaderLayout adapts to artist length & screen width with zero jelly overlap and tablet caps',
      () {
        const sleepReserved = 50.0;
        const widths = [280.0, 324.0, 353.0, 387.0, 520.0];
        const artistLens = [62.0, 128.0, 185.0, 320.0];

        for (final cw in widths) {
          for (final aLen in artistLens) {
            final collapsed = computePlayerHeaderLayout(
              contentWidth: cw,
              naturalTitlePillWidth: 260.0,
              naturalArtistPillWidth: aLen,
              volumeExpanded: false,
            );
            final expanded = computePlayerHeaderLayout(
              contentWidth: cw,
              naturalTitlePillWidth: 260.0,
              naturalArtistPillWidth: aLen,
              volumeExpanded: true,
            );

            // Never exceed tablet caps or collapse below usable floors
            expect(collapsed.titleMaxWidth, inInclusiveRange(190.0, 320.0));
            expect(collapsed.titleMaxWidth, lessThanOrEqualTo(cw));
            expect(collapsed.artistMaxWidth, lessThanOrEqualTo(260.0));
            expect(expanded.artistMaxWidth, lessThanOrEqualTo(240.0));
            expect(expanded.volumeExpandedWidth, inInclusiveRange(100.0, 180.0));

            // Strict zero-overlap invariant in collapsed state (>= 12px gap)
            expect(
              collapsed.artistMaxWidth + 12.0 + 40.0 + sleepReserved,
              lessThanOrEqualTo(cw + 0.01),
            );

            // Strict zero-overlap invariant in expanded state EVEN AT PEAK JELLY OVERSHOOT (1.08x)!
            final peakVolW =
                40.0 + (expanded.volumeExpandedWidth - 40.0) * 1.08;
            expect(
              expanded.artistMaxWidth + peakVolW + sleepReserved,
              lessThan(cw),
              reason:
                  'Overlap detected on contentWidth=$cw, artistLen=$aLen: '
                  'artist=${expanded.artistMaxWidth}, peakVol=$peakVolW',
            );
          }
        }

        // Long artist on standard phone (353dp) yields volume width so artist stays readable,
        // whereas short artist lets volume expand comfortably wider.
        final k20Short = computePlayerHeaderLayout(
          contentWidth: 353.0,
          naturalTitlePillWidth: 140.0,
          naturalArtistPillWidth: 64.0,
          volumeExpanded: true,
        );
        final k20Long = computePlayerHeaderLayout(
          contentWidth: 353.0,
          naturalTitlePillWidth: 140.0,
          naturalArtistPillWidth: 180.0,
          volumeExpanded: true,
        );
        expect(
          k20Long.volumeExpandedWidth,
          lessThan(k20Short.volumeExpandedWidth),
        );
        expect(k20Long.artistMaxWidth, greaterThanOrEqualTo(170.0));
      },
    );

    test(
      'buildWindChimeThemeData binds live systemFontFamily with sans-serif fallback & SystemFontNotifier resets cleanly',
      () async {
        final customTheme = buildWindChimeThemeData(
          WindChimeGlassTheme.fromState(),
          systemFontFamily: 'WindChimeSysFont_1',
        );
        expect(customTheme.textTheme.bodyMedium?.fontFamily, 'WindChimeSysFont_1');
        expect(customTheme.textTheme.titleLarge?.fontFamily, 'WindChimeSysFont_1');
        expect(
          customTheme.textTheme.bodyMedium?.fontFamilyFallback,
          contains('sans-serif'),
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final notifier = container.read(systemFontProvider.notifier);

        // Same signature ('default') is a no-op
        await notifier.applyPlatformFont(SystemFontInfo.systemDefault);
        expect(container.read(systemFontProvider).generation, 0);
        expect(container.read(systemFontProvider).familyName, isNull);

        // Missing file path falls back gracefully without throwing
        await notifier.applyPlatformFont(
          const SystemFontInfo(
            signature: 'missing:1',
            paths: ['/nonexistent/windchime_test_font.ttf'],
            isCustomThemeFont: true,
          ),
        );
        expect(container.read(systemFontProvider).familyName, isNull);
        expect(container.read(systemFontProvider).signature, 'missing:1');
      },
    );

    testWidgets(
      'native_ui renders pure-black official Material 3 NavigationBar with zero BackdropFilter and confirm-switch theme button',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
          SettingEntryDto(key: 'ui.theme_mode', value: 'native_ui'),
          SettingEntryDto(key: 'ui.language', value: 'zh'),
          SettingEntryDto(key: 'app.onboarding_done', value: 'true'),
        ]);

        await tester.pumpWidget(
          WindChimeApp(container: container, autoStartEngine: false),
        );
        await tester.pumpAndSettle();

        // Strictly zero BackdropFilter anywhere in native_ui!
        expect(find.byType(BackdropFilter), findsNothing);
        // Native Android Material 3 NavigationBar with 4 destinations
        expect(find.byType(NavigationBar), findsOneWidget);
        expect(find.text('列表'), findsOneWidget);
        expect(find.text('播放'), findsOneWidget);
        expect(find.text('文件浏览'), findsOneWidget);
        expect(find.text('设置'), findsOneWidget);

        // Pure black Scaffold background
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        expect(scaffold.backgroundColor, const Color(0xFF000000));

        // Navigate across Queue -> Library -> Settings -> verify Confirm Switch button
        await tester.tap(find.text('列表'));
        await tester.pumpAndSettle();
        expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.queue);
        expect(find.byType(BackdropFilter), findsNothing);

        await tester.tap(find.text('文件浏览'));
        await tester.pumpAndSettle();
        expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.library);
        expect(find.byType(BackdropFilter), findsNothing);

        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.settings);
        // Language submenu opens cleanly
        await tester.tap(find.byKey(const ValueKey<String>('native_open_language')));
        await tester.pumpAndSettle();
        expect(container.read(shellNavigationProvider).settingsSubPage, SettingsSubPage.language);
        expect(find.byKey(const ValueKey<String>('native_lang_opt_en')), findsOneWidget);
        container.read(shellNavigationProvider.notifier).consumeBack();
        await tester.pumpAndSettle();
        expect(container.read(shellNavigationProvider).settingsSubPage, SettingsSubPage.root);

        await tester.tap(find.byKey(const ValueKey<String>('native_open_ui_settings')));
        await tester.pumpAndSettle();
        // Custom accent color picker button present; tap-cover-to-lyrics switch removed
        expect(find.byKey(const ValueKey<String>('native_custom_accent_btn')), findsOneWidget);
        expect(find.text('点按封面切换歌词'), findsNothing);
        await tester.tap(find.byKey(const ValueKey<String>('native_open_theme_picker')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('native_theme_mode_fluid_ui')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('native_confirm_theme_btn')), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // Verify Player inline expanding volume bar & Back does NOT close lyrics in native_ui
        container.read(shellNavigationProvider.notifier).landOnThemeHome(ShellPageIndex.player);
        await tester.pumpAndSettle();
        container.read(shellNavigationProvider.notifier).setPlayerLyricsVisible(true);
        await tester.pumpAndSettle();
        expect(
          container.read(shellNavigationProvider.notifier).consumeBack(consumeLyricsOnBack: false),
          isFalse,
        );
        expect(container.read(shellNavigationProvider).playerLyricsVisible, isTrue);
        await tester.tap(find.byKey(const ValueKey<String>('native_player_volume_btn')));
        await tester.pumpAndSettle();
        expect(find.byType(Slider), findsWidgets);
      },
    );

    test('Phase 3 navigation home routing & Agile ambient flow preference', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final nav = container.read(shellNavigationProvider.notifier);

      nav.openSettingsSubPage(SettingsSubPage.language);
      nav.landOnThemeHome(ShellPageIndex.queue);
      expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.queue);
      expect(container.read(shellNavigationProvider).settingsSubPage, SettingsSubPage.root);

      expect(container.read(uiPrefsProvider).agilePauseAmbientOnStop, isTrue);
      await container.read(uiPrefsProvider.notifier).setAgilePauseAmbientOnStop(false);
      expect(container.read(uiPrefsProvider).agilePauseAmbientOnStop, isFalse);
      container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
        SettingEntryDto(key: 'ui.agile_pause_ambient_on_stop', value: 'true'),
      ]);
      expect(container.read(uiPrefsProvider).agilePauseAmbientOnStop, isTrue);
    });

    testWidgets(
      'agile_ui renders split dock with Queue root, icon tabs on expand, Sleep-Timer-style Player morph & 2x2 Theme Picker',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
          SettingEntryDto(key: 'ui.theme_mode', value: 'agile_ui'),
          SettingEntryDto(key: 'ui.language', value: 'zh'),
          SettingEntryDto(key: 'app.onboarding_done', value: 'true'),
        ]);

        await tester.pumpWidget(
          WindChimeApp(container: container, autoStartEngine: false),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey<String>('agile_nav_pill')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('agile_mini_disc')), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // Pull mini_disc slightly left (inward) -> expands Detail Mode & turns nav tabs into icons!
        await tester.drag(
          find.byKey(const ValueKey<String>('agile_mini_disc')),
          const Offset(-56, 0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(find.byKey(const ValueKey<String>('agile_mini_disc_info')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('agile_tab_icon_播放列表')), findsOneWidget);
        // Right Mode expanded: Title strictly to the LEFT of Circle (`[ Title | ● ]`)!
        final rightInfoX = tester.getCenter(
          find.byKey(const ValueKey<String>('agile_mini_disc_info')),
        ).dx;
        final rightDiscX = tester.getCenter(
          find.byKey(const ValueKey<String>('agile_mini_disc')),
        ).dx;
        expect(rightInfoX, lessThan(rightDiscX));

        // Tap title/artist info area in Detail Mode -> opens seamless blooming Player overlay
        await tester.tap(find.byKey(const ValueKey<String>('agile_mini_disc_info')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 560));
        expect(find.byKey(const ValueKey<String>('agile_player_close')), findsOneWidget);
        // Exposed controls directly on Player page (Timer, Lyrics, Volume, Pipeline — zero ⋮ menu!)
        expect(find.byKey(const ValueKey<String>('agile_player_timer_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('agile_player_lyrics_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('agile_player_volume_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('agile_player_pipeline_bar')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('agile_player_more')), findsNothing);

        // Collapse back to dock
        await tester.tap(find.byKey(const ValueKey<String>('agile_player_close')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byKey(const ValueKey<String>('agile_player_close')), findsNothing);

        // Push Detail Mode slightly right -> collapses back to Circle Mode (text tabs return!)
        await tester.drag(
          find.byKey(const ValueKey<String>('agile_mini_disc')),
          const Offset(56, 0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(find.byKey(const ValueKey<String>('agile_mini_disc_info_slot')), findsNothing);

        // Drag Music Circle across dock to Left side (mid-left, not edge) -> lands Left EXPANDED (`[ ● | Title ]`)!
        await tester.drag(
          find.byKey(const ValueKey<String>('agile_mini_disc')),
          const Offset(-260, 0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(find.byKey(const ValueKey<String>('agile_mini_disc_info')), findsOneWidget);
        final leftDiscX = tester.getCenter(
          find.byKey(const ValueKey<String>('agile_mini_disc')),
        ).dx;
        final leftInfoX = tester.getCenter(
          find.byKey(const ValueKey<String>('agile_mini_disc_info')),
        ).dx;
        expect(leftDiscX, lessThan(leftInfoX));

        // Push Left Expanded flush into far-left screen edge -> collapses to Left Circle Mode!
        await tester.drag(
          find.byKey(const ValueKey<String>('agile_mini_disc_info')),
          const Offset(-80, 0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(find.byKey(const ValueKey<String>('agile_mini_disc_info_slot')), findsNothing);

        // Drag Left Circle back across dock to mid-right -> lands Right EXPANDED (`[ Title | ● ]`)!
        await tester.drag(
          find.byKey(const ValueKey<String>('agile_mini_disc')),
          const Offset(260, 0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(find.byKey(const ValueKey<String>('agile_mini_disc_info')), findsOneWidget);
        expect(
          tester.getCenter(find.byKey(const ValueKey<String>('agile_mini_disc_info'))).dx,
          lessThan(tester.getCenter(find.byKey(const ValueKey<String>('agile_mini_disc'))).dx),
        );

        // Push Right Expanded flush right -> collapses back to Right Circle Mode (text tabs return!)
        await tester.drag(
          find.byKey(const ValueKey<String>('agile_mini_disc_info')),
          const Offset(80, 0),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(find.byKey(const ValueKey<String>('agile_mini_disc_info_slot')), findsNothing);

        // Switch pill tabs: 播放列表 -> 设置 -> UI 设置 -> 切换主题 2x2 子页
        await tester.tap(find.descendant(
          of: find.byKey(const ValueKey<String>('agile_nav_pill')),
          matching: find.text('播放列表'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.queue);

        await tester.tap(find.descendant(
          of: find.byKey(const ValueKey<String>('agile_nav_pill')),
          matching: find.text('设置'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.settings);
        await tester.tap(find.byKey(const ValueKey<String>('agile_settings_ui_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        await tester.tap(find.byKey(const ValueKey<String>('agile_open_theme_picker')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 360));
        expect(find.byKey(const ValueKey<String>('agile_theme_mode_fluid_ui')), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('agile_confirm_theme_btn')), findsOneWidget);
      },
    );

    testWidgets(
      'Phase 4 native_ui centers Play/Pause button symmetrically and exposes custom sleep timer H/M steppers',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
          SettingEntryDto(key: 'ui.theme_mode', value: 'native_ui'),
          SettingEntryDto(key: 'ui.language', value: 'zh'),
          SettingEntryDto(key: 'app.onboarding_done', value: 'true'),
        ]);

        await tester.pumpWidget(
          WindChimeApp(container: container, autoStartEngine: false),
        );
        await tester.pumpAndSettle();

        container
            .read(shellNavigationProvider.notifier)
            .landOnThemeHome(ShellPageIndex.player);
        await tester.pumpAndSettle();

        final playFinder = find.byKey(
          const ValueKey<String>('native_player_play_btn'),
        );
        expect(playFinder, findsOneWidget);
        final playCenter = tester.getCenter(playFinder);
        // Full 412px viewport center = 206.0px (with symmetric horizontal padding -> Play sits dead-center!)
        expect((playCenter.dx - 206.0).abs(), lessThanOrEqualTo(1.0));

        // Open sleep timer sheet -> verify custom H/M steppers exist and respond
        await tester.tap(find.byIcon(Icons.timer_outlined));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('native_timer_custom_box')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('native_timer_hour_plus')),
        );
        await tester.pump();
        expect(find.text('01 时'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('native_timer_min_plus')),
        );
        await tester.pump();
        expect(find.text('31 分'), findsOneWidget);
      },
    );

    testWidgets(
      'Phase 4 agile_ui circular cover morphs into Apple Music lyrics mode with locked bottom capsule and edge return',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const [
          SettingEntryDto(key: 'ui.theme_mode', value: 'agile_ui'),
          SettingEntryDto(key: 'ui.language', value: 'zh'),
          SettingEntryDto(key: 'app.onboarding_done', value: 'true'),
        ]);

        await tester.pumpWidget(
          WindChimeApp(container: container, autoStartEngine: false),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // Open Player overlay
        await tester.tap(find.byKey(const ValueKey<String>('agile_mini_disc')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 520));

        // Default Mode renders circular album cover (`ClipOval`)
        final coverFinder = find.byKey(const ValueKey<String>('agile_cover_box'));
        expect(coverFinder, findsOneWidget);
        expect(
          find.descendant(of: coverFinder, matching: find.byType(ClipOval)),
          findsWidgets,
        );

        // Tap Lyrics button -> 1-shot morph into Apple Music Lyrics Mode with bottom expanded capsule
        await tester.tap(
          find.byKey(const ValueKey<String>('agile_player_lyrics_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 520));

        expect(
          find.byKey(const ValueKey<String>('agile_apple_lyrics_pane')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('agile_lyrics_disc_info')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('agile_lyrics_left_edge')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('agile_lyrics_right_edge')),
          findsOneWidget,
        );

        // Tap left edge zone -> returns smoothly back to Default Mode
        await tester.tap(
          find.byKey(const ValueKey<String>('agile_lyrics_left_edge')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 480));
        expect(
          find.byKey(const ValueKey<String>('agile_cover_box')),
          findsOneWidget,
        );

        // Pull DOWN directly on the circular cover -> stays mounted mid-drag & enters Lyrics Mode!
        await tester.drag(
          find.byKey(const ValueKey<String>('agile_cover_box')),
          const Offset(0, 170),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 480));
        expect(
          find.byKey(const ValueKey<String>('agile_apple_lyrics_pane')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('agile_lyrics_disc_info')),
          findsOneWidget,
        );
        // Right Mode lyrics capsule: Title strictly LEFT of Circle (`[ Title | ● ]`)!
        expect(
          tester.getCenter(find.byKey(const ValueKey<String>('agile_lyrics_disc_info'))).dx,
          lessThan(tester.getCenter(find.byKey(const ValueKey<String>('agile_lyrics_disc'))).dx),
        );
      },
    );

    testWidgets(
      'Phase 4 AgileSpringScrollController stays bounded & orderly during rapid oscillating scroll impulses',
      (tester) async {
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);
        late AgileSpringScrollController spring;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => _SpringTestHarness(
                  scrollController: scrollCtrl,
                  onCreated: (c) => spring = c,
                ),
              ),
            ),
          ),
        );

        spring.setAnchorIndex(0);
        // Simulate rapid erratic back-and-forth dragging across the list
        for (int i = 0; i < 8; i++) {
          final dy = i.isEven ? 18.0 : -18.0;
          spring.handleNotification(
            ScrollUpdateNotification(
              metrics: FixedScrollMetrics(
                minScrollExtent: 0,
                maxScrollExtent: 1000,
                pixels: 100 + dy,
                viewportDimension: 400,
                axisDirection: AxisDirection.down,
                devicePixelRatio: 1.0,
              ),
              context: tester.element(find.byType(Scaffold)),
              scrollDelta: dy,
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
          for (int k = 1; k <= AgileSpringScrollController.kChainDepth; k++) {
            expect(spring.offsetForIndex(k).abs(), lessThanOrEqualTo(7.501));
            expect(
              (spring.offsetForIndex(k) - spring.offsetForIndex(k - 1)).abs(),
              lessThanOrEqualTo(2.201),
            );
          }
        }

        // Simulate ~800ms of 60Hz frames so the critically damped chain settles cleanly to 0
        for (int f = 0; f < 50; f++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        for (int k = 0; k <= AgileSpringScrollController.kChainDepth; k++) {
          expect(spring.offsetForIndex(k).abs(), lessThan(0.05));
        }
      },
    );
  });
}

class _SpringTestHarness extends StatefulWidget {
  const _SpringTestHarness({
    required this.scrollController,
    required this.onCreated,
  });

  final ScrollController scrollController;
  final ValueChanged<AgileSpringScrollController> onCreated;

  @override
  State<_SpringTestHarness> createState() => _SpringTestHarnessState();
}

class _SpringTestHarnessState extends State<_SpringTestHarness>
    with SingleTickerProviderStateMixin {
  late final AgileSpringScrollController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AgileSpringScrollController(
      vsync: this,
      scrollController: widget.scrollController,
    );
    widget.onCreated(_ctrl);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
