import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/browse_page.dart';
import 'package:kineo/ui/pages/home_page.dart';
import 'package:kineo/ui/pages/library_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/poster_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubGridCmsEngine extends CmsSourceEngine {
  static final List<VodCategory> _cats = const [
    VodCategory(typeId: '1', typeName: '电影'),
    VodCategory(typeId: '2', typeName: '剧集'),
  ];

  static List<VodItem> _buildItems(SiteConfig site) {
    return List.generate(
      18,
      (i) => VodItem(
        id: 'vod_$i',
        siteKey: site.key,
        siteName: site.name,
        title: '测试影片 $i',
        posterUrl:
            'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p29367093$i.jpg',
        remarks: '4K HDR',
        score: '8.8',
      ),
    );
  }

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async {
    return HomePageData(categories: _cats, items: _buildItems(site));
  }

  @override
  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
  }) async {
    if (page > 1) return const [];
    return _buildItems(site);
  }
}

Future<({SourceManager manager, Directory tempDir})> _createSeededManager(
  WidgetTester tester,
) async {
  SharedPreferences.setMockInitialValues({});
  final tempDir = Directory.systemTemp.createTempSync('kineo_grid_clarity_');
  final manager = (await tester.runAsync(() async {
    final storage = StorageService(supportDirectory: tempDir);
    await storage.init();
    await storage.setDoubanScrapeEnabled(false);
    const site = SiteConfig(
      key: 'grid_site',
      name: '极速影院',
      type: SiteType.cmsJson,
      apiUrl: 'https://grid.example.invalid/api.php/provide/vod/',
    );
    await storage.saveSites([site]);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < 12; i++) {
      await storage.upsertWatchHistory(
        WatchHistoryItem(
          vodKey: 'grid_site:vod_$i',
          siteKey: 'grid_site',
          siteName: '极速影院',
          vodId: 'vod_$i',
          title: '历史影片 $i',
          posterUrl:
              'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p29367093$i.jpg',
          episodeName: '第1集',
          positionMs: 120000,
          durationMs: 3600000,
          updatedAt: now - i * 1000,
        ),
      );
      await storage.toggleFavorite(
        FavoriteItem(
          vodKey: 'grid_site:fav_$i',
          siteKey: 'grid_site',
          siteName: '极速影院',
          vodId: 'fav_$i',
          title: '收藏影片 $i',
          posterUrl:
              'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p29367093$i.jpg',
          remarks: '全30集',
          addedAt: now - i * 1000,
        ),
      );
    }
    final mgr = SourceManager(
      storage: storage,
      cmsEngine: _StubGridCmsEngine(),
    );
    await mgr.init();
    await mgr.setActiveSite('grid_site', refreshHome: true);
    return mgr;
  }))!;
  return (manager: manager, tempDir: tempDir);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PosterCard cover size parity & sharpness', () {
    test('resolveMemCacheWidth keeps supersampled 64px buckets & stays RAM-bounded', () {
      // 1x Linux/Windows desktop cards (160..185px) land in 576px bucket so
      // 540px Douban m_ratio_poster isn't software-downscaled to 200px.
      expect(
        PosterCard.resolveMemCacheWidth(logicalWidth: 185, devicePixelRatio: 1.0),
        576,
      );
      expect(
        PosterCard.resolveMemCacheWidth(logicalWidth: 172, devicePixelRatio: 1.0),
        576,
      );
      expect(
        PosterCard.resolveMemCacheWidth(logicalWidth: 185, devicePixelRatio: 2.0),
        576,
      );
      // Compact cards (Continue Watching 122px) stay crisp (>= 384px) without excess RAM.
      expect(
        PosterCard.resolveMemCacheWidth(logicalWidth: 122, devicePixelRatio: 1.0),
        448,
      );
      expect(
        PosterCard.resolveMemCacheWidth(logicalWidth: 135, devicePixelRatio: 3.0),
        576,
      );
      // Verify 64px quantization: minor drag widths don't thrash ImageCache keys.
      final w1 = PosterCard.resolveMemCacheWidth(
        logicalWidth: 170.2,
        devicePixelRatio: 1.0,
      );
      final w2 = PosterCard.resolveMemCacheWidth(
        logicalWidth: 184.9,
        devicePixelRatio: 1.0,
      );
      expect(w1, equals(w2));
    });

    test('resolveDisplayPosterUrl upgrades Douban s_ratio_poster to m_ratio_poster only', () {
      expect(
        PosterCard.resolveDisplayPosterUrl(
          'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p2936709341.jpg',
        ),
        'https://img2.doubanio.com/view/photo/m_ratio_poster/public/p2936709341.jpg',
      );
      expect(
        PosterCard.resolveDisplayPosterUrl(
          'https://img2.doubanio.com/view/photo/l_ratio_poster/public/p2936709341.jpg',
        ),
        'https://img2.doubanio.com/view/photo/l_ratio_poster/public/p2936709341.jpg',
      );
      expect(
        PosterCard.resolveDisplayPosterUrl(
          'https://cdn.example.com/view/photo/s_ratio_poster/public/p1.jpg',
        ),
        'https://cdn.example.com/view/photo/s_ratio_poster/public/p1.jpg',
      );
    });

    testWidgets(
      'BrowsePage (片库) and LibraryPage (片单) match HomePage (首页) cover size on 1920px desktop & 760px tablet',
      (tester) async {
        final env = await _createSeededManager(tester);
        addTearDown(() => env.tempDir.deleteSync(recursive: true));

        for (final viewport in const [
          Size(1920, 1080),
          Size(2560, 1440),
          Size(760, 900),
          Size(390, 844),
        ]) {
          tester.view.physicalSize = viewport;
          tester.view.devicePixelRatio = 1.0;

          // 1. Measure HomePage 热门推荐 poster cover rect
          await tester.pumpWidget(
            MaterialApp(
              theme: KineoTheme.dark(),
              home: Scaffold(
                body: HomePage(
                  sourceManager: env.manager,
                  onOpenDetail: (_) {},
                  onPlayItem: (_) {},
                  onResumeHistory: (_) {},
                  onGoSettings: () {},
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));

          final homeGrid = find.byType(SliverGrid).first;
          final homePoster = find.descendant(
            of: homeGrid,
            matching: find.byType(PosterCard),
          );
          expect(homePoster, findsWidgets);
          final homeCardSize = tester.getSize(homePoster.first);
          final homeCoverSize = tester.getSize(
            find.descendant(
              of: homePoster.first,
              matching: find.byType(AspectRatio),
            ),
          );
          expect(
            homeCardSize.width,
            lessThanOrEqualTo(
              viewport.width >= 840
                  ? PosterCard.gridMaxCrossAxisExtent(true) +
                      PosterCard.gridCrossAxisSpacing(true)
                  : PosterCard.gridMaxCrossAxisExtent(false) +
                      PosterCard.gridCrossAxisSpacing(false),
            ),
          );
          expect(tester.takeException(), isNull);

          // 2. Measure BrowsePage (片库) poster cover rect
          await tester.pumpWidget(
            MaterialApp(
              theme: KineoTheme.dark(),
              home: Scaffold(
                body: BrowsePage(
                  sourceManager: env.manager,
                  onOpenDetail: (_) {},
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));

          final browsePoster = find.byType(PosterCard).first;
          final browseCardSize = tester.getSize(browsePoster);
          final browseCoverSize = tester.getSize(
            find.descendant(
              of: browsePoster,
              matching: find.byType(AspectRatio),
            ),
          );
          expect(
            browseCardSize.width,
            closeTo(homeCardSize.width, 0.5),
            reason: 'BrowsePage width must match HomePage at $viewport',
          );
          expect(
            browseCoverSize.height,
            closeTo(homeCoverSize.height, 0.5),
            reason: 'BrowsePage 2:3 cover height must match HomePage at $viewport',
          );
          expect(tester.takeException(), isNull);

          // 3. Measure LibraryPage (片单) History & Favorites poster cover rects
          await tester.pumpWidget(
            MaterialApp(
              theme: KineoTheme.dark(),
              home: Scaffold(
                body: LibraryPage(
                  sourceManager: env.manager,
                  onResumeHistory: (_) {},
                  onOpenDetail: (_) {},
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));

          final historyPoster = find.byType(PosterCard).first;
          final historyCoverSize = tester.getSize(
            find.descendant(
              of: historyPoster,
              matching: find.byType(AspectRatio),
            ),
          );
          expect(
            historyCoverSize.width,
            closeTo(homeCoverSize.width, 0.5),
            reason: 'LibraryPage history cover width must match HomePage at $viewport',
          );
          expect(
            historyCoverSize.height,
            closeTo(homeCoverSize.height, 0.5),
            reason: 'LibraryPage history cover height must match HomePage at $viewport',
          );
          expect(tester.takeException(), isNull);

          // Switch to 我的收藏 segment
          await tester.tap(find.byKey(const ValueKey('library_seg_favorites')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));

          final favPoster = find.byType(PosterCard).first;
          final favCoverSize = tester.getSize(
            find.descendant(
              of: favPoster,
              matching: find.byType(AspectRatio),
            ),
          );
          expect(
            favCoverSize.width,
            closeTo(homeCoverSize.width, 0.5),
            reason: 'LibraryPage favorites cover width must match HomePage at $viewport',
          );
          expect(
            favCoverSize.height,
            closeTo(homeCoverSize.height, 0.5),
            reason: 'LibraryPage favorites cover height must match HomePage at $viewport',
          );
          expect(tester.takeException(), isNull);
        }

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );

    testWidgets(
      'PosterCard upgrades s_ratio_poster, uses FilterQuality.medium & omits maxWidthDiskCache',
      (tester) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: GridView.builder(
                gridDelegate: PosterCard.gridDelegate(isWide: true),
                itemCount: 4,
                itemBuilder: (_, i) => PosterCard(
                  title: '高清海报 $i',
                  posterUrl:
                      'https://img2.doubanio.com/view/photo/s_ratio_poster/public/p2936709341.jpg',
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final cni = tester.widget<CachedNetworkImage>(
          find.byType(CachedNetworkImage).first,
        );
        expect(
          cni.imageUrl,
          'https://img2.doubanio.com/view/photo/m_ratio_poster/public/p2936709341.jpg',
        );
        expect(cni.memCacheWidth, 576);
        expect(cni.maxWidthDiskCache, isNull);
        expect(cni.filterQuality, FilterQuality.medium);
      },
    );

    testWidgets(
      'BrowsePage dynamic first-row ArrowUp intercepts even on rightmost column at 1920px',
      (tester) async {
        final env = await _createSeededManager(tester);
        addTearDown(() => env.tempDir.deleteSync(recursive: true));

        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: BrowsePage(
                sourceManager: env.manager,
                onOpenDetail: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // Open filter drawer
        await tester.tap(find.byKey(const ValueKey('browse_filter_toggle')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byKey(const ValueKey('browse_filter_drawer')), findsOneWidget);

        // At 1920px (1856px grid width), maxCrossAxisExtent=185 & spacing=16 => 10 columns!
        // Focus poster index 8 (9th column, still first row) and press ArrowUp.
        final poster9Focus = Focus.of(
          tester.element(
            find.descendant(
              of: find.byType(PosterCard).at(8),
              matching: find.byType(MouseRegion),
            ),
          ),
        );
        poster9Focus.requestFocus();
        await tester.pump();
        expect(poster9Focus.hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();

        final applyFocus = Focus.of(
          tester.element(
            find.descendant(
              of: find.byKey(const ValueKey('browse_filter_apply')),
              matching: find.byType(MouseRegion),
            ),
          ),
        );
        expect(applyFocus.hasFocus, isTrue);
      },
    );
  });
}
