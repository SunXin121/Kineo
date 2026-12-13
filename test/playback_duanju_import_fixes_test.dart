import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/sources/subscription_loader.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/duanju_page.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubSearchCmsEngine extends CmsSourceEngine {
  _StubSearchCmsEngine({
    this.homes = const {},
    this.categories = const {},
    this.searches = const {},
  });

  final Map<String, HomePageData> homes;
  final Map<String, List<VodItem>> categories;
  final Map<String, List<VodItem>> searches;
  final List<String> searchedCalls = [];
  final List<String> fetchedHomeCalls = [];

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async {
    fetchedHomeCalls.add(site.key);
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
  Future<List<VodItem>> search(
    SiteConfig site,
    String keyword, {
    int page = 1,
  }) async {
    searchedCalls.add('${site.key}::$keyword');
    return searches['${site.key}::$keyword'] ?? const [];
  }
}

class _StubSubscriptionLoader extends SubscriptionLoader {
  _StubSubscriptionLoader(this.byUrl);

  final Map<String, SubscriptionImportResult> byUrl;

  @override
  Future<SubscriptionImportResult> loadFromUrl(
    String rawUrl, {
    int depth = 0,
    Set<String>? visited,
  }) async {
    final trimmed = rawUrl.trim();
    final res = byUrl[trimmed];
    if (res == null) {
      throw FormatException('Unknown stub URL: $trimmed');
    }
    return res;
  }
}

VodItem _buildVod({bool isShortDrama = false}) {
  return VodItem(
    id: isShortDrama ? 'sd_1' : 'vod_1',
    siteKey: 'cms_a',
    siteName: '测试站',
    title: isShortDrama ? '霸总重生短剧' : '星际穿越',
    typeName: isShortDrama ? '短剧' : '科幻片',
    remarks: isShortDrama ? '全40集' : 'HD',
    playSources: const [
      PlaySource(
        name: '默认线路',
        episodes: [
          PlayEpisode(name: '第1集', url: 'https://cdn.example/ep1.m3u8'),
          PlayEpisode(name: '第2集', url: 'https://cdn.example/ep2.m3u8'),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Spacebar play/pause handling in PlayerPage', () {
    late Directory tempDir;
    late StorageService storage;
    late SourceManager manager;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = Directory.systemTemp.createTempSync('kineo_space_pause_');
      storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.setDoubanScrapeEnabled(false);
      manager = SourceManager(storage: storage);
      await manager.init();
    });

    tearDown(() {
      manager.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      'Space toggles playback in embedded VOD mode even after focus leaves player node',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: _buildVod(),
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 120000,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final playPauseBtn = find.byKey(const ValueKey('osd_play_pause_btn'));
        expect(playPauseBtn, findsOneWidget);
        expect(
          find.descendant(
            of: playPauseBtn,
            matching: find.byIcon(Icons.play_arrow_rounded),
          ),
          findsOneWidget,
        );

        // Press Space -> starts playback (icon switches to pause_rounded).
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(
          find.descendant(
            of: playPauseBtn,
            matching: find.byIcon(Icons.pause_rounded),
          ),
          findsOneWidget,
        );
        expect(find.text('播放'), findsOneWidget);

        // Simulate focus escaping above PlayerPage (e.g. rail unfocus / modal close).
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();

        // Press Space again -> must pause playback via HardwareKeyboard fallback.
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(
          find.descendant(
            of: playPauseBtn,
            matching: find.byIcon(Icons.play_arrow_rounded),
          ),
          findsOneWidget,
        );
        expect(find.text('暂停'), findsOneWidget);

        // Resume playback, let OSD auto-hide after 4s (ExcludeFocus active),
        // then press Space -> must still pause playback cleanly.
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(
          find.descendant(
            of: playPauseBtn,
            matching: find.byIcon(Icons.play_arrow_rounded),
          ),
          findsOneWidget,
        );
        expect(find.text('暂停'), findsOneWidget);

        // Open Shortcuts dialog -> Space must NOT toggle playback behind modal.
        await tester.tap(find.text('快捷键'));
        await tester.pumpAndSettle();
        expect(find.text('播放器快捷键'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        if (find.text('播放器快捷键').evaluate().isNotEmpty) {
          Navigator.of(tester.element(find.text('播放器快捷键'))).pop();
          await tester.pumpAndSettle();
        }
        expect(
          find.descendant(
            of: playPauseBtn,
            matching: find.byIcon(Icons.play_arrow_rounded),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Space toggles playback in Short Drama mode even after unfocus',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: _buildVod(isShortDrama: true),
              isShortDrama: true,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 90000,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final sdPlayBtn =
            find.byKey(const ValueKey('short_drama_play_pause_btn'));
        expect(sdPlayBtn, findsOneWidget);
        expect(
          find.descendant(
            of: sdPlayBtn,
            matching: find.byIcon(Icons.play_arrow_rounded),
          ),
          findsOneWidget,
        );

        // Unfocus before pressing Space.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(
          find.descendant(
            of: sdPlayBtn,
            matching: find.byIcon(Icons.pause_rounded),
          ),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(
          find.descendant(
            of: sdPlayBtn,
            matching: find.byIcon(Icons.play_arrow_rounded),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('2. Dedicated short-drama sources separated from regular VOD sites', () {
    test('SubscriptionLoader separates duanjuSources from regular sites and lives', () {
      final loader = SubscriptionLoader();
      const rawJson = '''
      {
        "sites": [
          {
            "key": "vod_normal",
            "name": "影视站A",
            "type": 1,
            "api": "https://vod.example.com/api.php/provide/vod/"
          },
          {
            "key": "inline_dj",
            "name": "标记短剧站",
            "type": 1,
            "api": "https://inline-dj.example.com/api.php/provide/vod/",
            "isDuanju": true
          }
        ],
        "duanjuSources": [
          {
            "key": "hongguo",
            "name": "红果短剧",
            "type": 1,
            "api": "https://hg.example.com/api.php/provide/vod/",
            "danmaku": "https://hg.example.com/danmaku/{vodId}/{playId}.xml"
          }
        ],
        "lives": [
          {
            "name": "直播源",
            "url": "https://live.example.com/tv.m3u"
          }
        ]
      }
      ''';

      final res = loader.parseSubscriptionText(rawJson);
      expect(res.sites.map((s) => s.key).toList(), ['vod_normal']);
      expect(
        res.duanjuSources.map((s) => s.key).toList(),
        ['inline_dj', 'hongguo'],
      );
      expect(
        res.duanjuSources[1].danmakuUrl,
        'https://hg.example.com/danmaku/{vodId}/{playId}.xml',
      );
      expect(res.lives.map((l) => l.name).toList(), ['直播源']);
    });

    testWidgets(
      'DuanjuPage only loads dedicated duanjuSources (never aggregates regular sites) and searches only duanjuSources',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_dj_sep_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        // Regular VOD site (even with a '短剧' category!) must NOT be probed by DuanjuPage.
        const regularVodSite = SiteConfig(
          key: 'vod_mixed',
          name: '综合影视站',
          type: SiteType.cmsJson,
          apiUrl: 'https://vod.test/api',
          order: 0,
        );
        const duanjuA = SiteConfig(
          key: 'dj_a',
          name: '红果短剧源',
          type: SiteType.cmsJson,
          apiUrl: 'https://a.duanju.test/api',
          danmakuUrl: 'https://a.duanju.test/dm/{vodId}/{playId}.xml',
          order: 0,
        );
        const duanjuB = SiteConfig(
          key: 'dj_b',
          name: '番茄短剧源',
          type: SiteType.cmsJson,
          apiUrl: 'https://b.duanju.test/api',
          order: 1,
        );
        await storage.saveSites([regularVodSite]);
        await storage.saveDuanjuSources([duanjuA, duanjuB]);

        final cms = _StubSearchCmsEngine(
          homes: {
            'vod_mixed': const HomePageData(
              categories: [
                VodCategory(typeId: '1', typeName: '电影'),
                VodCategory(typeId: '9', typeName: '短剧'),
              ],
              items: [
                VodItem(
                  id: 'vod_1',
                  siteKey: 'vod_mixed',
                  siteName: '综合影视站',
                  title: '不应出现在短剧页的影视站内容',
                  typeName: '短剧',
                ),
              ],
            ),
            'dj_a': const HomePageData(
              categories: [
                VodCategory(typeId: '10', typeName: '都市'),
                VodCategory(typeId: '11', typeName: '古装'),
              ],
              items: [
                VodItem(
                  id: 'hot_1',
                  siteKey: 'dj_a',
                  siteName: '红果短剧源',
                  title: '红果热门短剧',
                  typeName: '都市',
                ),
              ],
            ),
            'dj_b': const HomePageData(
              categories: [
                VodCategory(typeId: '20', typeName: '逆袭'),
              ],
              items: [
                VodItem(
                  id: 'fq_1',
                  siteKey: 'dj_b',
                  siteName: '番茄短剧源',
                  title: '番茄独播短剧',
                  typeName: '逆袭',
                ),
              ],
            ),
          },
          categories: {
            'dj_a::11::1': const [
              VodItem(
                id: 'gz_1',
                siteKey: 'dj_a',
                siteName: '红果短剧源',
                title: '古装嫡女重生',
                typeName: '古装',
              ),
            ],
          },
          searches: {
            'vod_mixed::逆袭': const [
              VodItem(
                id: 'sr_vod',
                siteKey: 'vod_mixed',
                siteName: '综合影视站',
                title: '逆袭影视站干扰结果',
                typeName: '短剧',
              ),
            ],
            'dj_a::逆袭': const [
              VodItem(
                id: 'sr_1',
                siteKey: 'dj_a',
                siteName: '红果短剧源',
                title: '逆袭战神归来',
                typeName: '都市',
                remarks: '全100集',
              ),
            ],
            'dj_b::逆袭': const [
              VodItem(
                id: 'sr_3',
                siteKey: 'dj_b',
                siteName: '番茄短剧源',
                title: '逆袭千金的复仇',
                typeName: '逆袭',
                remarks: '全80集',
              ),
            ],
          },
        );

        final manager = SourceManager(storage: storage, cmsEngine: cms);
        addTearDown(manager.dispose);
        await manager.init();

        // siteByKey resolves dedicated duanju sources too (for detail/danmaku lookup)
        expect(manager.siteByKey('dj_a')?.danmakuUrl, duanjuA.danmakuUrl);
        expect(manager.isDuanjuSiteKey('dj_a'), isTrue);
        expect(manager.isDuanjuSiteKey('vod_mixed'), isFalse);

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: DuanjuPage(
              sourceManager: manager,
              onOpenDetail: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Only the first dedicated short-drama source was fetched — NEVER regular VOD sites or source #2!
        expect(cms.fetchedHomeCalls, ['dj_a']);
        expect(find.text('短剧专区'), findsOneWidget);
        expect(find.text('2 个短剧源'), findsOneWidget);
        expect(find.text('红果热门短剧'), findsAtLeastNWidgets(1));
        expect(find.text('番茄独播短剧'), findsNothing);
        expect(find.text('不应出现在短剧页的影视站内容'), findsNothing);

        // Switch to category '古装' within source #1
        await tester.tap(find.byKey(const ValueKey('duanju_cat_11')));
        await tester.pumpAndSettle();
        expect(find.text('古装嫡女重生'), findsAtLeastNWidgets(1));
        expect(find.text('红果热门短剧'), findsNothing);

        // Switch to dedicated short-drama source #2 ('番茄短剧源')
        await tester.tap(find.byKey(const ValueKey('duanju_src_1')));
        await tester.pumpAndSettle();
        expect(cms.fetchedHomeCalls, ['dj_a', 'dj_b']);
        expect(find.text('番茄独播短剧'), findsAtLeastNWidgets(1));
        expect(find.text('古装嫡女重生'), findsNothing);

        // Submit remote search for '逆袭' -> queries ONLY duanjuSources, NEVER regular VOD sites
        await tester.enterText(
          find.byKey(const ValueKey('duanju_search_input')),
          '逆袭',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(cms.searchedCalls, containsAll(['dj_a::逆袭', 'dj_b::逆袭']));
        expect(cms.searchedCalls, isNot(contains('vod_mixed::逆袭')));
        expect(find.text('逆袭战神归来'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭千金的复仇'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭影视站干扰结果'), findsNothing);

        // Filter search results to source B pill
        await tester.tap(find.byKey(const ValueKey('duanju_search_src_dj_b')));
        await tester.pumpAndSettle();
        expect(find.text('逆袭千金的复仇'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭战神归来'), findsNothing);

        // Clear search -> returns to current short-drama source list
        await tester.tap(find.byKey(const ValueKey('duanju_search_clear_btn')));
        await tester.pumpAndSettle();
        expect(find.text('番茄独播短剧'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭千金的复仇'), findsNothing);
      },
    );

    testWidgets(
      'DuanjuPage shows clean empty state when no duanjuSources exist even if regular sites exist',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_dj_empty_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        await storage.saveSites(const [
          SiteConfig(
            key: 'vod_only',
            name: '普通影视站',
            type: SiteType.cmsJson,
            apiUrl: 'https://vod-only.test/api',
          ),
        ]);
        final cms = _StubSearchCmsEngine();
        final manager = SourceManager(storage: storage, cmsEngine: cms);
        addTearDown(manager.dispose);
        await manager.init();

        var wentSettings = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: DuanjuPage(
              sourceManager: manager,
              onOpenDetail: (_) {},
              onGoSettings: () => wentSettings = true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(cms.fetchedHomeCalls, isEmpty);
        expect(find.text('尚未添加短剧源'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('duanju_go_settings_btn')));
        await tester.pump();
        expect(wentSettings, isTrue);
      },
    );
  });

  group('3. Settings subscription URL import & short-drama source management', () {
    test('SourceManager.importSubscription appends new sites, duanjuSources & lives and skips duplicates', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_add_import_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();

      final loader = _StubSubscriptionLoader({
        'https://sub.test/link1.json': const SubscriptionImportResult(
          sites: [
            SiteConfig(
              key: 'vod_1',
              name: '站源一',
              type: SiteType.cmsJson,
              apiUrl: 'https://one.example.com/api.php/provide/vod/',
            ),
          ],
          duanjuSources: [
            SiteConfig(
              key: 'dj_1',
              name: '短剧源一',
              type: SiteType.cmsJson,
              apiUrl: 'https://dj1.example.com/api.php/provide/vod/',
            ),
          ],
          lives: [
            LiveSourceConfig(
              name: '直播源一',
              url: 'https://live.example.com/one.m3u',
            ),
          ],
        ),
        'https://sub.test/link2.json': const SubscriptionImportResult(
          sites: [
            // Same URL as existing site (trailing slash omitted + uppercase host) -> skipped
            SiteConfig(
              key: 'dup_one',
              name: '不应覆盖站源一',
              type: SiteType.cmsJson,
              apiUrl: 'https://ONE.example.com/api.php/provide/vod',
            ),
            // Different URL but colliding key 'vod_1' -> preserved with unique key
            SiteConfig(
              key: 'vod_1',
              name: '站源二',
              type: SiteType.cmsJson,
              apiUrl: 'https://two.example.com/api.php/provide/vod/',
            ),
          ],
          duanjuSources: [
            SiteConfig(
              key: 'dup_dj',
              name: '重复短剧源一',
              type: SiteType.cmsJson,
              apiUrl: 'https://DJ1.example.com/api.php/provide/vod',
            ),
            SiteConfig(
              key: 'dj_1',
              name: '短剧源二',
              type: SiteType.cmsJson,
              apiUrl: 'https://dj2.example.com/api.php/provide/vod/',
            ),
          ],
          lives: [
            LiveSourceConfig(
              name: '重复直播一',
              url: 'https://LIVE.example.com/one.m3u',
            ),
            LiveSourceConfig(
              name: '直播源二',
              url: 'https://live.example.com/two.m3u',
            ),
          ],
        ),
      });

      final manager = SourceManager(
        storage: storage,
        subscriptionLoader: loader,
      );
      addTearDown(manager.dispose);
      await manager.init();

      final res1 = await manager.importSubscription('https://sub.test/link1.json');
      expect(res1.effectiveAddedSitesCount, 1);
      expect(res1.effectiveAddedDuanjuSourcesCount, 1);
      expect(res1.effectiveAddedLivesCount, 1);
      expect(manager.sites.map((s) => s.name).toList(), ['站源一']);
      expect(manager.duanjuSources.map((s) => s.name).toList(), ['短剧源一']);
      expect(manager.liveSources.map((l) => l.name).toList(), ['直播源一']);

      final res2 = await manager.importSubscription('https://sub.test/link2.json');
      expect(res2.effectiveAddedSitesCount, 1);
      expect(res2.skippedDuplicateSitesCount, 1);
      expect(res2.effectiveAddedDuanjuSourcesCount, 1);
      expect(res2.skippedDuplicateDuanjuSourcesCount, 1);
      expect(res2.effectiveAddedLivesCount, 1);
      expect(res2.skippedDuplicateLivesCount, 1);

      // Existing entries preserved untouched; new entries appended with unique keys
      expect(manager.sites, hasLength(2));
      expect(manager.sites[0].key, 'vod_1');
      expect(manager.sites[0].name, '站源一');
      expect(manager.sites[1].key, 'vod_1_2');
      expect(manager.sites[1].name, '站源二');
      expect(manager.duanjuSources, hasLength(2));
      expect(manager.duanjuSources[0].key, 'dj_1');
      expect(manager.duanjuSources[0].name, '短剧源一');
      expect(manager.duanjuSources[1].key, 'dj_1_2');
      expect(manager.duanjuSources[1].name, '短剧源二');
      expect(manager.liveSources.map((l) => l.name).toList(), ['直播源一', '直播源二']);
    });

    testWidgets(
      'SettingsPage supports adding dedicated duanju sources, moving sites between lists, and deleting',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_set_dj_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        await storage.saveSites(const [
          SiteConfig(
            key: 'existing_site',
            name: '原有站源A',
            type: SiteType.cmsJson,
            apiUrl: 'https://existing.example.com/api.php/provide/vod/',
            order: 0,
          ),
        ]);
        await storage.setActiveSiteKey('existing_site');

        final manager = SourceManager(
          storage: storage,
          cmsEngine: _StubSearchCmsEngine(),
        );
        addTearDown(manager.dispose);
        await manager.init();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(body: SettingsPage(sourceManager: manager)),
          ),
        );
        await tester.pumpAndSettle();

        // Add dedicated short-drama source via '添加短剧' button
        await tester.tap(find.byKey(const ValueKey('settings_add_duanju_btn')));
        await tester.pumpAndSettle();
        expect(find.text('添加短剧源'), findsOneWidget);

        await tester.enterText(
          find.byKey(const ValueKey('add_site_name_input')),
          '红果短剧',
        );
        await tester.enterText(
          find.byKey(const ValueKey('add_site_url_input')),
          'https://hg.duanju.test/api.php/provide/vod/',
        );
        await tester.tap(find.byKey(const ValueKey('add_site_submit_btn')));
        await tester.pumpAndSettle();

        expect(manager.duanjuSources, hasLength(1));
        expect(manager.duanjuSources.first.name, '红果短剧');
        expect(manager.duanjuSources.first.type, SiteType.cmsJson);
        expect(manager.sites, hasLength(1));
        expect(find.text('短剧订阅源 (1)'), findsOneWidget);
        expect(find.text('红果短剧'), findsOneWidget);

        // Move existing VOD site into duanjuSources
        await tester.tap(
          find.byKey(const ValueKey('settings_site_to_duanju_existing_site')),
        );
        await tester.pumpAndSettle();
        expect(manager.sites, isEmpty);
        expect(manager.duanjuSources.map((s) => s.name).toList(), [
          '红果短剧',
          '原有站源A',
        ]);

        // Move it back to regular sites
        await tester.tap(
          find.byKey(const ValueKey('settings_duanju_to_site_existing_site')),
        );
        await tester.pumpAndSettle();
        expect(manager.sites.map((s) => s.name).toList(), ['原有站源A']);
        expect(manager.duanjuSources.map((s) => s.name).toList(), ['红果短剧']);

        // Delete the short-drama source
        await tester.tap(
          find.byKey(
            ValueKey('settings_remove_duanju_${manager.duanjuSources.first.key}'),
          ),
        );
        await tester.pumpAndSettle();
        expect(manager.duanjuSources, isEmpty);
      },
    );

    testWidgets(
      'SettingsPage importing a second URL keeps previously imported sites',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_set_add_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        await storage.saveSites(const [
          SiteConfig(
            key: 'existing_site',
            name: '原有站源A',
            type: SiteType.cmsJson,
            apiUrl: 'https://existing.example.com/api.php/provide/vod/',
            order: 0,
          ),
        ]);
        await storage.setActiveSiteKey('existing_site');

        final loader = _StubSubscriptionLoader({
          'https://sub.test/new.json': const SubscriptionImportResult(
            sites: [
              SiteConfig(
                key: 'new_site',
                name: '新增站源B',
                type: SiteType.cmsJson,
                apiUrl: 'https://new.example.com/api.php/provide/vod/',
              ),
            ],
          ),
        });

        final manager = SourceManager(
          storage: storage,
          cmsEngine: _StubSearchCmsEngine(),
          subscriptionLoader: loader,
        );
        addTearDown(manager.dispose);
        await manager.init();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(body: SettingsPage(sourceManager: manager)),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('原有站源A'), findsOneWidget);

        final urlFieldWrapper =
            find.byKey(const ValueKey('settings_sub_url_input'));
        await tester.tap(urlFieldWrapper);
        await tester.pump();
        await tester.enterText(
          find.descendant(
            of: urlFieldWrapper,
            matching: find.byType(TextField),
          ),
          'https://sub.test/new.json',
        );
        await tester.tap(find.byKey(const ValueKey('settings_sub_import_btn')));
        await tester.pumpAndSettle();

        // Both original and newly imported sites exist in SettingsPage & manager
        expect(manager.sites.map((s) => s.name).toList(), ['原有站源A', '新增站源B']);
        expect(find.text('原有站源A'), findsOneWidget);
        expect(find.text('新增站源B'), findsOneWidget);
      },
    );
  });
}
