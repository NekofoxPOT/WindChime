import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/core/l10n/windchime_copywriting.dart';
import 'package:windchime/app/windchime_app.dart';

void main() {
  group('12-State Hierarchical Back Gesture Stack & Taskbar Modes', () {
    test('Consumes all nested states strictly top-down and stops only at Page 1 root', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final nav = container.read(shellNavigationProvider.notifier);

      // Default landing: Page 1 Player -> single taskbar, root back returns false
      expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.player);
      expect(container.read(shellNavigationProvider).taskbarMode, TaskbarMode.single);
      expect(nav.consumeBack(), isFalse);

      // Build deep stack: Page 3 -> uiAppearance -> blurSlider -> colorPicker -> confirmDialog
      nav.setPage(ShellPageIndex.settings);
      expect(container.read(shellNavigationProvider).taskbarMode, TaskbarMode.doubleLayer);

      nav.openSettingsSubPage(SettingsSubPage.uiAppearance);
      expect(container.read(shellNavigationProvider).taskbarMode, TaskbarMode.hidden);

      nav.openSettingsSubPage(SettingsSubPage.blurSlider);
      expect(container.read(shellNavigationProvider).taskbarMode, TaskbarMode.hidden);

      nav.openModal(ActiveModalKind.colorPicker);
      expect(nav.consumeBack(), isTrue); // 1. Closes colorPicker
      expect(container.read(shellNavigationProvider).activeModal, ActiveModalKind.none);

      expect(nav.consumeBack(), isTrue); // 2. blurSlider -> uiAppearance
      expect(container.read(shellNavigationProvider).settingsSubPage, SettingsSubPage.uiAppearance);

      expect(nav.consumeBack(), isTrue); // 3. uiAppearance -> settings root (doubleLayer restored!)
      expect(container.read(shellNavigationProvider).settingsSubPage, SettingsSubPage.root);
      expect(container.read(shellNavigationProvider).taskbarMode, TaskbarMode.doubleLayer);

      expect(nav.consumeBack(), isTrue); // 4. Settings root -> Page 1 Player
      expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.player);
      expect(container.read(shellNavigationProvider).taskbarMode, TaskbarMode.single);

      // Page 2 Library search + nested folder stack
      nav.setPage(ShellPageIndex.library);
      nav.selectLibraryTab(LibraryTabId.folders);
      nav.pushFolderPath('/music', 'music');
      nav.pushFolderPath('/music/ost', 'ost');
      nav.setLibrarySearchOpen(true);

      expect(nav.consumeBack(), isTrue); // Closes search
      expect(container.read(shellNavigationProvider).librarySearchOpen, isFalse);

      expect(nav.consumeBack(), isTrue); // Pops /music/ost -> /music
      expect(container.read(shellNavigationProvider).libraryDrillDown?.folderStack.length, 1);

      expect(nav.consumeBack(), isTrue); // Pops /music -> root folder list
      expect(container.read(shellNavigationProvider).libraryDrillDown, isNull);

      expect(nav.consumeBack(), isTrue); // Library root -> Page 1 Player
      expect(container.read(shellNavigationProvider).activePage, ShellPageIndex.player);

      // Page 1 transient volume capsule
      nav.setVolumeExpanded(true);
      expect(nav.consumeBack(), isTrue);
      expect(container.read(shellNavigationProvider).volumeCapsuleExpanded, isFalse);

      // Page 1 root -> returns false (caller sends app to background)
      expect(nav.consumeBack(), isFalse);
    });
  });

  group('Pure Native 4-Screen Liquid Glass Shell UI', () {
    testWidgets('Lands on Page 1 Player, blocks content horizontal swipe, and supports About cat easter egg', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Future<void> settleFrames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
      }

      await tester.pumpWidget(const WindChimeApp(autoStartEngine: false));
      await settleFrames();

      // Default landing is Page 1 Player showing idle Unknown Track / Unknown Artist
      expect(find.text('未知歌曲'), findsAtLeastNWidgets(1));
      expect(find.text('未知歌手'), findsOneWidget);

      // Red Line #6: horizontal swipe on content area MUST NOT change pages!
      await tester.drag(find.byType(PageView), const Offset(-260, 0));
      await settleFrames();
      expect(find.text('未知歌手'), findsOneWidget);

      // Navigate via bottom Taskbar touchstart strip to Page 3 Settings
      final navSettingsTarget = find.bySemanticsLabel('设置');
      expect(navSettingsTarget, findsOneWidget);
      await tester.tap(navSettingsTarget);
      await settleFrames();

      expect(find.text('UI 设置'), findsOneWidget);
      expect(find.text('音频设置'), findsOneWidget);
      expect(find.text('曲库文件夹管理'), findsOneWidget);
      expect(find.text('高级设置'), findsOneWidget);
      expect(find.text('关于铃音'), findsOneWidget);
      expect(find.text(WindChimeCopy.appVersion), findsOneWidget);
      expect(find.text('手势交互小课堂'), findsNothing);

      // Trigger About Easter Egg: entering About MUST NOT prematurely flip `关于铃音`
      // into kaomoji while the root page is still sliding away; it appears ONLY upon returning!
      await tester.tap(find.text('关于铃音'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text(WindChimeCopy.menuAboutEasterEgg), findsNothing);
      await settleFrames();
      expect(find.text(WindChimeCopy.asciiCat), findsOneWidget);
      expect(find.text(WindChimeCopy.pageAboutSlogan), findsOneWidget);
      expect(find.text('铃音'), findsOneWidget);
      expect(find.text('笙尘 x 洛铃 共同制作'), findsOneWidget);
      expect(find.text('加入唠嗑组织'), findsOneWidget);
      expect(find.text('访问项目地址'), findsOneWidget);
      expect(find.text('讨点吃的'), findsOneWidget);

      // Verify `讨点吃的` confirm dialog shows exact copy + save.jpg image
      await tester.ensureVisible(find.text('讨点吃的'));
      await settleFrames();
      await tester.tap(find.text('讨点吃的'));
      await settleFrames();
      expect(find.text('还没买乞讨碗，先把钱留给自己。'), findsOneWidget);
      await tester.tap(find.text('确认'));
      await settleFrames();

      // Return to Settings root -> menu label stays `ヽ(=^･ω･^=)丿` until leaving Settings!
      await tester.tap(find.bySemanticsLabel('返回'));
      await settleFrames();
      expect(find.text(WindChimeCopy.menuAboutEasterEgg), findsOneWidget);

      // Switch language via dedicated Language submenu (Global #1)
      await tester.tap(find.text('语言 / Language'));
      await settleFrames();
      await tester.tap(find.text('English'));
      await settleFrames();
      await tester.tap(find.bySemanticsLabel('Back'));
      await settleFrames();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('UI Settings'), findsOneWidget);
      expect(find.text('Advanced Settings'), findsOneWidget);

      await tester.tap(find.text(WindChimeCopy.menuAboutEasterEgg));
      await settleFrames();
      expect(
        find.text('Build with "Nekofox POT" and "Nekofox LIN"'),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Back'));
      await settleFrames();

      // Switch back to Chinese before navigating to Page 2 Library (Global #1 keeps both labels!)
      await tester.tap(find.text('Language / 语言'));
      await settleFrames();
      await tester.tap(find.text('中文'));
      await settleFrames();
      await tester.tap(find.bySemanticsLabel('返回'));
      await settleFrames();
      await settleFrames();

      // Switch to Page 2 Library -> verify tabs, staggered 4-dot menu (`列表选项` + `快速扫描`), Search shielded
      await tester.tap(find.bySemanticsLabel('曲库'));
      await settleFrames();
      expect(find.text('所有歌曲'), findsOneWidget);
      expect(find.bySemanticsLabel('分类栏设置'), findsOneWidget);
      expect(find.bySemanticsLabel('搜索歌曲'), findsNothing);

      await tester.tap(find.bySemanticsLabel('分类栏设置'));
      await settleFrames();
      expect(find.text('列表选项'), findsOneWidget);
      expect(find.text('快速扫描'), findsOneWidget);
    });

    testWidgets(
      'First launch pre-booted with onboarding renders Welcome immediately on Frame 1 without flashing Player',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // Simulate `main()` pre-bootstrap on fresh install (empty settings -> onboarding open)
        final container = ProviderContainer();
        addTearDown(container.dispose);
        container.read(uiPrefsProvider.notifier).hydrateFromSettings(const []);
        expect(container.read(uiPrefsProvider).onboardingDone, isFalse);
        container
            .read(shellNavigationProvider.notifier)
            .openModal(ActiveModalKind.onboarding);

        await tester.pumpWidget(
          WindChimeApp(container: container, autoStartEngine: false),
        );
        // Frame 1 (zero animation frames pumped yet!): Onboarding is ALREADY at full opacity 1.0!
        expect(find.text('欢迎'), findsOneWidget);
        final modalOpacity = tester.widget<Opacity>(
          find
              .ancestor(
                of: find.text('欢迎'),
                matching: find.byType(Opacity),
              )
              .first,
        );
        expect(modalOpacity.opacity, 1.0);
        expect(
          container.read(shellNavigationProvider).taskbarMode,
          TaskbarMode.hidden,
        );
      },
    );
  });
}
