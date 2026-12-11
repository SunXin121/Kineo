import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/metadata/media_meta_service.dart';
import 'package:kineo/core/models/media_meta.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/library_page.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/shell/kineo_shell.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/player_media_showcase.dart';
import 'package:kineo/ui/widgets/poster_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ControlledDetailCmsEngine extends CmsSourceEngine {
  _ControlledDetailCmsEngine({
    required this.homeItems,
    required this.onFetchDetail,
  });

  final List<VodItem> homeItems;
  final Future<VodItem?> Function(SiteConfig site, String vodId) onFetchDetail;
  int detailCallCount = 0;

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async =>
      HomePageData(items: homeItems);

  @override
  Future<VodItem?> fetchDetail(SiteConfig site, String vodId) {
    detailCallCount++;
    return onFetchDetail(site, vodId);
  }
}

class _NoopMetaService extends MediaMetaService {
  _NoopMetaService({required super.storage});

  @override
  Future<MediaMeta?> fetchMeta(String rawTitle, {String rawYear = ''}) async =>
      null;

  @override
  Future<DoubanCommentsPage> fetchDoubanComments({
    String? doubanId,
    String title = '',
    String rawYear = '',
    String mediaType = 'movie',
    String sort = 'hot',
    int start = 0,
    int limit = 10,
  }) async =>
      const DoubanCommentsPage(
        doubanId: '',
        comments: [],
        total: 0,
        start: 0,
        limit: 10,
        hasMore: false,
      );

  @override
  Future<SmartRecommendationsResult> fetchSmartRecommendations({
    required String title,
    String? doubanId,
    int? tmdbId,
    String mediaType = 'movie',
    String year = '',
    String mode = 'mixed',
  }) async =>
      const SmartRecommendationsResult(
        mode: 'mixed',
        items: [],
      );
}

VodItem _buildLoadedVod({
  String id = 'vod_1',
  String title = '三体',
  int episodeCount = 6,
}) {
  return VodItem(
    id: id,
    siteKey: 'cms1',
    siteName: '极速影院',
    title: title,
    year: '2023',
    playSources: [
      PlaySource(
        name: '高清直链',
        episodes: [
          for (var i = 1; i <= episodeCount; i++)
            PlayEpisode(
              name: '第$i集',
              url: 'https://cdn.invalid/$id/ep$i.m3u8',
            ),
        ],
      ),
    ],
  );
}

Future<({StorageService storage, SourceManager manager, Directory tempDir})>
    _createHistoryShellEnv({
  required Future<VodItem?> Function(SiteConfig site, String vodId)
      onFetchDetail,
  List<WatchHistoryItem>? historyItems,
}) async {
  SharedPreferences.setMockInitialValues({});
  final tempDir = Directory.systemTemp.createTempSync('kineo_hist_trans_');
  final storage = StorageService(supportDirectory: tempDir);
  await storage.init();
  await storage.setDoubanScrapeEnabled(false);

  const site = SiteConfig(
    key: 'cms1',
    name: '极速影院',
    type: SiteType.cmsJson,
    apiUrl: 'https://cms1.invalid/api',
  );
  await storage.saveSites([site]);
  await storage.setActiveSiteKey('cms1');

  final homeVod = _buildLoadedVod(id: 'home_hero', title: '流浪地球');
  await storage.writeHomeSnapshot('cms1', HomePageData(items: [homeVod]));

  final records = historyItems ??
      [
        WatchHistoryItem(
          vodKey: 'cms1::vod_1',
          siteKey: 'cms1',
          siteName: '极速影院',
          vodId: 'vod_1',
          title: '三体',
          episodeName: '第3集',
          episodeIndex: 2,
          routeIndex: 0,
          positionMs: 185000,
          durationMs: 2700000,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          year: '2023',
        ),
      ];
  for (final rec in records) {
    await storage.upsertWatchHistory(rec);
  }

  final cms = _ControlledDetailCmsEngine(
    homeItems: [homeVod],
    onFetchDetail: onFetchDetail,
  );
  final manager = SourceManager(
    storage: storage,
    cmsEngine: cms,
    mediaMetaService: _NoopMetaService(storage: storage),
  );
  await manager.init();
  return (storage: storage, manager: manager, tempDir: tempDir);
}

