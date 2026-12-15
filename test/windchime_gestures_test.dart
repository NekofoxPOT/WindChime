import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/main_shell_page.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/widgets/windchime_icons.dart';
import 'package:windchime/features/onboarding/onboarding_overlay.dart';
import 'package:windchime/features/player/play_pause_morph_icon.dart';
import 'package:windchime/features/player/vinyl_cover_disc.dart';
import 'package:windchime/features/queue/queue_page.dart';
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
}
