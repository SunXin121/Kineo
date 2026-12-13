import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/duanju_engine.dart';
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

  group('2. Short Drama page searches remote short-drama sources', () {
    test('DuanjuEngine.isDuanjuSearchMatch filters non-short-drama categories on mixed sites', () {
      const mixedSource = DuanjuSourceInfo(
        siteKey: 'mixed_cms',
        siteName: '综合资源站',
        siteType: SiteType.cmsJson,
        typeId: '20',
        typeName: '短剧',
        subCategories: [VodCategory(typeId: '21', typeName: '反转爽剧')],
      );
      const dedicatedSource = DuanjuSourceInfo(
        siteKey: 'dj_only',
        siteName: '红果短剧源',
        siteType: SiteType.cmsJson,
        typeId: '1',
        typeName: '短剧',
      );

      expect(
        DuanjuEngine.isDuanjuSearchMatch(
          const VodItem(
            id: '1',
            siteKey: 'mixed_cms',
            siteName: '综合资源站',
            title: '重生逆袭',
            typeName: '短剧',
          ),
          mixedSource,
        ),
        isTrue,
      );
      expect(
        DuanjuEngine.isDuanjuSearchMatch(
          const VodItem(
            id: '2',
            siteKey: 'mixed_cms',
            siteName: '综合资源站',
            title: '重生动作电影',
            typeName: '动作片',
          ),
          mixedSource,
        ),
        isFalse,
      );
      expect(
        DuanjuEngine.isDuanjuSearchMatch(
          const VodItem(
            id: '3',
            siteKey: 'mixed_cms',
            siteName: '综合资源站',
            title: '重生之门',
            typeName: '国产剧',
          ),
          mixedSource,
        ),
        isFalse,
      );
      expect(
        DuanjuEngine.isDuanjuSearchMatch(
          const VodItem(
            id: '4',
            siteKey: 'mixed_cms',
            siteName: '综合资源站',
            title: '霸总甜宠',
            typeName: '',
          ),
          mixedSource,
        ),
        isTrue,
      );
      expect(
        DuanjuEngine.isDuanjuSearchMatch(
          const VodItem(
            id: '5',
            siteKey: 'dj_only',
            siteName: '红果短剧源',
            title: '豪门千金',
            typeName: '现代都市',
          ),
          dedicatedSource,
        ),
        isTrue,
      );
    });

    testWidgets(
      'DuanjuPage searches across detected short-drama sources instead of only filtering visible cards',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_dj_search_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        const siteA = SiteConfig(
          key: 'dj_a',
          name: '短剧源A',
          type: SiteType.cmsJson,
          apiUrl: 'https://a.duanju.test/api',
          order: 0,
        );
        const siteB = SiteConfig(
          key: 'dj_b',
          name: '综合源B',
          type: SiteType.cmsJson,
          apiUrl: 'https://b.duanju.test/api',
          order: 1,
        );
        await storage.saveSites([siteA, siteB]);

        final cms = _StubSearchCmsEngine(
          homes: {
            'dj_a': const HomePageData(
              categories: [VodCategory(typeId: '10', typeName: '短剧')],
            ),
            'dj_b': const HomePageData(
              categories: [
                VodCategory(typeId: '1', typeName: '电影'),
                VodCategory(typeId: '20', typeName: '热门短剧'),
              ],
            ),
          },
          categories: {
            'dj_a::10::1': const [
              VodItem(
                id: 'hot_1',
                siteKey: 'dj_a',
                siteName: '短剧源A',
                title: '初始热门推荐短剧',
                typeName: '短剧',
              ),
            ],
            'dj_b::20::1': const [],
          },
          searches: {
            'dj_a::逆袭': const [
              VodItem(
                id: 'sr_1',
                siteKey: 'dj_a',
                siteName: '短剧源A',
                title: '逆袭战神归来',
                typeName: '短剧',
                remarks: '全100集',
              ),
            ],
            'dj_b::逆袭': const [
              VodItem(
                id: 'sr_2',
                siteKey: 'dj_b',
                siteName: '综合源B',
                title: '逆袭动作大片',
                typeName: '动作片',
              ),
              VodItem(
                id: 'sr_3',
                siteKey: 'dj_b',
                siteName: '综合源B',
                title: '逆袭千金的复仇',
                typeName: '热门短剧',
                remarks: '全80集',
              ),
            ],
          },
        );

        final manager = SourceManager(storage: storage, cmsEngine: cms);
        addTearDown(manager.dispose);
        await manager.init();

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

        expect(find.text('初始热门推荐短剧'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭战神归来'), findsNothing);

        // Submit remote search for '逆袭'
        await tester.enterText(
          find.byKey(const ValueKey('duanju_search_input')),
          '逆袭',
        );
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        // Both short-drama sources were queried remotely
        expect(cms.searchedCalls, containsAll(['dj_a::逆袭', 'dj_b::逆袭']));
        // Remote short-drama results appear even though not on initial screen
        expect(find.text('逆袭战神归来'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭千金的复仇'), findsAtLeastNWidgets(1));
        // Non-short-drama movie from mixed site B is filtered out
        expect(find.text('逆袭动作大片'), findsNothing);

        // Filter search results to source B pill
        await tester.tap(find.byKey(const ValueKey('duanju_search_src_dj_b')));
        await tester.pumpAndSettle();
        expect(find.text('逆袭千金的复仇'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭战神归来'), findsNothing);

        // Clear search -> returns to browse recommendations
        await tester.tap(find.byKey(const ValueKey('duanju_search_clear_btn')));
        await tester.pumpAndSettle();
        expect(find.text('初始热门推荐短剧'), findsAtLeastNWidgets(1));
        expect(find.text('逆袭千金的复仇'), findsNothing);
      },
    );
  });

  group('3. Settings subscription URL import is additive (does not overwrite)', () {
    test('SourceManager.importSubscription appends new sites & lives and skips duplicates', () async {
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
      expect(res1.effectiveAddedLivesCount, 1);
      expect(manager.sites.map((s) => s.name).toList(), ['站源一']);
      expect(manager.liveSources.map((l) => l.name).toList(), ['直播源一']);

      final res2 = await manager.importSubscription('https://sub.test/link2.json');
      expect(res2.effectiveAddedSitesCount, 1);
      expect(res2.skippedDuplicateSitesCount, 1);
      expect(res2.effectiveAddedLivesCount, 1);
      expect(res2.skippedDuplicateLivesCount, 1);

      // Existing site 1 & live 1 are preserved untouched; site 2 & live 2 appended
      expect(manager.sites, hasLength(2));
      expect(manager.sites[0].key, 'vod_1');
      expect(manager.sites[0].name, '站源一');
      expect(manager.sites[1].key, 'vod_1_2');
      expect(manager.sites[1].name, '站源二');
      expect(manager.liveSources.map((l) => l.name).toList(), ['直播源一', '直播源二']);
    });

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
