import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/cloud/pan_resolver.dart';
import 'package:kineo/core/cloud/quark_drive.dart';
import 'package:kineo/core/metadata/media_meta_service.dart';
import 'package:kineo/core/models/media_meta.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/http_client.dart';
import 'package:kineo/ui/pages/home_page.dart';
import 'package:kineo/ui/pages/library_page.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/shell/kineo_shell.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/poster_card.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FnAdapter implements HttpClientAdapter {
  _FnAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      _handler(options);

  @override
  void close({bool force = false}) {}
}

class _StubCoverMetaService extends MediaMetaService {
  _StubCoverMetaService({
    required super.storage,
    required this.postersByTitle,
  });

  final Map<String, String> postersByTitle;
  int fetchCalls = 0;

  @override
  Future<MediaMeta?> fetchMeta(String rawTitle, {String rawYear = ''}) async {
    fetchCalls++;
    for (final entry in postersByTitle.entries) {
      if (rawTitle.contains(entry.key)) {
        return MediaMeta(
          cleanTitle: entry.key,
          doubanId: '26647087',
          tmdbId: 108545,
          mediaType: 'tv',
          posterUrl: entry.value,
          year: '2023',
          rating: 8.8,
          cachedAt: DateTime.now().millisecondsSinceEpoch,
          source: MediaMeta.sourceDouban,
        );
      }
    }
    return null;
  }

  @override
  Future<DoubanCommentsPage> fetchDoubanComments({
    String? doubanId,
    required String title,
    String rawYear = '',
    String mediaType = 'movie',
    int start = 0,
    int limit = 20,
    String sort = 'hot',
  }) async {
    return DoubanCommentsPage(
      comments: const [],
      total: 0,
      start: start,
      limit: limit,
      hasMore: false,
      channel: 'stub',
      doubanId: doubanId ?? '',
    );
  }

  @override
  Future<SmartRecommendationsResult> fetchSmartRecommendations({
    required String title,
    String? doubanId,
    int? tmdbId,
    String mediaType = 'movie',
    String year = '',
    String mode = 'mixed',
  }) async {
    return SmartRecommendationsResult(
      mode: mode,
      resolvedSources: const ['stub'],
      items: const [],
    );
  }
}

class _StubSingleCmsEngine extends CmsSourceEngine {
  _StubSingleCmsEngine(this.vod);

  final VodItem vod;

  @override
  Future<HomePageData> fetchHome(SiteConfig site) async => HomePageData(
        items: [vod],
      );

  @override
  Future<VodItem?> fetchDetail(SiteConfig site, String vodId) async => vod;
}

