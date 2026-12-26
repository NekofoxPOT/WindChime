import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/platform_bridge.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_copywriting.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_l10n.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/capsule_progress_bar.dart';
import 'package:windchime/app/widgets/frosted_backdrop_host.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/glass_scrollbar.dart';
import 'package:windchime/app/widgets/glass_toggle.dart';
import 'package:windchime/app/widgets/marquee_text.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/features/player/player_page.dart';
import 'package:windchime/features/player/sleep_timer_modal.dart';
import 'package:windchime/features/settings/settings_page.dart';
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

    test(
      'WindChimeCapsuleLiquidPainter.buildLiquidPath stays strictly bounded with zero negative-X protrusion',
      () {
        for (final size in const [Size(320, 25), Size(150, 40)]) {
          expect(
            WindChimeCapsuleLiquidPainter.buildLiquidPath(size, 0.0),
            isNull,
          );
          for (final ratio in const [0.005, 0.02, 0.08, 0.20, 0.50, 1.0]) {
            final path = WindChimeCapsuleLiquidPainter.buildLiquidPath(
              size,
              ratio,
            );
            expect(path, isNotNull);
            final expectedRight = size.width * ratio;
            double minX = double.infinity;
            double maxX = double.negativeInfinity;
            double minY = double.infinity;
            double maxY = double.negativeInfinity;
            for (final metric in path!.computeMetrics()) {
              for (int i = 0; i <= 64; i++) {
                final pos = metric
                    .getTangentForOffset(metric.length * (i / 64.0))
                    ?.position;
                if (pos == null) continue;
                if (pos.dx < minX) minX = pos.dx;
                if (pos.dx > maxX) maxX = pos.dx;
                if (pos.dy < minY) minY = pos.dy;
                if (pos.dy > maxY) maxY = pos.dy;
              }
            }
            expect(minX, greaterThanOrEqualTo(-1e-3));
            expect(minY, greaterThanOrEqualTo(-1e-3));
            expect(maxX, lessThanOrEqualTo(size.width + 1e-3));
            expect(maxY, lessThanOrEqualTo(size.height + 1e-3));
            expect(maxX, closeTo(expectedRight, 0.5));
          }
        }
      },
    );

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

      const zh = WindChimeL10n(WindChimeLanguage.zh);
      const en = WindChimeL10n(WindChimeLanguage.en);
      expect(
        zh.messageForToast(
          const ToastEvent(
            code: ToastCodeDto.trackLoadFailedSkipping,
            detail: 'file_not_found_skip',
          ),
        ),
        '找不到歌曲文件了 (੭ ᐕ)੭？ 3s后切换下一首.',
      );
      expect(
        zh.messageForToast(
          const ToastEvent(
            code: ToastCodeDto.trackLoadFailedSkipping,
            detail: 'file_not_found_retry',
          ),
        ),
        '找不到歌曲文件了 (੭ ᐕ)੭？ 3s后重试.',
      );
      expect(
        zh.messageForToast(
          const ToastEvent(
            code: ToastCodeDto.trackLoadFailedSkipping,
            detail: 'file_not_found_stop',
          ),
        ),
        '找不到歌曲文件了 (੭ ᐕ)੭？ 已暂停播放.',
      );
      expect(
        zh.messageForToast(
          const ToastEvent(
            code: ToastCodeDto.trackLoadFailedSkipping,
            detail: 'load_failed_retry',
          ),
        ),
        '歌曲加载失败了 (੭ ᐕ)੭？ 3s后重试.',
      );
      expect(
        zh.messageForToast(
          const ToastEvent(
            code: ToastCodeDto.trackLoadFailedSkipping,
            detail: 'load_failed_stop',
          ),
        ),
        '歌曲加载失败了 (੭ ᐕ)੭？ 已暂停播放.',
      );
      expect(
        en.messageForToast(
          const ToastEvent(
            code: ToastCodeDto.trackLoadFailedSkipping,
            detail: 'file_not_found_skip',
          ),
        ),
        'Audio file not found (੭ ᐕ)੭? Skipping in 3s.',
      );
      expect(
        en.messageForToast(
          const ToastEvent(
            code: ToastCodeDto.trackLoadFailedSkipping,
            detail: 'file_not_found_stop',
          ),
        ),
        'Audio file not found (੭ ᐕ)੭? Playback paused.',
      );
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
        await tester.pumpAndSettle();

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
        await tester.pumpAndSettle();
        await tester.tap(find.text('360min'));
        await tester.pumpAndSettle();

        // Toggling stop-after-current persists cleanly into uiPrefsProvider
        expect(container.read(uiPrefsProvider).sleepStopAfterCurrent, isFalse);
        await tester.tap(find.byType(WindChimeGlassToggle));
        await tester.pumpAndSettle();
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
  });
}
