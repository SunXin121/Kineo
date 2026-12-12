import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/history/play_record_matcher.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/duanju_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/duanju_page.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/shell/kineo_shell.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubDuanjuCmsEngine extends CmsSourceEngine {
  _StubDuanjuCmsEngine({
    required this.homes,
    required this.categories,
    required this.details,
  });

  final Map<String, HomePageData> homes;
  final Map<String, List<VodItem>> categories;
  final Map<String, VodItem> details;

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async {
    return homes[site.key] ?? const HomePageData();
  }

  @override
  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
  }) async {
    return categories['${site.key}::$typeId::$page'] ?? const [];
  }

  @override
  Future<VodItem?> fetchDetail(SiteConfig site, String vodId) async {
    return details['${site.key}::$vodId'];
  }
}

VodItem _buildShortDramaVod({
  int episodeCount = 65,
  String typeName = '短剧',
  String title = '重生豪门千金',
}) {
  return VodItem(
    id: 'dj_100',
    siteKey: 'dj_site',
    siteName: '红果测试站',
    title: title,
    typeName: typeName,
    remarks: '全$episodeCount集',
    content: '豪门千金浴火重生，手撕渣男逆袭商界巅峰的超燃竖屏爽剧。',
    playSources: [
      PlaySource(
        name: '高清直连',
        episodes: List.generate(
          episodeCount,
          (i) => PlayEpisode(
            name: '第${i + 1}集',
            url: 'https://cdn.example.com/dj/ep_${i + 1}.m3u8',
          ),
        ),
      ),
    ],
  );
}