void main() {
  group('History -> PlayerPage transition & click responsiveness', () {
    testWidgets(
      'tapping HomePage history card opens PlayerPage immediately before network loadDetail completes, defers below-fold mount during transition, and populates episodes once resolved',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final detailCompleter = Completer<VodItem?>();
        final env = (await tester.runAsync(
          () => _createHistoryShellEnv(
            onFetchDetail: (_, _) => detailCompleter.future,
          ),
        ))!;
        addTearDown(() => env.tempDir.deleteSync(recursive: true));

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: KineoShell(
              sourceManager: env.manager,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        final historyCard = find.byKey(const ValueKey('home_history_cms1::vod_1'));
        expect(historyCard, findsOneWidget);

        // Single tap opens PlayerPage on the VERY FIRST FRAME without waiting
        // for `detailCompleter`!
        await tester.tap(historyCard);
        await tester.pump();

        expect(find.byType(PlayerPage), findsOneWidget);
        expect(find.text('正在加载剧集列表...'), findsOneWidget);

        // Mid-transition (100ms < 260ms): below-the-fold showcase is deferred
        // so the entrance transition stays lightweight and jitter-free.
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(PlayerMediaShowcase), findsNothing);

        // After the 260ms KineoPageTransitionsBuilder settles, below-the-fold
        // showcase mounts cleanly.
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.byType(PlayerMediaShowcase), findsOneWidget);

        // Resolve the slow detail request: episodes populate cleanly.
        detailCompleter.complete(_buildLoadedVod(id: 'vod_1', title: '三体'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('正在加载剧集列表...'), findsNothing);
        expect(find.text('1-6'), findsOneWidget);
        expect(find.text('1'), findsOneWidget);
        expect(find.text('3'), findsOneWidget);
        expect(find.text('6'), findsWidgets);
      },
    );

    testWidgets(
      'switching back via left rail or popping PlayerPage allows immediate next single-tap on LibraryPage history without stale lock-out',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final env = (await tester.runAsync(
          () => _createHistoryShellEnv(
            onFetchDetail: (_, id) async => _buildLoadedVod(id: id, title: '三体'),
            historyItems: [
              WatchHistoryItem(
                vodKey: 'cms1::vod_1',
                siteKey: 'cms1',
                siteName: '极速影院',
                vodId: 'vod_1',
                title: '三体',
                episodeName: '第2集',
                episodeIndex: 1,
                positionMs: 90000,
                durationMs: 2400000,
                updatedAt: 2000,
              ),
              WatchHistoryItem(
                vodKey: 'cms1::vod_2',
                siteKey: 'cms1',
                siteName: '极速影院',
                vodId: 'vod_2',
                title: '沙丘',
                episodeName: '正片',
                episodeIndex: 0,
                positionMs: 120000,
                durationMs: 7200000,
                updatedAt: 1000,
              ),
            ],
          ),
        ))!;
        addTearDown(() => env.tempDir.deleteSync(recursive: true));

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: KineoShell(
              sourceManager: env.manager,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // 1. Open PlayerPage from Home history.
        await tester.tap(find.byKey(const ValueKey('home_history_cms1::vod_1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(PlayerPage), findsOneWidget);

        // 2. Tap Library tab icon on the left rail to pop PlayerPage and switch
        // to LibraryPage, then IMMEDIATELY tap a history item on LibraryPage
        // (even while the previous route's pop transition is still running!).
        await tester.tap(find.byIcon(Icons.bookmarks_outlined));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(find.byType(LibraryPage), findsOneWidget);

        final libHistoryCard =
            find.byKey(const ValueKey('library_history_cms1::vod_2'));
        expect(libHistoryCard, findsOneWidget);
        await tester.tap(libHistoryCard);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Single tap MUST open PlayerPage immediately with zero swallowed click!
        expect(find.byType(PlayerPage), findsOneWidget);
      },
    );

    testWidgets(
      'PosterCard responds to taps on transparent gap and whitespace beside short title (HitTestBehavior.opaque)',
      (tester) async {
        var tapCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: Center(
                child: PosterCard(
                  key: const ValueKey('short_title_card'),
                  width: 140,
                  title: '沙丘',
                  subtitle: '已看 05:00',
                  onTap: () => tapCount++,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final rect = tester.getRect(find.byKey(const ValueKey('short_title_card')));
        // 1. Tap the blank right side next to the short title near bottom-right.
        await tester.tapAt(Offset(rect.right - 8, rect.bottom - 18));
        await tester.pump();
        expect(tapCount, 1);

        // 2. Tap the 8px gap right beneath the 2:3 poster (poster height = 140 * 1.5 = 210).
        await tester.tapAt(Offset(rect.center.dx, rect.top + 214));
        await tester.pump();
        expect(tapCount, 2);
      },
    );

    testWidgets(
      'Mobile KineoShell keeps nested Navigator viewport constant with zero chrome layout jump during history -> PlayerPage transition',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final env = (await tester.runAsync(
          () => _createHistoryShellEnv(
            onFetchDetail: (_, id) async => _buildLoadedVod(id: id, title: '三体'),
          ),
        ))!;
        addTearDown(() => env.tempDir.deleteSync(recursive: true));

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: KineoShell(
              sourceManager: env.manager,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // Nested content Navigator sits inside KineoShell and spans the full
        // 390x844 screen both before and during route transition.
        final contentNavFinder = find.descendant(
          of: find.byType(KineoShell),
          matching: find.byType(Navigator),
        );
        expect(contentNavFinder, findsOneWidget);
        final sizeBefore = tester.getSize(contentNavFinder);
        expect(sizeBefore, const Size(390, 844));

        await tester.tap(find.byKey(const ValueKey('home_history_cms1::vod_1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        expect(find.byType(PlayerPage), findsOneWidget);
        expect(tester.getSize(contentNavFinder), sizeBefore);

        await tester.pump(const Duration(milliseconds: 260));
        expect(tester.getSize(contentNavFinder), sizeBefore);
      },
    );

    testWidgets(
      'PlayerPage surfaces error + retry when deferred history detail load fails, and retry loads episodes cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var attempts = 0;
        final env = (await tester.runAsync(
          () => _createHistoryShellEnv(
            onFetchDetail: (_, id) async {
              attempts++;
              if (attempts == 1) {
                throw StateError('network timeout');
              }
              return _buildLoadedVod(id: id, title: '三体', episodeCount: 4);
            },
          ),
        ))!;
        addTearDown(() => env.tempDir.deleteSync(recursive: true));

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: KineoShell(
              sourceManager: env.manager,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        await tester.tap(find.byKey(const ValueKey('home_history_cms1::vod_1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byType(PlayerPage), findsOneWidget);
        expect(find.byKey(const ValueKey('player_error_retry_btn')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('player_error_switch_source_btn')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('player_error_retry_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(const ValueKey('player_error_card')), findsNothing);
        expect(find.text('1-4'), findsOneWidget);
        expect(find.text('1'), findsOneWidget);
        expect(find.text('4'), findsWidgets);
      },
    );
  });
}
