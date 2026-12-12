import 'dart:io';
import 'dart:ui' as ui;

import 'package:kineo/core/cloud/baidu_drive.dart';
import 'package:kineo/core/cloud/pan_resolver.dart';
import 'package:kineo/core/cloud/quark_drive.dart';
import 'package:kineo/core/metadata/media_meta_service.dart';
import 'package:kineo/core/models/media_meta.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/douban_discovery_engine.dart';
import 'package:kineo/core/sources/pan_site_engine.dart';
import 'package:kineo/core/sources/pinyin_suggest_service.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/http_client.dart';
import 'package:kineo/core/utils/title_cleaner.dart';
import 'package:kineo/main.dart';
import 'package:kineo/ui/pages/browse_page.dart';
import 'package:kineo/ui/pages/detail_page.dart';
import 'package:kineo/ui/pages/home_page.dart';
import 'package:kineo/ui/pages/search_page.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/shell/kineo_shell.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/poster_card.dart';
import 'package:kineo/ui/widgets/tv_focusable.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OfflineCmsEngine extends CmsSourceEngine {
  @override
  Future<HomePageData> fetchHome(SiteConfig site) async => const HomePageData();

  @override
  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
  }) async =>
      const [];
}

class _OfflineDoubanEngine extends DoubanDiscoveryEngine {
  _OfflineDoubanEngine(this.items);

  final List<VodItem> items;

  @override
  Future<List<VodItem>> fetchCategory(
    String collectionId, {
    int page = 1,
    int pageSize = 20,
    BrowseFilterSelection? filters,
  }) async {
    if (page > 1) return const [];
    return items
        .map(
          (e) => VodItem(
            id: '${collectionId}_${e.id}',
            siteKey: e.siteKey,
            siteName: e.siteName,
            title: '$collectionId-${e.title}',
            remarks: e.remarks,
            score: e.score,
            year: e.year,
          ),
        )
        .toList();
  }
}

Future<({Directory tempDir, StorageService storage, SourceManager manager})>
    _createSeededTvEnv(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final tempDir = Directory.systemTemp.createTempSync('kineo_tv_test_');

  final result = await tester.runAsync(() async {
    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    await storage.setDoubanScrapeEnabled(false);

    // Seed one playable site so tapping a Douban discovery card navigates
    // directly into SearchPage instead of showing the "no sites" prompt dialog.
    await storage.saveSites(const [
      SiteConfig(
        key: 'test_cms',
        name: '测试极速站',
        type: SiteType.cmsJson,
        apiUrl: 'https://example.invalid/api.php/provide/vod/',
      ),
    ]);
    await storage.setActiveSiteKey(DoubanDiscoveryEngine.siteKey);

    final sampleItems = List<VodItem>.generate(
      10,
      (i) => VodItem(
        id: 'db_$i',
        siteKey: DoubanDiscoveryEngine.siteKey,
        siteName: '豆瓣热播',
        title: '豆瓣热片 ${i + 1}',
        remarks: 'HD',
        score: '8.${i % 9}',
        year: '2025',
      ),
    );
    await storage.writeHomeSnapshot(
      DoubanDiscoveryEngine.siteKey,
      HomePageData(
        categories: const [
          VodCategory(typeId: 'movie', typeName: '热播电影'),
          VodCategory(typeId: 'tv', typeName: '热播剧集'),
          VodCategory(typeId: 'anime', typeName: '热门动漫'),
        ],
        items: sampleItems,
      ),
    );

    final manager = SourceManager(
      storage: storage,
      cmsEngine: _OfflineCmsEngine(),
      doubanDiscoveryEngine: _OfflineDoubanEngine(sampleItems),
    );
    await manager.init();
    return (tempDir: tempDir, storage: storage, manager: manager);
  });

  return result!;
}

double _railWidth(WidgetTester tester) {
  final railFinder = find.byKey(const ValueKey('kineo_wide_rail'));
  expect(railFinder, findsOneWidget);
  return tester.getSize(railFinder).width;
}