void main() {
  group('Short Drama Detection & History Persistence', () {
    test('DuanjuEngine.isDuanjuVod accurately distinguishes short dramas', () {
      expect(
        DuanjuEngine.isDuanjuVod(
          const VodItem(
            id: '1',
            siteKey: 's',
            siteName: 'S',
            title: '霸总爱上我',
            typeName: '热门短剧',
          ),
        ),
        isTrue,
      );
      expect(
        DuanjuEngine.isDuanjuVod(
          const VodItem(
            id: '2',
            siteKey: 's',
            siteName: 'S',
            title: '逆袭人生（竖屏短剧）',
          ),
        ),
        isTrue,
      );
      expect(
        DuanjuEngine.isDuanjuVod(
          const VodItem(
            id: '3',
            siteKey: 's',
            siteName: 'S',
            title: '沙丘2',
            typeName: '科幻片',
            remarks: '4K HDR',
          ),
        ),
        isFalse,
      );
      expect(
        DuanjuEngine.isDuanjuVod(
          const VodItem(
            id: '4',
            siteKey: 's',
            siteName: 'S',
            title: '繁花',
            typeName: '国产剧',
            remarks: '热剧完结',
          ),
        ),
        isFalse,
      );
    });

    test('WatchHistoryItem round-trips isShortDrama and consolidates safely', () {
      const item = WatchHistoryItem(
        vodKey: 'dj::1',
        siteKey: 'dj',
        siteName: '短剧站',
        vodId: '1',
        title: '重生千金',
        episodeName: '第12集',
        episodeIndex: 11,
        positionMs: 45000,
        durationMs: 120000,
        updatedAt: 1700000000000,
        totalEpisodes: 80,
        isShortDrama: true,
      );

      final parsed = WatchHistoryItem.fromJson(item.toJson());
      expect(parsed.isShortDrama, isTrue);

      final legacy = WatchHistoryItem.fromJson({
        'vodKey': 'm::1',
        'siteKey': 'm',
        'siteName': 'M',
        'vodId': '1',
        'title': '三体',
        'updatedAt': 1700000000000,
      });
      expect(legacy.isShortDrama, isFalse);

      // Cross-source consolidation preserves isShortDrama from siblings
      const newerWithoutFlag = WatchHistoryItem(
        vodKey: 'dj2::1',
        siteKey: 'dj2',
        siteName: '短剧站2',
        vodId: '1',
        title: '重生千金',
        episodeName: '第15集',
        episodeIndex: 14,
        positionMs: 50000,
        durationMs: 120000,
        updatedAt: 1700000005000,
        totalEpisodes: 80,
        isShortDrama: false,
      );
      final groups = PlayRecordMatcher.groupWatchHistory([
        newerWithoutFlag,
        item,
      ]);
      expect(groups.length, 1);
      expect(groups.first.record.isShortDrama, isTrue);
    });
  });

  group('Short Drama PlayerPage UI & Interactions', () {
    late Directory tempDir;
    late StorageService storage;
    late SourceManager manager;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('kineo_short_drama_');
      storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.setDoubanScrapeEnabled(false);
      manager = SourceManager(storage: storage);
      await manager.init();
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      'Desktop wide viewport renders 9:16 portrait stage (not widescreen), 30-per-tab episode dock, prev/next & clean/landscape toggles with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final vod = _buildShortDramaVod(episodeCount: 65);
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 120000,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Automatically activates Short Drama Mode via typeName='短剧'
        expect(find.byKey(const ValueKey('short_drama_desktop_page')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_embedded_content')), findsNothing);
        expect(find.byKey(const ValueKey('short_drama_right_dock')), findsOneWidget);

        // Portrait video stage must have height > width (9:16 proportion, NOT landscape)
        final stageSize = tester.getSize(
          find.byKey(const ValueKey('short_drama_portrait_stage')),
        );
        expect(stageSize.height, greaterThan(stageSize.width * 1.5));

        // 30-per-tab short drama segmentation (1-30, 31-60, 61-65)
        expect(find.text('1-30'), findsOneWidget);
        expect(find.text('31-60'), findsOneWidget);
        expect(find.text('61-65'), findsOneWidget);
        expect(find.text('第 1 / 65 集'), findsWidgets);

        // Tap Next Episode circular button -> switches to Episode 2
        await tester.tap(find.byKey(const ValueKey('short_drama_next_ep_btn')));
        await tester.pumpAndSettle();
        expect(find.text('第 2 / 65 集'), findsWidgets);

        // Keyboard ArrowUp switches back to Episode 1
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(find.text('第 1 / 65 集'), findsWidgets);

        // Toggle Favorite (追剧 -> 已追)
        await tester.tap(find.byKey(const ValueKey('short_drama_favorite_btn')));
        await tester.pumpAndSettle();
        expect(find.text('已追'), findsWidgets);

        // Toggle Clean Mode (清屏) -> hides overlays and shows 退出清屏
        await tester.tap(find.byKey(const ValueKey('short_drama_clean_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_exit_clean_btn')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('short_drama_exit_clean_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_exit_clean_btn')), findsNothing);

        // Switch to Standard Landscape Mode -> renders embedded layout + 竖屏短剧 return button
        await tester.tap(
          find.byKey(const ValueKey('short_drama_switch_landscape_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('player_embedded_content')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_switch_short_drama_btn')), findsOneWidget);

        // Switch right back to Short Drama Mode
        await tester.tap(
          find.byKey(const ValueKey('player_switch_short_drama_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_desktop_page')), findsOneWidget);

        // Also check narrow desktop split window (860x680) in Light Theme for zero overflow
        tester.view.physicalSize = const Size(860, 680);
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.light(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 120000,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_desktop_page')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Mobile portrait viewport renders full-screen vertical feed player, supports swipe up/down episode switching, collection drawer, and zero overflow on compact phone',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final vod = _buildShortDramaVod(episodeCount: 80);
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 110000,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Full-screen mobile vertical layout (no landscape embedded scroll view)
        expect(find.byKey(const ValueKey('short_drama_mobile_page')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_embedded_content')), findsNothing);
        expect(find.byKey(const ValueKey('short_drama_collection_bar')), findsOneWidget);
        expect(find.text('第 1 / 80 集'), findsOneWidget);
        expect(find.text('80集'), findsOneWidget);

        // Swipe UP on gesture surface -> switches to Episode 2
        await tester.drag(
          find.byKey(const ValueKey('short_drama_gesture_surface')),
          const Offset(0, -180),
        );
        await tester.pumpAndSettle();
        expect(find.text('第 2 / 80 集'), findsOneWidget);

        // Swipe DOWN on gesture surface -> switches back to Episode 1
        await tester.drag(
          find.byKey(const ValueKey('short_drama_gesture_surface')),
          const Offset(0, 180),
        );
        await tester.pumpAndSettle();
        expect(find.text('第 1 / 80 集'), findsOneWidget);

        // Tap iconic bottom 合集/选集 capsule -> opens Short Drama bottom drawer
        await tester.tap(find.byKey(const ValueKey('short_drama_collection_bar')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_panel_sheet')), findsOneWidget);
        expect(find.text('1-30'), findsOneWidget);
        expect(find.text('31-60'), findsOneWidget);
        expect(find.text('61-80'), findsOneWidget);

        // Select Episode 5 inside the drawer -> closes sheet & plays Episode 5
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('short_drama_panel_sheet')),
            matching: find.text('5'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_panel_sheet')), findsNothing);
        expect(find.text('第 5 / 80 集'), findsOneWidget);

        // Compact phone viewport (360x600) renders with zero overflow
        tester.view.physicalSize = const Size(360, 600);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_mobile_page')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Portrait video stream dimensions (720x1280) automatically activate Short Drama Mode even without 短剧 category metadata',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final untaggedVod = _buildShortDramaVod(
          episodeCount: 12,
          typeName: '精选',
          title: '未标注竖屏视频',
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: untaggedVod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 95000,
              debugInitialVideoWidth: 720,
              debugInitialVideoHeight: 1280,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('short_drama_desktop_page')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_embedded_content')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'KineoShell DuanjuPage card tap directly opens Short Drama PlayerPage with full binge queue and switches to next recommended short drama',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const site = SiteConfig(
          key: 'dj_shell_site',
          name: '短剧直达站',
          type: SiteType.cmsJson,
          apiUrl: 'https://dj-shell.test/api',
        );
        await storage.saveSites([site]);
        await storage.setActiveSiteKey('dj_shell_site');

        final stubDetail1 = VodItem(
          id: 'd9',
          siteKey: 'dj_shell_site',
          siteName: '短剧直达站',
          title: '闪婚总裁契约妻',
          typeName: '短剧',
          remarks: '全60集',
          playSources: [
            PlaySource(
              name: '直连',
              episodes: List.generate(
                60,
                (i) => PlayEpisode(
                  name: '第${i + 1}集',
                  url: 'https://cdn.example.com/d9/${i + 1}.m3u8',
                ),
              ),
            ),
          ],
        );
        final stubDetail2 = VodItem(
          id: 'd10',
          siteKey: 'dj_shell_site',
          siteName: '短剧直达站',
          title: '逆袭女帝归来',
          typeName: '短剧',
          remarks: '全45集',
          playSources: [
            PlaySource(
              name: '直连',
              episodes: List.generate(
                45,
                (i) => PlayEpisode(
                  name: '第${i + 1}集',
                  url: 'https://cdn.example.com/d10/${i + 1}.m3u8',
                ),
              ),
            ),
          ],
        );

        final cms = _StubDuanjuCmsEngine(
          homes: {
            'dj_shell_site': const HomePageData(
              categories: [VodCategory(typeId: '99', typeName: '短剧')],
              items: [],
            ),
          },
          categories: {
            'dj_shell_site::99::1': const [
              VodItem(
                id: 'd9',
                siteKey: 'dj_shell_site',
                siteName: '短剧直达站',
                title: '闪婚总裁契约妻',
                remarks: '全60集',
              ),
              VodItem(
                id: 'd10',
                siteKey: 'dj_shell_site',
                siteName: '短剧直达站',
                title: '逆袭女帝归来',
                remarks: '全45集',
              ),
            ],
          },
          details: {
            'dj_shell_site::d9': stubDetail1,
            'dj_shell_site::d10': stubDetail2,
          },
        );

        final shellManager = SourceManager(storage: storage, cmsEngine: cms);
        await shellManager.init();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: KineoShell(
              sourceManager: shellManager,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Open 短剧 tab
        await tester.tap(find.byIcon(Icons.bolt_outlined));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(DuanjuPage), findsOneWidget);
        expect(find.byKey(const ValueKey('duanju_binge_btn')), findsOneWidget);
        expect(find.text('闪婚总裁契约妻'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭女帝归来'), findsAtLeastNWidgets(1));

        // Tap short drama card -> opens PlayerPage directly in Short Drama Mode with full queue
        await tester.tap(find.text('闪婚总裁契约妻').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.byType(PlayerPage), findsOneWidget);
        expect(find.byKey(const ValueKey('short_drama_desktop_page')), findsOneWidget);
        expect(find.text('第 1 / 60 集'), findsWidgets);
        expect(find.byKey(const ValueKey('short_drama_next_drama_btn')), findsOneWidget);

        // Open 连刷 tab -> displays both dramas with 正在播放 & 下一部 badges
        await tester.tap(find.byKey(const ValueKey('player_tab_recommends')));
        await tester.pumpAndSettle();
        expect(find.text('正在播放'), findsOneWidget);
        expect(find.text('下一部'), findsOneWidget);
        expect(find.text('逆袭女帝归来'), findsWidgets);

        // Tap 连刷下一部 -> loads detail & switches seamlessly to Drama #2
        await tester.tap(find.byKey(const ValueKey('short_drama_next_drama_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('short_drama_header_title')),
              )
              .data,
          '逆袭女帝归来',
        );
        expect(find.text('第 1 / 45 集'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Mobile short drama player chains last-episode swipe-up into next recommended drama, swipe-down back to previous drama, and supports 1-tap 下一部 pill & 连刷 tab',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final drama1 = VodItem(
          id: 'b1',
          siteKey: 'dj_site',
          siteName: '红果测试站',
          title: '第一部霸总短剧',
          typeName: '短剧',
          remarks: '全2集',
          playSources: const [
            PlaySource(
              name: '直连',
              episodes: [
                PlayEpisode(name: '第1集', url: 'https://cdn.example.com/b1/1.m3u8'),
                PlayEpisode(name: '第2集', url: 'https://cdn.example.com/b1/2.m3u8'),
              ],
            ),
          ],
        );
        final drama2 = VodItem(
          id: 'b2',
          siteKey: 'dj_site',
          siteName: '红果测试站',
          title: '第二部甜宠短剧',
          typeName: '短剧',
          remarks: '全3集',
          playSources: const [
            PlaySource(
              name: '直连',
              episodes: [
                PlayEpisode(name: '第1集', url: 'https://cdn.example.com/b2/1.m3u8'),
                PlayEpisode(name: '第2集', url: 'https://cdn.example.com/b2/2.m3u8'),
                PlayEpisode(name: '第3集', url: 'https://cdn.example.com/b2/3.m3u8'),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: drama1,
              shortDramaQueue: [drama1, drama2],
              initialShortDramaQueueIndex: 0,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 90000,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('第一部霸总短剧'), findsWidgets);
        expect(find.text('第 1 / 2 集'), findsOneWidget);
        expect(find.byKey(const ValueKey('short_drama_next_drama_btn')), findsOneWidget);

        // Swipe UP from Ep 1 -> Ep 2
        await tester.drag(
          find.byKey(const ValueKey('short_drama_gesture_surface')),
          const Offset(0, -180),
        );
        await tester.pumpAndSettle();
        expect(find.text('第 2 / 2 集'), findsOneWidget);

        // Swipe UP on LAST episode (Ep 2) -> seamlessly chains into Drama #2!
        await tester.drag(
          find.byKey(const ValueKey('short_drama_gesture_surface')),
          const Offset(0, -180),
        );
        await tester.pumpAndSettle();
        expect(find.text('第二部甜宠短剧'), findsWidgets);
        expect(find.text('第 1 / 3 集'), findsOneWidget);

        // Swipe DOWN on Drama #2 Ep 1 -> returns to Drama #1!
        await tester.drag(
          find.byKey(const ValueKey('short_drama_gesture_surface')),
          const Offset(0, 180),
        );
        await tester.pumpAndSettle();
        expect(find.text('第一部霸总短剧'), findsWidgets);

        // 1-tap 下一部 pill jumps directly to Drama #2 even without finishing Drama #1
        await tester.tap(find.byKey(const ValueKey('short_drama_next_drama_btn')));
        await tester.pumpAndSettle();
        expect(find.text('第二部甜宠短剧'), findsWidgets);

        // Open drawer -> switch to 连刷 tab -> jump back to Drama #1
        await tester.tap(find.byKey(const ValueKey('short_drama_collection_bar')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('player_tab_recommends')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('short_drama_queue_item_0')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('short_drama_queue_item_0')));
        await tester.pumpAndSettle();
        expect(find.text('第一部霸总短剧'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Desktop short drama player auto-populates recommended queue when entered without explicit queue and chains ↓/↑ across drama boundaries',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const site = SiteConfig(
          key: 'dj_auto_site',
          name: '自动推荐短剧站',
          type: SiteType.cmsJson,
          apiUrl: 'https://dj-auto.test/api',
        );
        await storage.saveSites([site]);
        await storage.setActiveSiteKey('dj_auto_site');

        final drama1 = VodItem(
          id: 'a1',
          siteKey: 'dj_auto_site',
          siteName: '自动推荐短剧站',
          title: '当前播放短剧',
          typeName: '短剧',
          remarks: '全1集',
          playSources: const [
            PlaySource(
              name: '直连',
              episodes: [
                PlayEpisode(name: '第1集', url: 'https://cdn.example.com/a1/1.m3u8'),
              ],
            ),
          ],
        );
        final drama2Full = VodItem(
          id: 'a2',
          siteKey: 'dj_auto_site',
          siteName: '自动推荐短剧站',
          title: '自动补全推荐短剧',
          typeName: '短剧',
          remarks: '全20集',
          playSources: [
            PlaySource(
              name: '直连',
              episodes: List.generate(
                20,
                (i) => PlayEpisode(
                  name: '第${i + 1}集',
                  url: 'https://cdn.example.com/a2/${i + 1}.m3u8',
                ),
              ),
            ),
          ],
        );

        final cms = _StubDuanjuCmsEngine(
          homes: {
            'dj_auto_site': const HomePageData(
              categories: [VodCategory(typeId: '88', typeName: '短剧')],
            ),
          },
          categories: {
            'dj_auto_site::88::1': const [
              VodItem(
                id: 'a1',
                siteKey: 'dj_auto_site',
                siteName: '自动推荐短剧站',
                title: '当前播放短剧',
                remarks: '全1集',
              ),
              VodItem(
                id: 'a2',
                siteKey: 'dj_auto_site',
                siteName: '自动推荐短剧站',
                title: '自动补全推荐短剧',
                remarks: '全20集',
              ),
            ],
          },
          details: {'dj_auto_site::a2': drama2Full},
        );
        final autoManager = SourceManager(storage: storage, cmsEngine: cms);
        await autoManager.init();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: autoManager,
              vod: drama1,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 60000,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Automatically fetched recommended queue and deduplicated drama1!
        expect(find.byKey(const ValueKey('short_drama_next_drama_btn')), findsOneWidget);

        // On single-episode drama1, tapping ↓ circular button chains into drama2!
        await tester.tap(find.byKey(const ValueKey('short_drama_next_ep_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('short_drama_header_title')),
              )
              .data,
          '自动补全推荐短剧',
        );
        expect(find.text('第 1 / 20 集'), findsWidgets);

        // On drama2 Ep 1, tapping ↑ circular button chains back to drama1!
        await tester.tap(find.byKey(const ValueKey('short_drama_prev_ep_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('short_drama_header_title')),
              )
              .data,
          '当前播放短剧',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