void main() {
  group('Multi-resolution cloud episodes splitting & deduplication', () {
    test(
      'splits folder-separated 4K and 1080P cloud episodes into distinct highest-first routes with zero duplicate 1 1 2 2',
      () async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_pan_split_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        final adapter = _FnAdapter((options) async {
          final url = options.uri.toString();
          if (url.contains('sharepage/token')) {
            return ResponseBody.fromString(
              jsonEncode({
                'status': 200,
                'data': {'stoken': 'st_multi'},
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          if (url.contains('pdir_fid=0')) {
            return ResponseBody.fromString(
              jsonEncode({
                'status': 200,
                'data': {
                  'list': [
                    {
                      'fid': 'dir_root',
                      'file_name': '三体',
                      'share_fid_token': 't_root',
                      'dir': true,
                    },
                  ],
                },
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          if (url.contains('pdir_fid=dir_root')) {
            return ResponseBody.fromString(
              jsonEncode({
                'status': 200,
                'data': {
                  'list': [
                    {
                      'fid': 'dir_1080',
                      'file_name': '1080P',
                      'share_fid_token': 't_1080',
                      'dir': true,
                    },
                    {
                      'fid': 'dir_4k',
                      'file_name': '4K臻彩',
                      'share_fid_token': 't_4k',
                      'dir': true,
                    },
                  ],
                },
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          if (url.contains('pdir_fid=dir_1080')) {
            return ResponseBody.fromString(
              jsonEncode({
                'status': 200,
                'data': {
                  'list': [
                    {
                      'fid': 'f_1080_1',
                      'file_name': '三体.S01E01.mp4',
                      'share_fid_token': 'tok1',
                      'size': 800 * 1024 * 1024,
                      'dir': false,
                    },
                    {
                      'fid': 'f_1080_2',
                      'file_name': '三体.S01E02.mp4',
                      'share_fid_token': 'tok2',
                      'size': 820 * 1024 * 1024,
                      'dir': false,
                    },
                  ],
                },
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          if (url.contains('pdir_fid=dir_4k')) {
            return ResponseBody.fromString(
              jsonEncode({
                'status': 200,
                'data': {
                  'list': [
                    {
                      'fid': 'f_4k_1',
                      'file_name': '三体.S01E01.mkv',
                      'share_fid_token': 'tok3',
                      'size': 3200 * 1024 * 1024,
                      'dir': false,
                    },
                    {
                      'fid': 'f_4k_2',
                      'file_name': '三体.S01E02.mkv',
                      'share_fid_token': 'tok4',
                      'size': 3300 * 1024 * 1024,
                      'dir': false,
                    },
                  ],
                },
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          return ResponseBody.fromString('{}', 404);
        });

        final dio = Dio(BaseOptions(responseType: ResponseType.plain))
          ..httpClientAdapter = adapter;
        final quark = QuarkDriveEngine(httpClient: HttpClient(dio: dio));
        final resolver = PanResolver(storage: storage, quarkDrive: quark);
        final manager = SourceManager(storage: storage, panResolver: resolver);
        await manager.init();

        final vod = await manager.buildPlayableVodFromPanLink(
          shareUrl: 'https://pan.quark.cn/s/multi4k1080',
        );

        // Title inferred from common root folder when caller passed empty title!
        expect(vod.title, '三体');
        expect(vod.remarks, '共 2 集');
        expect(vod.playSources, hasLength(2));
        // Highest quality route pinned first.
        expect(vod.playSources[0].name, '夸克网盘 · 4K 臻彩');
        expect(
          vod.playSources[0].episodes.map((e) => e.panFid).toList(),
          ['f_4k_1', 'f_4k_2'],
        );
        expect(vod.playSources[1].name, '夸克网盘 · 1080P');
        expect(
          vod.playSources[1].episodes.map((e) => e.panFid).toList(),
          ['f_1080_1', 'f_1080_2'],
        );
      },
    );

    test(
      'handles flat multi-resolution, same-quality dedup, non-colliding mixed quality, multi-season, and decoy clips',
      () {
        // 1. Flat folder with DV / HDR / 1080P colliding episodes
        final flatMulti = [
          const PlayEpisode(
            name: '庆余年.E01.1080p',
            url: 'https://pan.quark.cn/s/a',
            panProvider: 'quark',
            panFid: '1080_1',
            panFileName: '庆余年.E01.1080p.mp4',
          ),
          const PlayEpisode(
            name: '庆余年.E01.2160p.HDR',
            url: 'https://pan.quark.cn/s/a',
            panProvider: 'quark',
            panFid: 'hdr_1',
            panFileName: '庆余年.E01.2160p.HDR.mkv',
          ),
          const PlayEpisode(
            name: '庆余年.E01.2160p.DV',
            url: 'https://pan.quark.cn/s/a',
            panProvider: 'quark',
            panFid: 'dv_1',
            panFileName: '庆余年.E01.2160p.DV.mkv',
          ),
          const PlayEpisode(
            name: '庆余年.E02.1080p',
            url: 'https://pan.quark.cn/s/a',
            panProvider: 'quark',
            panFid: '1080_2',
            panFileName: '庆余年.E02.1080p.mp4',
          ),
          const PlayEpisode(
            name: '庆余年.E02.2160p.HDR',
            url: 'https://pan.quark.cn/s/a',
            panProvider: 'quark',
            panFid: 'hdr_2',
            panFileName: '庆余年.E02.2160p.HDR.mkv',
          ),
          const PlayEpisode(
            name: '庆余年.E02.2160p.DV',
            url: 'https://pan.quark.cn/s/a',
            panProvider: 'quark',
            panFid: 'dv_2',
            panFileName: '庆余年.E02.2160p.DV.mkv',
          ),
        ];
        final flatSources = PanResolver.groupEpisodesByVersion(
          flatMulti,
          baseSourceName: '夸克网盘',
        );
        expect(flatSources.map((s) => s.name).toList(), [
          '夸克网盘 · 4K 杜比视界',
          '夸克网盘 · 4K HDR',
          '夸克网盘 · 1080P',
        ]);
        for (final src in flatSources) {
          expect(src.episodes, hasLength(2));
        }

        // 2. Duplicate copies at the same quality -> deduplicated keeping larger MKV
        final sameQualityDupes = [
          const PlayEpisode(
            name: '剧名.第01集.4K',
            url: 'https://pan.quark.cn/s/b',
            panProvider: 'quark',
            panFid: 'small_1',
            panFileName: '剧名.第01集.4K.mp4',
            panFileSize: 1000 * 1024 * 1024,
          ),
          const PlayEpisode(
            name: '剧名.第01集.4K',
            url: 'https://pan.quark.cn/s/b',
            panProvider: 'quark',
            panFid: 'big_1',
            panFileName: '剧名.第01集.4K.mkv',
            panFileSize: 3000 * 1024 * 1024,
          ),
          const PlayEpisode(
            name: '剧名.第02集.4K',
            url: 'https://pan.quark.cn/s/b',
            panProvider: 'quark',
            panFid: 'small_2',
            panFileName: '剧名.第02集.4K.mp4',
            panFileSize: 1000 * 1024 * 1024,
          ),
          const PlayEpisode(
            name: '剧名.第02集.4K',
            url: 'https://pan.quark.cn/s/b',
            panProvider: 'quark',
            panFid: 'big_2',
            panFileName: '剧名.第02集.4K.mkv',
            panFileSize: 3100 * 1024 * 1024,
          ),
        ];
        final dedupSources = PanResolver.groupEpisodesByVersion(
          sameQualityDupes,
          baseSourceName: '夸克网盘',
        );
        expect(dedupSources, hasLength(1));
        expect(
          dedupSources.single.episodes.map((e) => e.panFid).toList(),
          ['big_1', 'big_2'],
        );

        // 3. Mixed quality WITHOUT overlapping episode numbers stays in 1 route
        final nonColliding = [
          const PlayEpisode(
            name: 'S01E01.4K',
            url: 'https://pan.quark.cn/s/c',
            panProvider: 'quark',
            panFid: 'e1',
            panFileName: 'S01E01.4K.mkv',
          ),
          const PlayEpisode(
            name: 'S01E02.1080P',
            url: 'https://pan.quark.cn/s/c',
            panProvider: 'quark',
            panFid: 'e2',
            panFileName: 'S01E02.1080P.mp4',
          ),
          const PlayEpisode(
            name: 'S01E03.4K',
            url: 'https://pan.quark.cn/s/c',
            panProvider: 'quark',
            panFid: 'e3',
            panFileName: 'S01E03.4K.mkv',
          ),
        ];
        final singleSource = PanResolver.groupEpisodesByVersion(
          nonColliding,
          baseSourceName: '夸克网盘',
        );
        expect(singleSource, hasLength(1));
        expect(singleSource.single.episodes, hasLength(3));

        // 4. Multi-season share splits cleanly by season ascending
        final multiSeason = [
          const PlayEpisode(
            name: 'S02E01.4K',
            url: 'https://pan.quark.cn/s/d',
            panProvider: 'quark',
            panFid: 's2e1',
            panFileName: 'S02E01.4K.mkv',
            panFolderPath: '权游/第二季',
          ),
          const PlayEpisode(
            name: 'S01E01.4K',
            url: 'https://pan.quark.cn/s/d',
            panProvider: 'quark',
            panFid: 's1e1',
            panFileName: 'S01E01.4K.mkv',
            panFolderPath: '权游/第一季',
          ),
          const PlayEpisode(
            name: 'S01E02.4K',
            url: 'https://pan.quark.cn/s/d',
            panProvider: 'quark',
            panFid: 's1e2',
            panFileName: 'S01E02.4K.mkv',
            panFolderPath: '权游/第一季',
          ),
          const PlayEpisode(
            name: 'S02E02.4K',
            url: 'https://pan.quark.cn/s/d',
            panProvider: 'quark',
            panFid: 's2e2',
            panFileName: 'S02E02.4K.mkv',
            panFolderPath: '权游/第二季',
          ),
        ];
        final seasonSources = PanResolver.groupEpisodesByVersion(
          multiSeason,
          baseSourceName: '夸克网盘',
        );
        expect(seasonSources, hasLength(2));
        expect(seasonSources[0].name, contains('第1季'));
        expect(seasonSources[1].name, contains('第2季'));
        expect(seasonSources[0].episodes.map((e) => e.panFid), ['s1e1', 's1e2']);
        expect(seasonSources[1].episodes.map((e) => e.panFid), ['s2e1', 's2e2']);

        // 5. Space-separated episode numbers + decoy clip dropped
        final spaceNumbered = [
          const PlayEpisode(
            name: '狂飙 1 4K',
            url: 'https://pan.quark.cn/s/e',
            panProvider: 'quark',
            panFid: 'k4_1',
            panFileName: '狂飙 1 4K.mkv',
            panFileSize: 2000 * 1024 * 1024,
          ),
          const PlayEpisode(
            name: '狂飙 2 4K',
            url: 'https://pan.quark.cn/s/e',
            panProvider: 'quark',
            panFid: 'k4_2',
            panFileName: '狂飙 2 4K.mkv',
            panFileSize: 2000 * 1024 * 1024,
          ),
          const PlayEpisode(
            name: '狂飙 1 1080P',
            url: 'https://pan.quark.cn/s/e',
            panProvider: 'quark',
            panFid: 'k10_1',
            panFileName: '狂飙 1 1080P.mp4',
            panFileSize: 800 * 1024 * 1024,
          ),
          const PlayEpisode(
            name: '狂飙 2 1080P',
            url: 'https://pan.quark.cn/s/e',
            panProvider: 'quark',
            panFid: 'k10_2',
            panFileName: '狂飙 2 1080P.mp4',
            panFileSize: 800 * 1024 * 1024,
          ),
          const PlayEpisode(
            name: '防失联公众号',
            url: 'https://pan.quark.cn/s/e',
            panProvider: 'quark',
            panFid: 'ad',
            panFileName: '防失联公众号.mp4',
            panFileSize: 500 * 1024,
          ),
        ];
        final spaceSources = PanResolver.groupEpisodesByVersion(
          spaceNumbered,
          baseSourceName: '夸克网盘',
        );
        expect(spaceSources.map((s) => s.name).toList(), [
          '夸克网盘 · 4K',
          '夸克网盘 · 1080P',
        ]);
        expect(spaceSources[0].episodes, hasLength(2));
        expect(spaceSources[1].episodes, hasLength(2));
      },
    );
  });

  group('KineoShell embedded PlayerPage rail, right panel & Home-matched width',
      () {
    testWidgets(
      'keeps left navigation rail & right panel visible on PlayerPage, matches HomePage full width (>1680px), and hides rail in fullscreen',
      (tester) async {
        tester.view.physicalSize = const Size(2000, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_shell_play_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final manager = (await tester.runAsync(() async {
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

          final panEpisodes = [
            for (var i = 1; i <= 6; i++) ...[
              PlayEpisode(
                name: '三体.S01E0$i.4K',
                url: 'https://pan.quark.cn/s/test123',
                panProvider: 'quark',
                panFid: '4k_$i',
                panFileName: '三体.S01E0$i.4K.mkv',
                panFolderPath: '三体/4K',
              ),
              PlayEpisode(
                name: '三体.S01E0$i.1080P',
                url: 'https://pan.quark.cn/s/test123',
                panProvider: 'quark',
                panFid: '1080_$i',
                panFileName: '三体.S01E0$i.1080P.mp4',
                panFolderPath: '三体/1080P',
              ),
            ],
          ];
          final groupedSources = PanResolver.groupEpisodesByVersion(
            panEpisodes,
            baseSourceName: '夸克网盘',
          );
          final vod = VodItem(
            id: 'santi_1',
            siteKey: 'cms1',
            siteName: '极速影院',
            title: '三体',
            remarks: '共 6 集',
            year: '2023',
            playSources: groupedSources,
          );
          await storage.writeHomeSnapshot('cms1', HomePageData(items: [vod]));

          final mgr = SourceManager(
            storage: storage,
            cmsEngine: _StubSingleCmsEngine(vod),
            mediaMetaService: _StubCoverMetaService(
              storage: storage,
              postersByTitle: const {},
            ),
          );
          await mgr.init();
          return mgr;
        }))!;

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: KineoShell(
              sourceManager: manager,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Left navigation rail is 72px wide; HomePage fills remaining 1928px.
        expect(find.byKey(const ValueKey('kineo_wide_rail')), findsOneWidget);
        expect(tester.getSize(find.byKey(const ValueKey('kineo_wide_rail'))).width, 72.0);
        final homeWidth = tester.getSize(find.byType(HomePage)).width;
        expect(homeWidth, 1928.0);

        // Open PlayerPage directly from HomePage's primary CTA.
        await tester.tap(find.text('立即播放'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // 1. Left navigation rail is STILL visible alongside PlayerPage!
        expect(find.byKey(const ValueKey('kineo_wide_rail')), findsOneWidget);
        // 2. Right 3-tab panel (选集 / 换源 / 弹幕) is STILL visible!
        expect(find.byKey(const ValueKey('player_tab_episodes')), findsOneWidget);
        // 3. PlayerPage matches HomePage full content width (no 1680px cap!):
        //    HomePage = 1928px with 32px left + 32px right padding => 1864px inner width.
        final playerWidth = tester.getSize(find.byType(PlayerPage)).width;
        final playerInnerWidth =
            tester.getSize(find.byKey(const ValueKey('player_embedded_content'))).width;
        expect(playerWidth, homeWidth);
        expect(playerInnerWidth, homeWidth - 64.0);
        expect(playerInnerWidth, greaterThan(1680.0));

        // 4. Episode grid shows clean single `1`..`6` (NO duplicate `1 1 2 2`) + quality route switcher!
        expect(find.text('1'), findsOneWidget);
        expect(find.text('2'), findsOneWidget);
        expect(find.text('4K 6'), findsOneWidget);
        expect(find.text('1080P 6'), findsOneWidget);

        // 5. Entering Theater Fullscreen hides BOTH the left rail and the right panel,
        //    and expands PlayerPage to full 2000px viewport width.
        await tester.tap(find.byKey(const ValueKey('osd_theater_fullscreen_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('kineo_wide_rail')), findsNothing);
        expect(find.byKey(const ValueKey('player_tab_episodes')), findsNothing);
        expect(tester.getSize(find.byType(PlayerPage)).width, 2000.0);

        // Exiting Theater Fullscreen restores both left rail and right panel!
        await tester.tap(find.byKey(const ValueKey('osd_theater_fullscreen_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('kineo_wide_rail')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_tab_episodes')), findsOneWidget);
        expect(tester.getSize(find.byType(PlayerPage)).width, homeWidth);

        // 6. Tapping a tab icon on the left rail cleanly pops PlayerPage and opens that tab!
        await tester.tap(find.byIcon(Icons.bookmarks_outlined));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(find.byType(PlayerPage), findsNothing);
        expect(find.byType(LibraryPage), findsOneWidget);
      },
    );
  });

  group('Scraped cover persistence & backfill for cloud-drive watch history',
      () {
    testWidgets(
      'backfills missing cloud-drive covers onto HomePage Continue Watching and LibraryPage History without clobbering progress',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_cover_bf_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        const scrapedUrl =
            'https://img9.doubanio.com/view/photo/s_ratio_poster/public/p2886066261.jpg';
        final metaService = _StubCoverMetaService(
          storage: storage,
          postersByTitle: {'三体': scrapedUrl},
        );

        await storage.saveSites(const [
          SiteConfig(
            key: 'cms1',
            name: '测试站',
            type: SiteType.cmsJson,
            apiUrl: 'https://cms1.invalid/api',
          ),
        ]);

        // Seed a coverless PanSou cloud-drive watch history record.
        await storage.upsertWatchHistory(
          const WatchHistoryItem(
            vodKey: 'pansou::quark_abc123',
            siteKey: 'pansou',
            siteName: '盘搜 · 夸克网盘',
            vodId: 'quark_abc123',
            title: '三体',
            posterUrl: '',
            episodeName: '三体.S01E03.4K',
            episodeIndex: 2,
            routeIndex: 0,
            positionMs: 420000,
            durationMs: 2700000,
            updatedAt: 1700000000000,
            totalEpisodes: 30,
            shareUrl: 'https://pan.quark.cn/s/abc123',
            panProvider: 'quark',
            routeName: '夸克网盘 · 4K',
          ),
        );

        final manager = SourceManager(
          storage: storage,
          mediaMetaService: metaService,
        );
        await manager.init();

        // Mount HomePage -> automatically backfills the missing cloud cover!
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: HomePage(
                sourceManager: manager,
                onOpenDetail: (_) {},
                onPlayItem: (_) {},
                onResumeHistory: (_) {},
                onGoSettings: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final updatedHistory = storage.getWatchHistory();
        expect(updatedHistory, hasLength(1));
        expect(updatedHistory.first.posterUrl, scrapedUrl);
        expect(updatedHistory.first.positionMs, 420000);
        expect(updatedHistory.first.episodeIndex, 2);
        expect(updatedHistory.first.updatedAt, 1700000000000);
        expect(updatedHistory.first.year, '2023');
        expect(updatedHistory.first.tmdbId, '108545');

        final homeCard = tester.widget<PosterCard>(find.byType(PosterCard).first);
        expect(homeCard.posterUrl, scrapedUrl);
        expect(homeCard.isPanSource, isTrue);

        // Mount LibraryPage -> history card ALSO renders the scraped cover!
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: Scaffold(
              body: LibraryPage(
                sourceManager: manager,
                onResumeHistory: (_) {},
                onOpenDetail: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final libCard = tester.widget<PosterCard>(find.byType(PosterCard).first);
        expect(libCard.posterUrl, scrapedUrl);
        expect(libCard.isPanSource, isTrue);

        // Broken runtime poster URL triggers replacement with scraped cover too.
        await storage.upsertWatchHistory(
          const WatchHistoryItem(
            vodKey: 'pansou::quark_broken',
            siteKey: 'pansou',
            siteName: '盘搜 · 夸克网盘',
            vodId: 'quark_broken',
            title: '三体',
            posterUrl: 'https://dead-host.invalid/broken.jpg',
            episodeName: 'S01E01',
            episodeIndex: 0,
            positionMs: 90000,
            durationMs: 2700000,
            updatedAt: 1700000010000,
            shareUrl: 'https://pan.quark.cn/s/broken',
            panProvider: 'quark',
          ),
        );
        await tester.runAsync(
          () => manager.reportBrokenHistoryPoster(
            'pansou::quark_broken',
            'https://dead-host.invalid/broken.jpg',
          ),
        );
        expect(
          storage
              .getRawWatchHistory()
              .firstWhere((e) => e.vodKey == 'pansou::quark_broken')
              .posterUrl,
          scrapedUrl,
        );
      },
    );

    testWidgets(
      'PlayerPage scrapes cover for coverless cloud VodItem and patches persisted watch history & favorites',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_play_cov_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        const scrapedUrl =
            'https://img9.doubanio.com/view/photo/s_ratio_poster/public/p2886066261.jpg';
        final metaService = _StubCoverMetaService(
          storage: storage,
          postersByTitle: {'三体': scrapedUrl},
        );
        final manager = SourceManager(
          storage: storage,
          mediaMetaService: metaService,
        );
        await manager.init();

        // Pre-existing history entry written before metadata scrape finished
        await storage.upsertWatchHistory(
          const WatchHistoryItem(
            vodKey: 'pansou::quark_xyz999',
            siteKey: 'pansou',
            siteName: '盘搜 · 夸克网盘',
            vodId: 'quark_xyz999',
            title: '三体',
            posterUrl: '',
            episodeName: 'S01E01',
            episodeIndex: 0,
            positionMs: 60000,
            durationMs: 2700000,
            updatedAt: 1700000005000,
            shareUrl: 'https://pan.quark.cn/s/xyz999',
            panProvider: 'quark',
          ),
        );

        const panVod = VodItem(
          id: 'quark_xyz999',
          siteKey: 'pansou',
          siteName: '盘搜 · 夸克网盘',
          title: '三体',
          posterUrl: '',
          playSources: [
            PlaySource(
              name: '夸克网盘 · 4K',
              episodes: [
                PlayEpisode(
                  name: 'S01E01',
                  url: 'https://pan.quark.cn/s/xyz999',
                  panProvider: 'quark',
                  panFid: 'f1',
                  panFileName: '三体.S01E01.4K.mkv',
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: manager,
              vod: panVod,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Watch history record immediately received the scraped cover!
        expect(storage.getWatchHistory().first.posterUrl, scrapedUrl);

        // Favoriting from showcase also stores the scraped cover!
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('player_showcase_favorite_btn')),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(
          find.byKey(const ValueKey('player_showcase_favorite_btn')),
        );
        await tester.pump(const Duration(milliseconds: 200));

        final favs = storage.getFavorites();
        expect(favs, hasLength(1));
        expect(favs.first.posterUrl, scrapedUrl);
      },
    );
  });
}