void main() {
  testWidgets('KineoApp renders adaptive shell, onboarding, and settings tab',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_widget_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    final manager = SourceManager(storage: storage);
    await manager.init();

    // Wide desktop viewport (1280x800)
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('欢迎来到 Kineo 私人影院'), findsOneWidget);
    expect(find.text('导入订阅'), findsOneWidget);
    expect(find.text('绑定夸克 4K'), findsOneWidget);

    // Jump directly to Settings via onboarding CTA
    await tester.tap(find.text('导入订阅'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('影院设置'), findsOneWidget);
    expect(find.text('TV / 快捷操作'), findsNothing);
    expect(find.text('外观与主题'), findsNothing);
    expect(find.text('配置备份与恢复'), findsOneWidget);
    expect(find.text('站源与订阅'), findsOneWidget);
    expect(find.text('网盘绑定'), findsOneWidget);
    expect(find.text('Kineo v1.0.21'), findsOneWidget);
  });

  testWidgets('KineoApp renders mobile bottom bar on narrow screen',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_mobile_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    final manager = SourceManager(storage: storage);
    await manager.init();

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('首页'), findsOneWidget);
    expect(find.text('片库'), findsOneWidget);
    expect(find.text('短剧'), findsOneWidget);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('片单'), findsOneWidget);
    expect(find.text('直播'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);

    // Populate watch history + favorites and verify LibraryPage & SettingsPage
    // render with zero RenderFlex overflow on 390x844 mobile viewport.
    await storage.upsertWatchHistory(
      WatchHistoryItem(
        vodKey: 's1::101',
        siteKey: 's1',
        siteName: '测试站',
        vodId: '101',
        title: '星际穿越 4K',
        episodeName: '第1集',
        positionMs: 120000,
        durationMs: 3600000,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await storage.addFavorite(
      FavoriteItem(
        vodKey: 's1::102',
        siteKey: 's1',
        siteName: '测试站',
        vodId: '102',
        title: '盗梦空间',
        remarks: '4K HDR',
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );

    await tester.tap(find.text('片单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('星际穿越'), findsAtLeastNWidgets(1));

    await tester.tap(find.text('我的收藏 (1)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('盗梦空间'), findsAtLeastNWidgets(1));

    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('TV / 快捷操作'), findsNothing);
    expect(find.text('播放器与关于'), findsNothing);
    expect(find.text('默认倍速'), findsNothing);
    expect(find.text('默认画面比例'), findsNothing);
    expect(find.text('配置备份与恢复'), findsOneWidget);
    expect(find.text('关于'), findsOneWidget);
    expect(find.text('Kineo v1.0.21'), findsOneWidget);
  });

  testWidgets('KineoShell desktop rail expands smoothly with zero overflow',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_rail_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    final manager = SourceManager(storage: storage);
    await manager.init();

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: manager));
    await tester.pump();

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);

    // Hover into left rail and step through mid-animation frames (72px -> 204px)
    await gesture.moveTo(const Offset(32, 160));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'TV D-Pad Test 1: content navigation never accidentally pops left rail',
      (WidgetTester tester) async {
    final env = await _createSeededTvEnv(tester);
    addTearDown(() => env.tempDir.deleteSync(recursive: true));

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: env.manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Cold start must keep rail collapsed (72px) and focus inside content.
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    // Repeated right/down/up D-Pad movements inside Home content must never
    // accidentally open the left navigation rail.
    for (final key in const [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 120));
      expect(_railWidth(tester), closeTo(72.0, 1.0));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'TV D-Pad Test 2: left-edge opens rail, down auto-switches tab in 120ms, right closes rail into content',
      (WidgetTester tester) async {
    final env = await _createSeededTvEnv(tester);
    addTearDown(() => env.tempDir.deleteSync(recursive: true));

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: env.manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Initial focus is on the left-most hero CTA ("立即播放").
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    // Press arrowLeft at left-most content edge -> explicitly reveal rail.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    expect(_railWidth(tester), closeTo(204.0, 1.0));
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('片库'), findsOneWidget);

    // Press arrowDown to move focus from 首页 -> 片库 WITHOUT pressing Enter/Select.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 150));

    // Tab switches automatically to BrowsePage while rail remains expanded!
    final stack = tester.widget<IndexedStack>(find.byType(IndexedStack));
    expect(stack.index, 1);
    expect(_railWidth(tester), closeTo(204.0, 1.0));

    // Press arrowRight -> collapses rail cleanly and moves focus into BrowsePage.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    // Verify BrowsePage category pills auto-switch on D-Pad right after 280ms.
    final moviePill = tester.widget<KineoFocusPill>(
      find.byKey(const ValueKey('browse_cat_movie')),
    );
    expect(moviePill.selected, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 320));
    final tvPill = tester.widget<KineoFocusPill>(
      find.byKey(const ValueKey('browse_cat_tv')),
    );
    expect(tvPill.selected, isTrue);
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    // Focus must stay on the active category pill after async load so pressing
    // arrowLeft returns to 热播电影 WITHOUT accidentally popping the left rail.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 320));
    final moviePillAgain = tester.widget<KineoFocusPill>(
      find.byKey(const ValueKey('browse_cat_movie')),
    );
    expect(moviePillAgain.selected, isTrue);
    expect(_railWidth(tester), closeTo(72.0, 1.0));
  });

  testWidgets(
      'TV D-Pad Test 3: complete 4-layer back stack (rail collapse, Douban return tab, non-home to home, double-back exit prompt)',
      (WidgetTester tester) async {
    final env = await _createSeededTvEnv(tester);
    addTearDown(() => env.tempDir.deleteSync(recursive: true));

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: env.manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Open rail -> auto-switch to Browse (index 1) -> close rail into Browse.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      1,
    );

    // Layer 3 check: open rail on Browse, press Android system Back (PopScope)
    // -> collapses rail & stays on Browse.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(_railWidth(tester), closeTo(204.0, 1.0));

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(_railWidth(tester), closeTo(72.0, 1.0));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      1,
    );

    // Layer 4a check: on Browse (non-Home) with rail collapsed, press Escape -> Home (0).
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      0,
    );
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    // Layer 2 check: from Browse (1), tap a Douban item to jump to Search (3),
    // then press Back -> returns precisely to Browse (1), NOT Home (0)!
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      1,
    );

    await tester.tap(
      find
          .descendant(
            of: find.byType(BrowsePage),
            matching: find.byType(PosterCard),
          )
          .first,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      3,
    );

    // Press Android system Back (PopScope) on Search -> returns cleanly to Browse (1).
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      1,
    );
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    // Press Back once more on Browse (1) -> returns cleanly to Home (0).
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      0,
    );
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    // Layer 4b check: on Home with rail collapsed, first Back shows double-back exit SnackBar.
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('再按一次返回键退出 Kineo'), findsOneWidget);
    expect(_railWidth(tester), closeTo(72.0, 1.0));
  });

  testWidgets(
      'TV D-Pad Test 4: Settings omits TV Quick Actions and focuses first theme option on right-arrow entry',
      (WidgetTester tester) async {
    final env = await _createSeededTvEnv(tester);
    addTearDown(() => env.tempDir.deleteSync(recursive: true));

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: env.manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Open rail and navigate down 6 times: 0(首页) -> 6(设置)
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pump(const Duration(milliseconds: 160));
    expect(
      tester.widget<IndexedStack>(find.byType(IndexedStack)).index,
      6,
    );

    // Press arrowRight to close rail and land directly on Settings first focusable item.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(_railWidth(tester), closeTo(72.0, 1.0));

    expect(find.byKey(const ValueKey('settings_quick_quark_qr')), findsNothing);
    expect(find.byKey(const ValueKey('settings_quick_lan_push')), findsNothing);
    expect(find.text('外观与主题'), findsNothing);
    expect(find.byKey(const ValueKey('settings_theme_dark')), findsNothing);
    expect(find.byKey(const ValueKey('rail_theme_toggle')), findsOneWidget);

    // First focus in Settings lands cleanly inside SettingsPage content while rail stays collapsed.
    final primaryCtx = FocusManager.instance.primaryFocus?.context;
    expect(primaryCtx, isNotNull);
    final focusedInsideSettings = find.descendant(
      of: find.byType(SettingsPage),
      matching: find.byElementPredicate((e) => e == primaryCtx),
    );
    expect(focusedInsideSettings, findsOneWidget);
    expect(_railWidth(tester), closeTo(72.0, 1.0));
  });

  testWidgets(
      'iPhone Duo / notched iOS widescreen SafeArea preserves rail logo and all 7 nav icons with zero overflow',
      (WidgetTester tester) async {
    final env = await _createSeededTvEnv(tester);
    addTearDown(() => env.tempDir.deleteSync(recursive: true));

    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(1100, 800),
          padding: EdgeInsets.only(left: 59, right: 59, top: 20, bottom: 21),
        ),
        child: MaterialApp(
          theme: KineoTheme.build(),
          home: KineoShell(sourceManager: env.manager),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Rail total width must be 72 (net icon column) + 59 (left SafeArea) = 131.
    expect(_railWidth(tester), closeTo(131.0, 1.0));

    final railFinder = find.byKey(const ValueKey('kineo_wide_rail'));
    final logoFinder = find.descendant(
      of: railFinder,
      matching: find.byType(KineoBrandMark),
    );
    expect(logoFinder, findsOneWidget);
    final logoSize = tester.getSize(logoFinder);
    expect(logoSize.width, greaterThan(0));
    expect(logoSize.height, greaterThan(0));

    // All 7 navigation icons + bottom site switcher icon must be visibly rendered (> 0 size).
    const expectedIcons = [
      Icons.home_rounded,
      Icons.grid_view_outlined,
      Icons.bolt_outlined,
      Icons.search_rounded,
      Icons.bookmarks_outlined,
      Icons.live_tv_outlined,
      Icons.settings_outlined,
      Icons.swap_horiz_rounded,
    ];
    for (final iconData in expectedIcons) {
      final iconFinder = find.descendant(
        of: railFinder,
        matching: find.byIcon(iconData),
      );
      expect(iconFinder, findsOneWidget);
      final rect = tester.getRect(iconFinder);
      expect(rect.width, greaterThan(0));
      expect(rect.height, greaterThan(0));
      // Must be safely positioned past the 59pt Dynamic Island / notch inset.
      expect(rect.left, greaterThanOrEqualTo(59.0));
    }

    expect(tester.takeException(), isNull);
  });

  test('TitleCleaner.isDuplicateRemarks deduplicates genre-identical remarks',
      () {
    expect(
      TitleCleaner.isDuplicateRemarks('剧情 爱情', const ['剧情', '爱情']),
      isTrue,
    );
    expect(
      TitleCleaner.isDuplicateRemarks('剧情/爱情', const ['剧情', '爱情']),
      isTrue,
    );
    expect(
      TitleCleaner.isDuplicateRemarks('更新至12集', const ['剧情', '爱情']),
      isFalse,
    );
    expect(
      TitleCleaner.isDuplicateRemarks('4K HDR', const ['科幻', '冒险']),
      isFalse,
    );
  });

  testWidgets(
      'SearchPage debounces Pinyin initials, triggers Chinese search on select, and focuses first result',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_search_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    await storage.saveSites(const [
      SiteConfig(
        key: 'mock_cms',
        name: '极速影院',
        type: SiteType.cmsJson,
        apiUrl: 'https://example.invalid/api.php/provide/vod/',
      ),
    ]);

    final manager = SourceManager(
      storage: storage,
      cmsEngine: _MockSuggestSearchCmsEngine(),
      pinyinSuggestService: _MockPinyinSuggestService(),
    );
    await manager.init();

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: SearchPage(
            sourceManager: manager,
            onOpenDetail: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    // Activate KineoTvTextField and type pure Pinyin initials `QYN`.
    await tester.tap(find.byType(KineoTvTextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'QYN');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();

    expect(find.byKey(const ValueKey('search_suggest_庆余年')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('search_suggest_庆余年第二季')),
      findsOneWidget,
    );

    // Direct search while keeping initials still retains suggestion strip.
    await tester.tap(find.text('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('search_suggest_庆余年')), findsOneWidget);

    // Selecting suggestion pill runs Chinese search & focuses first result card.
    await tester.tap(find.byKey(const ValueKey('search_suggest_庆余年')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('庆余年'), findsWidgets);
    final firstPoster = find.byType(PosterCard).first;
    expect(firstPoster, findsOneWidget);
    final firstFocus = Focus.of(tester.element(firstPoster), scopeOk: true);
    expect(firstFocus.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Mobile KineoShell hides top bar on Search tab and SearchPage pins site filter on CustomScrollView scroll',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_mobile_sliver_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    await storage.saveSites(const [
      SiteConfig(
        key: 'wogg_4k',
        name: '玩偶哥哥 4K',
        type: SiteType.panHtml,
        apiUrl: 'https://pan-demo.example.com',
      ),
      SiteConfig(
        key: 'cms_fast',
        name: '极速高清',
        type: SiteType.cmsJson,
        apiUrl: 'https://cms-demo.example.com/api',
      ),
    ]);

    final manager = SourceManager(
      storage: storage,
      cmsEngine: _MockManySearchCmsEngine(),
      panSiteEngine: _MockManySearchPanEngine(),
    );
    await manager.init();

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // On Home tab (index 0), mobile top bar with site switcher is shown.
    expect(find.byIcon(Icons.swap_horiz_rounded), findsOneWidget);

    // Switch to Search tab (index 2): mobile top bar hides to reclaim 56px.
    await tester.tap(find.text('搜索').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byIcon(Icons.swap_horiz_rounded), findsNothing);

    // Trigger search and confirm SliverCustomScrollView + pinned site header + wogg #1.
    await tester.tap(find.byType(KineoTvTextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '庆余年');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Search history header stays auto-collapsed while showing active results.
    expect(find.text('历史搜索'), findsNothing);
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byKey(const ValueKey('search_site_wogg_4k')), findsOneWidget);
    expect(find.byKey(const ValueKey('search_site_cms_fast')), findsOneWidget);
    final woggLeft =
        tester.getTopLeft(find.byKey(const ValueKey('search_site_wogg_4k'))).dx;
    final cmsLeft =
        tester.getTopLeft(find.byKey(const ValueKey('search_site_cms_fast'))).dx;
    expect(woggLeft, lessThan(cmsLeft));

    // Scroll results grid down: search input scrolls away while pinned filter stays visible!
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pump();
    expect(find.byKey(const ValueKey('search_site_all')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Desktop background/foreground & mouse exit preserve scroll offset while real arrow keys still trigger ensureVisible & autoSelect',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    KineoFocusNavigationTracker.reset();

    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_scroll_keep_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final setup = await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.saveSites([
        const SiteConfig(
          key: 'browse_demo',
          name: '片库测试站',
          type: SiteType.cmsJson,
          apiUrl: 'https://browse.example.com/api.php/provide/vod/',
        ),
      ]);
      final manager = SourceManager(
        storage: storage,
        cmsEngine: _MockPagedBrowseCmsEngine(),
      );
      await manager.init();
      await manager.setActiveSite('browse_demo', refreshHome: true);
      return manager;
    });
    final manager = setup!;

    final browseCtrl = ScrollController();
    addTearDown(browseCtrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: BrowsePage(
            sourceManager: manager,
            scrollController: browseCtrl,
            onOpenDetail: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // Verify category 1 is selected and scroll down 160px (enough that
    // ensureVisible on top category pill would pull CustomScrollView back).
    expect(manager.homeData.categories.length, greaterThanOrEqualTo(2));
    browseCtrl.jumpTo(160);
    await tester.pump();
    expect(browseCtrl.offset, closeTo(160, 1.0));
    final offsetBeforeBackground = browseCtrl.offset;

    // 1. Simulate macOS window going background -> foreground + non-keyboard
    // focus landing back onto top category 2 KineoFocusPill (without arrow keys).
    KineoFocusNavigationTracker.reset();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    final cat2Pill = find.byKey(const ValueKey('browse_cat_2'));
    expect(cat2Pill, findsOneWidget);
    final cat2Focus = Focus.of(
      tester.element(find.descendant(of: cat2Pill, matching: find.byType(MouseRegion))),
    );
    cat2Focus.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    // Offset must NEVER snap back toward 0, and category must NOT switch to cat 2!
    expect(browseCtrl.offset, closeTo(offsetBeforeBackground, 1.0));
    expect(find.text('cat2-片0'), findsNothing);

    // 2. Also scroll deep past 500px (650px): background -> foreground +
    // SourceManager notifyListeners must keep offset > 500.
    browseCtrl.jumpTo(650);
    await tester.pump();
    expect(browseCtrl.offset, greaterThan(500));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() => manager.loadHome(forceRefresh: false));
    await tester.pump(const Duration(milliseconds: 200));
    expect(browseCtrl.offset, closeTo(650, 1.0));

    // 3. Jump back to 160px and simulate REAL directional arrowRight key onto
    // cat 2: ensureVisible + 120ms autoSelectOnFocus MUST engage & switch!
    browseCtrl.jumpTo(160);
    await tester.pump();
    final cat2PillFresh = find.byKey(const ValueKey('browse_cat_2'));
    final cat2FocusFresh = Focus.of(
      tester.element(
        find.descendant(of: cat2PillFresh, matching: find.byType(MouseRegion)),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    cat2FocusFresh.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('cat2-片0'), findsWidgets);
    expect(browseCtrl.offset, lessThan(160));

    // 3. Also verify HomePage background/foreground + manager refresh keeps offset > 500.
    KineoFocusNavigationTracker.reset();
    final homeCtrl = ScrollController();
    addTearDown(homeCtrl.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: HomePage(
            sourceManager: manager,
            scrollController: homeCtrl,
            onOpenDetail: (_) {},
            onPlayItem: (_) {},
            onResumeHistory: (_) {},
            onGoSettings: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    homeCtrl.jumpTo(600);
    await tester.pump();
    expect(homeCtrl.offset, greaterThan(500));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(() => manager.loadHome(forceRefresh: false));
    await tester.pump(const Duration(milliseconds: 200));
    expect(homeCtrl.offset, greaterThan(500));
    expect(tester.takeException(), isNull);
  });

  testWidgets('BrowsePage keeps left category pill visible when moving right & supports real multi-dim filter drawer',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    KineoFocusNavigationTracker.reset();

    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_browse_filter_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final manager = (await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.saveSites([
        const SiteConfig(
          key: 'filter_demo',
          name: '筛选测试站',
          type: SiteType.cmsJson,
          apiUrl: 'https://filter.example.com/api.php/provide/vod/',
        ),
      ]);
      final m = SourceManager(
        storage: storage,
        cmsEngine: _MockPagedBrowseCmsEngine(),
      );
      await m.init();
      await m.setActiveSite('filter_demo', refreshHome: true);
      return m;
    }))!;

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: BrowsePage(
            sourceManager: manager,
            onOpenDetail: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // Category 1 ('电影筛选') auto-opens the multi-dimensional filter drawer!
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);
    final cat1LeftBefore =
        tester.getTopLeft(find.byKey(const ValueKey('browse_cat_1'))).dx;
    expect(cat1LeftBefore, greaterThanOrEqualTo(0));

    // Move directional focus right onto cat 3 & cat 4: left pill ('电影筛选')
    // MUST stay visible in place (not shoved off left side by alignment=0.45)!
    for (final id in ['3', '4']) {
      final pill = find.byKey(ValueKey('browse_cat_$id'));
      final focus = Focus.of(
        tester.element(find.descendant(of: pill, matching: find.byType(MouseRegion))),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      focus.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('browse_cat_1'))).dx,
        closeTo(cat1LeftBefore, 1.0),
      );
    }

    // Switch back to '电影筛选', click '科幻' filter pill, and verify filtered reload!
    await tester.tap(find.byKey(const ValueKey('browse_cat_1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('browse_filter_class_科幻')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('筛选 · 1'), findsOneWidget);
    expect(find.text('cat1-科幻-片0'), findsWidgets);

    // Reset filter restores unfiltered list (wait past 300ms CinemaBackdrop fade)!
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('browse_filter_reset')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('筛选'), findsOneWidget);
    expect(find.text('cat1-片0'), findsWidgets);

    // Verify full 2D D-Pad focus matrix across far-right Filter toggle, filter
    // rows, action bar, Column 6 first-row poster ArrowUp, & Back-key closure!
    final togglePill = find.byKey(const ValueKey('browse_filter_toggle'));
    await tester.tap(togglePill); // currently open -> close first
    await tester.pump();
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsNothing);

    await tester.tap(togglePill); // re-open -> auto-focuses row 0 ('channel' / 频道)
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);
    final channelCat1Focus = Focus.of(
      tester.element(
        find.descendant(
          of: find.byKey(const ValueKey('browse_filter_channel_1')),
          matching: find.byType(MouseRegion),
        ),
      ),
    );
    expect(channelCat1Focus.hasFocus, isTrue);

    // Even if focus is explicitly on far-right Filter toggle, pressing ArrowDown
    // MUST enter row 0 ('channel') instead of shooting past the drawer onto Column 6 poster!
    final toggleFocus = Focus.of(
      tester.element(
        find.descendant(of: togglePill, matching: find.byType(MouseRegion)),
      ),
    );
    toggleFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(channelCat1Focus.hasFocus, isTrue);

    // Step down through all filter rows (channel -> by -> class -> area -> year -> apply -> first poster)!
    for (final key in ['by', 'class', 'area', 'year']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      final rowFirst = Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(ValueKey('browse_filter_${key}_')),
            matching: find.byType(MouseRegion),
          ),
        ),
      );
      expect(rowFirst.hasFocus, isTrue, reason: 'Expected ArrowDown to enter $key');
    }

    // One more ArrowDown lands on '完成筛选 · 去选片' button!
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final applyBtnFocus = Focus.of(
      tester.element(
        find.descendant(
          of: find.byKey(const ValueKey('browse_filter_apply')),
          matching: find.byType(MouseRegion),
        ),
      ),
    );
    expect(applyBtnFocus.hasFocus, isTrue);

    // ArrowDown from bottom action bar lands straight on first PosterCard!
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final poster1Focus = Focus.of(
      tester.element(find.byType(PosterCard).first),
    );
    expect(poster1Focus.hasFocus, isTrue);

    // Even from rightmost Column 6 first-row poster, ArrowUp while drawer is
    // open MUST intercept back into filter drawer instead of skipping to top!
    final poster6Focus = Focus.of(
      tester.element(find.byType(PosterCard).at(5)),
    );
    poster6Focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(applyBtnFocus.hasFocus, isTrue);

    // Re-activating an already selected non-empty option collapses drawer & focuses poster #1!
    await tester.ensureVisible(find.byKey(const ValueKey('browse_filter_class_科幻')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('browse_filter_class_科幻')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.byKey(const ValueKey('browse_filter_class_科幻')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsNothing);
    expect(Focus.of(tester.element(find.byType(PosterCard).first)).hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('KineoShell Android Back closes Browse filter drawer & stays on Browse',
      (WidgetTester tester) async {
    final env = await _createSeededTvEnv(tester);
    addTearDown(() => env.tempDir.deleteSync(recursive: true));

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: env.manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(tester.widget<IndexedStack>(find.byType(IndexedStack)).index, 1);

    await tester.tap(find.byKey(const ValueKey('browse_filter_toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsNothing);
    expect(tester.widget<IndexedStack>(find.byType(IndexedStack)).index, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'BrowsePage rapid right-arrow traversal past 全球口碑 to Filter preserves settled 热播电影',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_browse_guard_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final manager = (await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.saveSites([
        const SiteConfig(
          key: 'douban_sim',
          name: '豆瓣模拟',
          type: SiteType.cmsJson,
          apiUrl: 'https://douban.example.com/api.php/provide/vod/',
        ),
      ]);
      final m = SourceManager(
        storage: storage,
        cmsEngine: _MockDoubanMultiCatBrowseEngine(),
      );
      await m.init();
      await m.setActiveSite('douban_sim', refreshHome: true);
      return m;
    }))!;

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: BrowsePage(
            sourceManager: manager,
            onOpenDetail: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // Focus starts / rests on 热播电影 (movie_hot_gaia), which is already settled.
    final hotMoviePill = find.byKey(const ValueKey('browse_cat_movie_hot_gaia'));
    expect(
      tester.widget<KineoFocusPill>(hotMoviePill).selected,
      isTrue,
    );
    Focus.of(
      tester.element(find.descendant(of: hotMoviePill, matching: find.byType(MouseRegion))),
    ).requestFocus();
    await tester.pump();

    // Quickly traverse ArrowRight across tv_hot & tv_global_best_weekly (even if
    // the last transient pill crossed 280ms, it did NOT settle for 900ms), then
    // land on browse_filter_toggle and press Enter.
    final tvGlobalPill = find.byKey(const ValueKey('browse_cat_tv_global_best_weekly'));
    Focus.of(
      tester.element(find.descendant(of: tvGlobalPill, matching: find.byType(MouseRegion))),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 300));
    // Even if 全球口碑 triggered its 280ms preview, user keeps moving right onto 筛选:
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // Guard MUST restore settled category back to 热播电影 & display scope!
    expect(
      tester.widget<KineoFocusPill>(hotMoviePill).selected,
      isTrue,
    );
    expect(
      tester.widget<KineoFocusPill>(tvGlobalPill).selected,
      isFalse,
    );
    expect(find.textContaining('当前范围：热播电影'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'BrowsePage row-0 频道 switches Douban pool immediately & preserves CMS filters across channels',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_channel_row_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final doubanEngine = _MockChannelDoubanEngine();
    final manager = (await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.saveSites([
        const SiteConfig(
          key: 'cms_chan_demo',
          name: 'CMS频道测试',
          type: SiteType.cmsJson,
          apiUrl: 'https://cms.example.com/api.php/provide/vod/',
        ),
      ]);
      final m = SourceManager(
        storage: storage,
        doubanDiscoveryEngine: doubanEngine,
        cmsEngine: _MockPagedBrowseCmsEngine(),
      );
      await m.init();
      await m.setActiveSite(DoubanDiscoveryEngine.siteKey, refreshHome: true);
      return m;
    }))!;

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: BrowsePage(
            sourceManager: manager,
            onOpenDetail: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    // Open filter drawer on Douban -> row 0 is 频道 with 全部 selected by default.
    await tester.tap(find.byKey(const ValueKey('browse_filter_toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);
    expect(find.byKey(const ValueKey('browse_filter_channel_')), findsOneWidget);
    expect(
      tester
          .widget<KineoFocusPill>(
            find.byKey(const ValueKey('browse_filter_channel_')),
          )
          .selected,
      isTrue,
    );
    expect(
      find.byKey(const ValueKey('browse_filter_channel_tv')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('browse_filter_channel_variety')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('browse_filter_channel_anime')),
      findsOneWidget,
    );

    // Switch 频道 -> 电视剧 while all other rows remain 全部: refreshes wall immediately!
    await tester.tap(find.byKey(const ValueKey('browse_filter_channel_tv')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('豆瓣电视剧频道-片0'), findsWidgets);
    expect(doubanEngine.lastFilters?.channel, 'tv');

    // Switch back to 全部 + select 科幻: passes channel='' & genreClass='科幻'.
    await tester.tap(find.byKey(const ValueKey('browse_filter_channel_')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.byKey(const ValueKey('browse_filter_class_科幻')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(doubanEngine.lastFilters?.channel, '');
    expect(doubanEngine.lastFilters?.genreClass, '科幻');
    expect(find.text('豆瓣全部科幻-片0'), findsWidgets);

    // Now switch to 3rd-party CMS site: row 0 频道 lists main categories and
    // preserves compatible 科幻 filter when switching from cat 1 to cat 2!
    await tester.runAsync(() => manager.setActiveSite('cms_chan_demo', refreshHome: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('browse_filter_class_科幻')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('cat1-科幻-片0'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('browse_filter_channel_2')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);
    expect(
      tester
          .widget<KineoFocusPill>(
            find.byKey(const ValueKey('browse_cat_2')),
          )
          .selected,
      isTrue,
    );
    expect(find.text('cat2-科幻-片0'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'SettingsPage renders Baidu Netdisk card, verifies SVIP/Free badge, opens QR modal & saves pasted Cookie',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_bd_ui_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final mockBaidu = _MockWidgetBaiduEngine();
    final customManager = (await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.setBaiduCookie('BDUSS=initial_free; STOKEN=s1');
      final resolver = _MockWidgetPanResolver(
        storage: storage,
        baiduDrive: mockBaidu,
      );
      final m = SourceManager(storage: storage, panResolver: resolver);
      await m.init();
      return m;
    }))!;

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: SettingsPage(sourceManager: customManager),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    expect(find.byKey(const ValueKey('settings_baidu_card')), findsOneWidget);
    expect(find.textContaining('普通免费用户 · 自动 1080P 免限速'), findsOneWidget);

    // Tap paste cookie button -> enter SVIP Cookie -> verify SVIP status updates!
    await tester.ensureVisible(
      find.byKey(const ValueKey('settings_baidu_paste_btn')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('settings_baidu_paste_btn')));
    await tester.pump();
    await tester.enterText(
      find.byType(TextField).last,
      'BDUSS=svip_pasted; STOKEN=s2',
    );
    await tester.tap(find.text('校验并保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(customManager.storage.baiduCookie, 'BDUSS=svip_pasted; STOKEN=s2');
    expect(find.textContaining('SVIP 超级会员 · 自动原画极速'), findsOneWidget);

    // Open Baidu QR modal -> autofocus Close button dismisses cleanly on Enter!
    await tester.tap(find.byKey(const ValueKey('settings_baidu_qr_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('百度网盘官方扫码登录（零 AppKey）'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('百度网盘官方扫码登录（零 AppKey）'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'DetailPage prioritizes bound cloud routes, displays provider badges & PosterCard distinguishes Direct vs Pan',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_detail_pan_ui_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final manager = (await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      // Only Baidu is bound initially; Quark is unbound.
      await storage.setBaiduCookie('BDUSS=bound_bd; STOKEN=s1');
      final m = SourceManager(storage: storage);
      await m.init();
      return m;
    }))!;

    final sampleVod = VodItem(
      id: '9901',
      siteKey: 'wogg_demo',
      siteName: '玩偶示范',
      title: '沙丘2',
      year: '2024',
      playSources: [
        PlaySource(
          name: '夸克网盘',
          episodes: [
            PlayEpisode(
              name: 'Dune.Part.Two.2024.S02E01.2160p.DV.mp4',
              url: 'https://pan.quark.cn/s/99aa88bb77cc',
              panProvider: 'quark',
            ),
          ],
        ),
        PlaySource(
          name: '非凡m3u8',
          episodes: [
            PlayEpisode(
              name: 'HD正片',
              url: 'https://cdn.example.invalid/live.m3u8',
            ),
          ],
        ),
        PlaySource(
          name: '百度网盘',
          episodes: [
            PlayEpisode(
              name: 'Dune.2024.2160p.WEB-DL.HDR10-HDS.mkv',
              url: 'https://pan.baidu.com/s/1BoundBd01',
              panProvider: 'baidu',
            ),
            PlayEpisode(
              name: '百度网盘 #2',
              url: 'https://pan.baidu.com/s/1BoundBd02',
              panProvider: 'baidu',
            ),
          ],
        ),
      ],
    );

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Column(
          children: [
            SizedBox(
              height: 256,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PosterCard(
                    width: 140,
                    title: '直连片源',
                    remarks: 'HD中字',
                    isPanSource: false,
                  ),
                  const SizedBox(width: 12),
                  PosterCard(
                    width: 140,
                    title: '多盘片源',
                    remarks: '4K HDR',
                    playSources: sampleVod.playSources,
                    isPanSource: true,
                  ),
                ],
              ),
            ),
            Expanded(
              child: DetailPage(
                sourceManager: manager,
                initialItem: sampleVod,
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // PosterCard corner badges distinguish 直连 vs 网盘 · 夸克 / 百度.
    expect(find.text('直连'), findsOneWidget);
    expect(find.text('网盘 · 夸克 / 百度'), findsOneWidget);

    // DetailPage sorts bound Baidu route FIRST (detail_route_0), Direct SECOND, Unbound Quark THIRD.
    expect(
      find.text('百度网盘 (2) · 已绑定 · 自动: SVIP原画/普通1080P'),
      findsOneWidget,
    );
    expect(find.text('非凡m3u8 (1) · 直连'), findsOneWidget);
    expect(find.text('夸克网盘 (1) · 未绑·点此扫码'), findsOneWidget);
    expect(
      tester.widget<KineoFocusPill>(find.byKey(const ValueKey('detail_route_0'))).label,
      contains('百度网盘'),
    );

    // Purified Baidu episode chips carry [百度] badge & stripped clutter.
    expect(find.text('[百度] 4K HDR10+'), findsNothing); // 4K HDR (not 10+)
    expect(find.text('[百度] 4K HDR'), findsOneWidget);
    expect(find.text('[百度] 资源2'), findsOneWidget);

    // Clear Baidu cookie & tap unbound Quark route -> verifies binding banner & pure unit helper.
    await tester.tap(find.byKey(const ValueKey('detail_route_2')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('去扫码绑定'), findsOneWidget);
    expect(find.text('[夸克] S02E01 · 4K 杜比视界'), findsOneWidget);

    // Direct helper sanity check for UC & bare share.
    expect(
      DetailPage.formatEpisodeChipLabel(
        const PlayEpisode(
          name: '沙丘2 UC原盘',
          url: 'https://drive.uc.cn/s/uc123',
          panProvider: 'uc',
        ),
      ),
      '[UC] 原盘',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'PosterCard rejects 1x1 & 4x8 transparent GIFs with placeholder UI and fires onPosterInvalid',
      (WidgetTester tester) async {
    // Authentic 4x8 transparent GIF89a (same byte signature returned by gimg0.baidu.com on error).
    final tiny4x8Gif = Uint8List.fromList([
      0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x04, 0x00, 0x08, 0x00, 0x91, 0x02,
      0x00, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0x00, 0x00,
      0x00, 0x21, 0xf9, 0x04, 0x01, 0x00, 0x00, 0x02, 0x00, 0x2c, 0x00, 0x00,
      0x00, 0x00, 0x04, 0x00, 0x08, 0x00, 0x00, 0x02, 0x05, 0x94, 0x8f, 0xa9,
      0x8b, 0x05, 0x00, 0x3b,
    ]);

    // Generate a valid 32x48 PNG poster for the positive control assertion.
    final validPng = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 32, 48),
        Paint()..color = const Color(0xFF3366CC),
      );
      final picture = recorder.endRecording();
      final img = await picture.toImage(32, 48);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data!.buffer.asUint8List();
    });

    final invalidUrls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: Row(
            children: [
              PosterCard(
                key: const ValueKey('tiny_gif_card'),
                width: 140,
                title: '小城良方',
                remarks: '完结',
                posterUrl: 'https://gimg0.baidu.com/fake-4x8.gif',
                debugImageProvider: MemoryImage(tiny4x8Gif),
                onPosterInvalid: invalidUrls.add,
              ),
              PosterCard(
                key: const ValueKey('valid_png_card'),
                width: 140,
                title: '小城良方（臻彩）',
                remarks: '4K HDR 60帧',
                posterUrl: 'https://img2.doubanio.com/valid.jpg',
                debugImageProvider: MemoryImage(validPng!),
                onPosterInvalid: invalidUrls.add,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Tiny 4x8 card must fall back to movie icon placeholder and fire callback.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('tiny_gif_card')),
        matching: find.byIcon(Icons.movie_creation_outlined),
      ),
      findsOneWidget,
    );
    expect(invalidUrls, ['https://gimg0.baidu.com/fake-4x8.gif']);

    // Valid 32x48 poster renders Image without showing placeholder or firing callback.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('valid_png_card')),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('valid_png_card')),
        matching: find.byIcon(Icons.movie_creation_outlined),
      ),
      findsNothing,
    );
  });

  testWidgets(
      'SearchPage backfills same-title missing poster from sibling & falls back to Douban MediaMetaService',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_poster_backfill_');
    const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
      if (call.method == 'getTemporaryDirectory' ||
          call.method == 'getApplicationSupportDirectory') {
        return tempDir.path;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, null);
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final env = await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.setDoubanScrapeEnabled(true);
      await storage.saveSites(const [
        SiteConfig(
          key: 'wogg_4k',
          name: '玩偶哥哥 4K',
          type: SiteType.panHtml,
          apiUrl: 'http://edgeong.wogg.333232.xyz',
        ),
      ]);
      final metaService = _MockDoubanPosterMetaService(storage: storage);
      final manager = SourceManager(
        storage: storage,
        panSiteEngine: _MockMissingPosterPanEngine(),
        mediaMetaService: metaService,
      );
      await manager.init();
      return (manager: manager, metaService: metaService);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: KineoTheme.build(),
        home: Scaffold(
          body: SearchPage(
            sourceManager: env!.manager,
            externalQuery: '小城良方',
            externalQueryNonce: 1,
            onOpenDetail: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final cards = tester.widgetList<PosterCard>(find.byType(PosterCard)).toList();
    expect(cards, hasLength(3));
    // Card 1 & Card 2 both share cleaned title `小城良方`: Card 2 borrows Card 1's Douban poster!
    expect(
      cards[0].posterUrl,
      'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p2936709341.jpg',
    );
    expect(
      cards[1].posterUrl,
      'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p2936709341.jpg',
    );
    // Card 3 (`无图新剧`) had no sibling poster -> silently backfilled via MediaMetaService!
    expect(cards[2].posterUrl, 'https://img9.doubanio.com/douban_fallback.jpg');
    expect(env.metaService.queriedTitles, ['无图新剧']);
  });

  testWidgets(
      'Light theme & dark/light/system mode switching persists and updates UI across desktop and mobile',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tempDir = Directory.systemTemp.createTempSync('kineo_theme_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final env = await tester.runAsync(() async {
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      final manager = SourceManager(storage: storage);
      await manager.init();
      return (storage: storage, manager: manager);
    });
    final storage = env!.storage;
    final manager = env.manager;

    // Wide desktop viewport (1280x800)
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(KineoApp(sourceManager: manager));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Defaults to dark obsidian theme.
    expect(manager.themeMode, KineoThemeMode.dark);
    final initialCtx = tester.element(find.byType(KineoShell));
    expect(Theme.of(initialCtx).brightness, Brightness.dark);
    expect(KineoPalette.of(initialCtx).canvas, KineoPalette.dark.canvas);

    // Quick toggle from desktop rail switches immediately to light theme.
    await tester.tap(find.byKey(const ValueKey('rail_theme_toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));

    expect(manager.themeMode, KineoThemeMode.light);
    expect(storage.themeMode, KineoThemeMode.light);
    final lightCtx = tester.element(find.byType(KineoShell));
    expect(Theme.of(lightCtx).brightness, Brightness.light);
    expect(KineoPalette.of(lightCtx).canvas, KineoPalette.light.canvas);

    // Navigate to Settings and verify 外观与主题 is removed (theme toggle lives in sidebar only).
    await tester.tap(find.text('导入订阅'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.text('外观与主题'), findsNothing);
    expect(find.byKey(const ValueKey('rail_theme_toggle')), findsOneWidget);

    // Verify system mode reactivity at SourceManager level & persistence of light mode.
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    await tester.runAsync(() => manager.setThemeMode(KineoThemeMode.system));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    expect(manager.themeMode, KineoThemeMode.system);
    expect(storage.themeMode, KineoThemeMode.system);
    expect(
      Theme.of(tester.element(find.byType(KineoShell))).brightness,
      Brightness.dark,
    );

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    expect(
      Theme.of(tester.element(find.byType(KineoShell))).brightness,
      Brightness.light,
    );

    // Switch to explicit light mode and verify persistence on reload.
    await tester.runAsync(() => manager.setThemeMode(KineoThemeMode.light));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(storage.themeMode, KineoThemeMode.light);

    final reloaded = await tester.runAsync(() async {
      final m2 = SourceManager(storage: storage);
      await m2.init();
      return m2;
    });
    expect(reloaded!.themeMode, KineoThemeMode.light);

    // Mobile narrow viewport (390x844) with a fresh cold-boot KineoApp key:
    // verify persisted light theme restores on launch and mobile top-bar quick toggle works.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(
      KineoApp(
        key: const ValueKey('reloaded_mobile_app'),
        sourceManager: reloaded,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));

    expect(
      Theme.of(tester.element(find.byType(KineoShell))).brightness,
      Brightness.light,
    );
    expect(find.byKey(const ValueKey('mobile_theme_toggle')), findsOneWidget);

    // Traverse all mobile tabs while in light mode to confirm zero overflow/errors.
    for (final tabLabel in const ['片库', '短剧', '搜索', '片单', '直播', '设置', '首页']) {
      await tester.tap(find.text(tabLabel).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }

    // Quick toggle back to dark mode from mobile top bar.
    await tester.tap(find.byKey(const ValueKey('mobile_theme_toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    expect(reloaded.themeMode, KineoThemeMode.dark);
    expect(
      Theme.of(tester.element(find.byType(KineoShell))).brightness,
      Brightness.dark,
    );

    await tester.tap(find.text('设置').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.text('外观与主题'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _MockMissingPosterPanEngine extends PanSiteEngine {
  @override
  Future<List<VodItem>> search(
    SiteConfig site,
    String keyword, {
    int page = 1,
  }) async {
    return const [
      VodItem(
        id: '132965',
        siteKey: 'wogg_4k',
        siteName: '玩偶哥哥 4K',
        title: '小城良方（臻彩）',
        posterUrl:
            'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p2936709341.jpg',
        remarks: '4K HDR 60帧',
      ),
      VodItem(
        id: '132964',
        siteKey: 'wogg_4k',
        siteName: '玩偶哥哥 4K',
        title: '小城良方',
        posterUrl: '',
        remarks: '完结',
      ),
      VodItem(
        id: '132999',
        siteKey: 'wogg_4k',
        siteName: '玩偶哥哥 4K',
        title: '无图新剧',
        posterUrl: '',
        remarks: '更新至2集',
      ),
    ];
  }
}

class _MockDoubanPosterMetaService extends MediaMetaService {
  _MockDoubanPosterMetaService({required super.storage});

  final List<String> queriedTitles = [];

  @override
  Future<MediaMeta?> fetchMeta(
    String rawTitle, {
    String rawYear = '',
  }) async {
    queriedTitles.add(rawTitle);
    if (rawTitle == '无图新剧') {
      return MediaMeta(
        cleanTitle: '无图新剧',
        posterUrl: 'https://img9.doubanio.com/douban_fallback.jpg',
        cachedAt: DateTime.now().millisecondsSinceEpoch,
      );
    }
    return null;
  }
}

class _MockWidgetPanResolver extends PanResolver {
  _MockWidgetPanResolver({
    required super.storage,
    required BaiduDriveEngine baiduDrive,
  }) : super(baiduDrive: baiduDrive);
}

class _MockWidgetBaiduEngine extends BaiduDriveEngine {
  @override
  Future<BaiduQrSession> createQrLoginSession() async {
    return const BaiduQrSession(
      sign: 'widget_sign',
      qrImageUrl: 'https://passport.baidu.com/v2/api/qrcode?sign=widget_sign',
      gid: 'MOCK-GID',
    );
  }

  @override
  Future<BaiduQrPollResult> pollQrLogin(BaiduQrSession session) async {
    return const BaiduQrPollResult(
      status: BaiduQrStatus.pending,
      message: '请使用手机百度 / 百度网盘 App 扫码',
    );
  }

  @override
  Future<CloudAccountInfo?> verifyCookie(String cookie) async {
    if (cookie.contains('svip')) {
      return const CloudAccountInfo(
        nickname: '测试SVIP',
        isVip: true,
        vipType: 2,
      );
    }
    return const CloudAccountInfo(
      nickname: '测试免费用户',
      isVip: false,
      vipType: 0,
    );
  }
}

class _MockChannelDoubanEngine extends DoubanDiscoveryEngine {
  BrowseFilterSelection? lastFilters;

  @override
  Future<HomePageData> fetchHome() async {
    return HomePageData(
      categories: DoubanDiscoveryEngine.defaultCategories,
      items: const [
        VodItem(
          id: 'd_init',
          siteKey: DoubanDiscoveryEngine.siteKey,
          siteName: DoubanDiscoveryEngine.siteName,
          title: '豆瓣初始片',
        ),
      ],
    );
  }

  @override
  Future<List<VodItem>> fetchCategory(
    String collectionId, {
    int page = 1,
    int pageSize = 20,
    BrowseFilterSelection? filters,
  }) async {
    if (page > 1) return const [];
    lastFilters = filters;
    if (filters != null && !filters.isEmpty) {
      if (filters.channel == 'tv') {
        return const [
          VodItem(
            id: 'd_tv_0',
            siteKey: DoubanDiscoveryEngine.siteKey,
            siteName: DoubanDiscoveryEngine.siteName,
            title: '豆瓣电视剧频道-片0',
          ),
        ];
      }
      if (filters.channel.isEmpty && filters.genreClass.isNotEmpty) {
        return [
          VodItem(
            id: 'd_all_genre_0',
            siteKey: DoubanDiscoveryEngine.siteKey,
            siteName: DoubanDiscoveryEngine.siteName,
            title: '豆瓣全部${filters.genreClass}-片0',
          ),
        ];
      }
    }
    return [
      VodItem(
        id: '${collectionId}_0',
        siteKey: DoubanDiscoveryEngine.siteKey,
        siteName: DoubanDiscoveryEngine.siteName,
        title: '$collectionId-片0',
      ),
    ];
  }
}

class _MockDoubanMultiCatBrowseEngine extends CmsSourceEngine {
  _MockDoubanMultiCatBrowseEngine() : super(httpClient: HttpClient());

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async {
    return const HomePageData(
      categories: [
        VodCategory(typeId: 'movie_hot_gaia', typeName: '热播电影'),
        VodCategory(typeId: 'tv_hot', typeName: '热播剧集'),
        VodCategory(typeId: 'tv_global_best_weekly', typeName: '全球口碑'),
      ],
      items: [],
    );
  }

  @override
  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
  }) async {
    return [
      VodItem(
        id: '${typeId}_1',
        siteKey: site.key,
        siteName: site.name,
        title: '$typeId-片0',
      ),
    ];
  }
}

class _MockPagedBrowseCmsEngine extends CmsSourceEngine {
  _MockPagedBrowseCmsEngine() : super(httpClient: HttpClient());

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async {
    return HomePageData(
      categories: const [
        VodCategory(typeId: '1', typeName: '电影筛选'),
        VodCategory(typeId: '2', typeName: '电视筛选'),
        VodCategory(typeId: '3', typeName: '动漫'),
        VodCategory(typeId: '4', typeName: '综艺'),
      ],
      items: List<VodItem>.generate(
        30,
        (i) => VodItem(
          id: 'h_$i',
          siteKey: site.key,
          siteName: site.name,
          title: 'home-片$i',
        ),
      ),
    );
  }

  @override
  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
  }) async {
    if (page > 1) return const [];
    final genre = filters?.genreClass ?? '';
    if (genre.isNotEmpty) {
      return List<VodItem>.generate(
        12,
        (i) => VodItem(
          id: '${typeId}_${genre}_$i',
          siteKey: site.key,
          siteName: site.name,
          typeName: genre,
          title: 'cat$typeId-$genre-片$i',
        ),
      );
    }
    return List<VodItem>.generate(
      36,
      (i) => VodItem(
        id: '${typeId}_$i',
        siteKey: site.key,
        siteName: site.name,
        title: 'cat$typeId-片$i',
      ),
    );
  }
}

class _MockManySearchCmsEngine extends CmsSourceEngine {
  _MockManySearchCmsEngine() : super(httpClient: HttpClient());

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async => const HomePageData();

  @override
  Future<List<VodItem>> search(
    SiteConfig site,
    String keyword, {
    int page = 1,
  }) async {
    return List<VodItem>.generate(
      12,
      (i) => VodItem(
        id: 'c_$i',
        siteKey: site.key,
        siteName: site.name,
        title: '$keyword-CMS-$i',
      ),
    );
  }
}

class _MockManySearchPanEngine extends PanSiteEngine {
  @override
  Future<HomePageData> fetchHome(SiteConfig site) async => const HomePageData();

  @override
  Future<List<VodItem>> search(
    SiteConfig site,
    String keyword, {
    int page = 1,
  }) async {
    return List<VodItem>.generate(
      6,
      (i) => VodItem(
        id: 'p_$i',
        siteKey: site.key,
        siteName: site.name,
        title: '$keyword-玩偶-$i',
      ),
    );
  }
}

class _MockSuggestSearchCmsEngine extends CmsSourceEngine {
  _MockSuggestSearchCmsEngine() : super(httpClient: HttpClient());

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async => const HomePageData();

  @override
  Future<List<VodItem>> search(
    SiteConfig site,
    String keyword, {
    int page = 1,
  }) async {
    if (keyword == '庆余年') {
      return [
        VodItem(
          id: '1001',
          siteKey: site.key,
          siteName: site.name,
          title: '庆余年',
          remarks: '4K',
          score: '8.0',
        ),
      ];
    }
    return const [];
  }
}

class _MockPinyinSuggestService extends PinyinSuggestService {
  @override
  Future<List<String>> suggest(
    String query, {
    Iterable<String> localTitles = const [],
    int limit = 8,
  }) async {
    if (query.trim().toLowerCase() == 'qyn') {
      return const ['庆余年', '庆余年第二季'];
    }
    return const [];
  }
}
