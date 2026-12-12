import 'dart:io';

import 'package:kineo/core/metadata/media_meta_service.dart';
import 'package:kineo/core/models/live_models.dart';
import 'package:kineo/core/models/media_meta.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/ui/pages/player_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubMetaService extends MediaMetaService {
  _StubMetaService({required super.storage});

  String lastCommentSort = '';
  int commentsCalls = 0;

  @override
  Future<MediaMeta?> fetchMeta(String rawTitle, {String rawYear = ''}) async {
    return MediaMeta(
      cleanTitle: '三体',
      doubanId: '26647087',
      tmdbId: 108545,
      mediaType: 'tv',
      rating: 8.8,
      voteCount: 125000,
      runtimeMinutes: 45,
      year: '2023',
      area: '中国大陆',
      director: '杨磊',
      actor: '张鲁一 / 于和伟 / 陈瑾',
      status: 'Ended',
      genres: const ['科幻', '悬疑', '剧情'],
      overview: '2007年，地球基础科学出现了异常的扰动，纳米科学家汪淼与刑警史强联手揭开三体文明的惊人秘密。',
      cachedAt: DateTime.now().millisecondsSinceEpoch,
      source: MediaMeta.sourceDouban,
    );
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
    commentsCalls++;
    lastCommentSort = sort;
    if (start == 0) {
      return DoubanCommentsPage(
        comments: [
          DoubanComment(
            id: 'c1_$sort',
            userName: sort == 'time' ? '最新影迷' : '科幻老粉',
            rating: 5,
            content: sort == 'time'
                ? '刚看完大结局，节奏与还原度都很惊艳！'
                : '古筝行动拍得太震撼了，非常尊重原著！',
            time: '2026-01-10',
            votes: sort == 'time' ? 12 : 894,
          ),
        ],
        total: 2,
        start: 0,
        limit: limit,
        hasMore: true,
        channel: 'rexxar:tv',
        doubanId: '26647087',
      );
    }
    return DoubanCommentsPage(
      comments: const [
        DoubanComment(
          id: 'c2',
          userName: '原著党',
          rating: 4,
          content: '第二页短评内容：配乐和宇宙闪烁氛围拉满。',
          time: '2026-01-09',
          votes: 320,
        ),
      ],
      total: 2,
      start: start,
      limit: limit,
      hasMore: false,
      channel: 'rexxar:tv',
      doubanId: '26647087',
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
      resolvedSources: [mode == 'tmdb' ? 'tmdb' : 'douban'],
      items: [
        SmartRecommendationItem(
          title: mode == 'tmdb' ? '星际穿越' : '流浪地球2',
          rating: 9.2,
          year: '2023',
          mediaType: 'movie',
          source: mode == 'tmdb' ? 'tmdb' : 'douban',
          doubanId: mode == 'tmdb' ? '' : '35267208',
          tmdbId: mode == 'tmdb' ? 157336 : null,
        ),
        const SmartRecommendationItem(
          title: '漫长的季节',
          rating: 9.4,
          year: '2023',
          mediaType: 'tv',
          source: 'douban',
          doubanId: '35588177',
        ),
      ],
    );
  }
}

class _StubCmsEngine extends CmsSourceEngine {
  _StubCmsEngine({required this.searchItems, required this.details});

  final Map<String, List<VodItem>> searchItems;
  final Map<String, VodItem> details;

  @override
  Future<List<VodItem>> search(
    SiteConfig site,
    String keyword, {
    int page = 1,
  }) async {
    return searchItems['${site.key}::$keyword'] ??
        searchItems[site.key] ??
        const [];
  }

  @override
  Future<VodItem?> fetchDetail(SiteConfig site, String vodId) async {
    return details['${site.key}::$vodId'];
  }
}

void main() {
  group('MediaMeta, Douban Comments & Smart Recommendations Parsers', () {
    test('MediaMeta round-trips enriched fields and stays backwards-compatible',
        () {
      const enriched = MediaMeta(
        cleanTitle: '沙丘2',
        doubanId: '35633650',
        tmdbId: 693134,
        mediaType: 'movie',
        backdropUrl: 'https://img.example.com/bd.jpg',
        posterUrl: 'https://img.example.com/p.jpg',
        rating: 8.3,
        voteCount: 382910,
        runtimeMinutes: 166,
        year: '2024',
        area: '美国 / 加拿大',
        director: '丹尼斯·维伦纽瓦',
        actor: '提莫西·查拉梅 / 赞达亚',
        status: 'Released',
        genres: ['科幻', '动作', '冒险'],
        overview: '保罗·厄崔迪与弗雷曼人联手反击哈克南家族。',
        cachedAt: 1700000000000,
        source: MediaMeta.sourceDouban,
      );

      final parsed = MediaMeta.fromJson(enriched.toJson());
      expect(parsed.tmdbId, 693134);
      expect(parsed.mediaType, 'movie');
      expect(parsed.voteCount, 382910);
      expect(parsed.runtimeMinutes, 166);
      expect(parsed.area, '美国 / 加拿大');
      expect(parsed.director, '丹尼斯·维伦纽瓦');
      expect(parsed.actor, '提莫西·查拉梅 / 赞达亚');
      expect(parsed.status, 'Released');

      // Legacy cached JSON without new fields parses cleanly
      final legacy = MediaMeta.fromJson({
        'cleanTitle': '旧缓存影片',
        'rating': 7.5,
        'cachedAt': 1700000000000,
      });
      expect(legacy.cleanTitle, '旧缓存影片');
      expect(legacy.tmdbId, isNull);
      expect(legacy.voteCount, 0);
      expect(legacy.runtimeMinutes, 0);
      expect(legacy.director, isEmpty);
    });

    test('parses Douban Rexxar interests & desktop HTML comments fallback', () {
      final rexxar = MediaMetaService.parseDoubanRexxarInterests(
        {
          'total': 42,
          'interests': [
            {
              'id': 9001,
              'comment': '画面非常细腻！',
              'create_time': '2026-01-08 20:15:00',
              'vote_count': 128,
              'rating': {'value': 5},
              'user': {
                'name': '观影笔记',
                'avatar': 'http://img1.doubanio.com/icon/u1.jpg',
              },
            },
          ],
        },
        start: 0,
        limit: 20,
        doubanId: '1292052',
      );

      expect(rexxar, isNotNull);
      expect(rexxar!.total, 42);
      expect(rexxar.hasMore, isTrue);
      expect(rexxar.comments, hasLength(1));
      expect(rexxar.comments.first.userName, '观影笔记');
      expect(
        rexxar.comments.first.userAvatar,
        'https://img1.doubanio.com/icon/u1.jpg',
      );
      expect(rexxar.comments.first.rating, 5);
      expect(rexxar.comments.first.votes, 128);

      const html = '''
      <div id="comments">
        <span>看过(150)</span>
        <div class="comment-item" data-cid="5566">
          <div class="avatar"><a title="小王"><img src="//img2.doubanio.com/u2.jpg" /></a></div>
          <div class="comment-info">
            <span class="allstar40 rating"></span>
            <span class="comment-time">2025-12-01</span>
            <span class="votes vote-count">77</span>
          </div>
          <span class="short">HTML 降级短评内容</span>
        </div>
      </div>
      ''';
      final htmlPage = MediaMetaService.parseDoubanCommentsHtml(
        html,
        start: 0,
        limit: 20,
      );
      expect(htmlPage.total, 150);
      expect(htmlPage.hasMore, isTrue);
      expect(htmlPage.comments, hasLength(1));
      expect(htmlPage.comments.first.id, '5566');
      expect(htmlPage.comments.first.userName, '小王');
      expect(htmlPage.comments.first.rating, 4);
      expect(htmlPage.comments.first.votes, 77);
      expect(htmlPage.comments.first.content, 'HTML 降级短评内容');
    });

    test('parses Douban Rexxar, Douban HTML, and TMDB recommendations', () {
      final drecs = MediaMetaService.parseDoubanRexxarRecommendations(
        [
          {
            'id': '1291546',
            'title': '霸王别姬',
            'year': '1993',
            'type': 'movie',
            'rating': {'value': 9.6},
            'pic': {'large': 'https://img1.doubanio.com/view/photo/p1.jpg'},
          },
        ],
      );
      expect(drecs, hasLength(1));
      expect(drecs.first.title, '霸王别姬');
      expect(drecs.first.rating, 9.6);
      expect(drecs.first.source, 'douban');

      const recHtml = '''
      <div class="recommendations-bd">
        <dl>
          <dt><a href="https://movie.douban.com/subject/1292720/"><img src="https://img1.doubanio.com/p2.jpg" /></a></dt>
          <dd><a href="https://movie.douban.com/subject/1292720/">阿甘正传</a><span class="subject-rate">9.5</span></dd>
        </dl>
      </div>
      ''';
      final hrecs = MediaMetaService.parseDoubanRecommendationsHtml(recHtml);
      expect(hrecs, hasLength(1));
      expect(hrecs.first.doubanId, '1292720');
      expect(hrecs.first.title, '阿甘正传');
      expect(hrecs.first.rating, 9.5);

      final trecs = MediaMetaService.parseTmdbRecommendations(
        {
          'results': [
            {
              'id': 157336,
              'media_type': 'movie',
              'title': '星际穿越',
              'poster_path': '/interstellar.jpg',
              'vote_average': 8.4,
              'release_date': '2014-11-05',
            },
          ],
        },
      );
      expect(trecs, hasLength(1));
      expect(trecs.first.tmdbId, 157336);
      expect(trecs.first.year, '2014');
      expect(trecs.first.source, 'tmdb');
      expect(
        trecs.first.posterUrl,
        'https://image.tmdb.org/t/p/w342/interstellar.jpg',
      );
    });
  });

  group('MoonTV-Desktop Embedded PlayerPage Widget Tests', () {
    Future<({SourceManager manager, _StubMetaService metaService, VodItem vod})>
        buildFixture() async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_player_ui_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();

      const siteA = SiteConfig(
        key: 'site_a',
        name: '极速影院',
        type: SiteType.cmsJson,
        apiUrl: 'https://a.test/api',
      );
      const siteB = SiteConfig(
        key: 'site_b',
        name: '量子资源',
        type: SiteType.cmsJson,
        apiUrl: 'https://b.test/api',
      );
      await storage.saveSites([siteA, siteB]);

      const vodA = VodItem(
        id: '101',
        siteKey: 'site_a',
        siteName: '极速影院',
        title: '三体',
        remarks: '全30集',
        year: '2023',
        playSources: [
          PlaySource(
            name: '主线直连',
            episodes: [
              PlayEpisode(name: '第01集', url: 'https://stream.test/1.m3u8'),
              PlayEpisode(name: '第02集', url: 'https://stream.test/2.m3u8'),
              PlayEpisode(name: '第03集', url: 'https://stream.test/3.m3u8'),
            ],
          ),
          PlaySource(
            name: '备用线路',
            episodes: [
              PlayEpisode(name: '第01集', url: 'https://bak.test/1.m3u8'),
              PlayEpisode(name: '第02集', url: 'https://bak.test/2.m3u8'),
            ],
          ),
        ],
      );

      const vodBStub = VodItem(
        id: '202',
        siteKey: 'site_b',
        siteName: '量子资源',
        title: '三体',
        remarks: '4K全集',
      );
      const vodBFull = VodItem(
        id: '202',
        siteKey: 'site_b',
        siteName: '量子资源',
        title: '三体',
        remarks: '4K全集',
        playSources: [
          PlaySource(
            name: '量子M3U8',
            episodes: [
              PlayEpisode(name: '第01集', url: 'https://lz.test/1.m3u8'),
              PlayEpisode(name: '第02集', url: 'https://lz.test/2.m3u8'),
            ],
          ),
        ],
      );

      final metaService = _StubMetaService(storage: storage);
      final cms = _StubCmsEngine(
        searchItems: {
          'site_a::三体': [vodA],
          'site_b::三体': [vodBStub],
          'site_b::流浪地球2': [
            const VodItem(
              id: '888',
              siteKey: 'site_b',
              siteName: '量子资源',
              title: '流浪地球2',
              remarks: 'HD中字',
              playSources: [
                PlaySource(
                  name: '高清直连',
                  episodes: [
                    PlayEpisode(name: '正片', url: 'https://lz.test/we2.m3u8'),
                  ],
                ),
              ],
            ),
          ],
        },
        details: {
          'site_b::202': vodBFull,
        },
      );

      final manager = SourceManager(
        storage: storage,
        cmsEngine: cms,
        mediaMetaService: metaService,
      );
      await manager.init();

      return (manager: manager, metaService: metaService, vod: vodA);
    }

    testWidgets(
      'wide desktop embedded layout renders decluttered OSD, 3-tab right panel, showcase, comments & recommendations',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Decluttered bottom OSD: ±10s seek, danmaku switch + settings icons, speed & more;
        //    音轨/字幕 moved into 更多; 弹幕源 / 盘搜换源 do NOT clutter bottom bar!
        expect(find.byKey(const ValueKey('osd_play_pause_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_rewind_10_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_forward_10_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_danmaku_toggle_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_danmaku_settings_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_tracks_btn')), findsNothing);
        expect(find.byKey(const ValueKey('osd_speed_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_more_btn')), findsOneWidget);
        expect(find.text('弹幕设置'), findsNothing);
        expect(find.text('弹幕源'), findsNothing);
        expect(find.text('盘搜换源'), findsNothing);

        // Embedded utility bar keeps 复制链接 / 快捷键 / 隐藏 and omits 片头片尾 & 自动连播
        expect(find.text('复制链接'), findsOneWidget);
        expect(find.text('快捷键'), findsOneWidget);
        expect(find.text('隐藏'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('player_skip_intro_outro_btn')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('player_auto_next_btn')),
          findsNothing,
        );
        expect(find.text('片头片尾'), findsNothing);
        expect(find.text('自动连播'), findsNothing);

        // 2. Right 3-tab panel (选集 | 换源 | 弹幕)
        expect(find.byKey(const ValueKey('player_tab_episodes')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_tab_sources')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_tab_danmaku')), findsOneWidget);

        // Switch to episode 2 in 选集 tab & verify normal symmetric transport order:
        // Prev | -10s | Play/Pause | +10s | Next
        await tester.tap(find.text('第02集'));
        await tester.pumpAndSettle();
        expect(find.textContaining('第02集'), findsAtLeastNWidgets(1));

        final prevRect = tester.getRect(
          find.byKey(const ValueKey('osd_prev_episode_btn')),
        );
        final rewindRect = tester.getRect(
          find.byKey(const ValueKey('osd_rewind_10_btn')),
        );
        final playRect = tester.getRect(
          find.byKey(const ValueKey('osd_play_pause_btn')),
        );
        final forwardRect = tester.getRect(
          find.byKey(const ValueKey('osd_forward_10_btn')),
        );
        final nextRect = tester.getRect(
          find.byKey(const ValueKey('osd_next_episode_btn')),
        );
        expect(prevRect.right, lessThanOrEqualTo(rewindRect.left));
        expect(rewindRect.right, lessThanOrEqualTo(playRect.left));
        expect(playRect.right, lessThanOrEqualTo(forwardRect.left));
        expect(forwardRect.right, lessThanOrEqualTo(nextRect.left));

        // Switch to 换源 tab & verify multi-site candidate appears, then switch in-place
        await tester.tap(find.byKey(const ValueKey('player_tab_sources')));
        await tester.pumpAndSettle();
        expect(find.text('多站源智能换源'), findsOneWidget);
        expect(find.text('量子资源'), findsAtLeastNWidgets(1));

        await tester.tap(find.text('量子资源').first);
        await tester.pumpAndSettle();
        // Header source badge updated to 量子资源!
        expect(find.text('量子资源'), findsAtLeastNWidgets(1));

        // Switch to 弹幕 tab & verify inline 匹配 / 样式 / 屏蔽 sub-tabs
        await tester.tap(find.byKey(const ValueKey('player_tab_danmaku')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('danmaku_subtab_match')), findsOneWidget);
        expect(find.byKey(const ValueKey('danmaku_subtab_style')), findsOneWidget);
        expect(find.byKey(const ValueKey('danmaku_subtab_filter')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('danmaku_subtab_style')));
        await tester.pumpAndSettle();
        expect(find.text('显示样式与偏移'), findsOneWidget);

        // Collapse & re-expand right panel
        await tester.tap(
          find.byKey(const ValueKey('player_toggle_right_panel_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.text('显示'), findsOneWidget);
        expect(find.byKey(const ValueKey('player_tab_episodes')), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('player_toggle_right_panel_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('player_tab_episodes')), findsOneWidget);

        // 3. Scraped Metadata Showcase (scroll down)
        await tester.scrollUntilVisible(
          find.text('12.5万人评价', findRichText: true).hitTestable().evaluate().isEmpty
              ? find.textContaining('12.5万人评价')
              : find.textContaining('12.5万人评价'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('8.8'), findsOneWidget);
        expect(find.text('导演：杨磊'), findsOneWidget);
        expect(find.textContaining('纳米科学家汪淼'), findsOneWidget);

        // Toggle favorite from showcase
        await tester.tap(
          find.byKey(const ValueKey('player_showcase_favorite_btn')),
        );
        await tester.pumpAndSettle();
        expect(fx.manager.storage.isFavorite('site_b', '202'), isTrue);

        // 4. Douban Short Comments section
        await tester.scrollUntilVisible(
          find.text('豆瓣短评'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('科幻老粉'), findsOneWidget);
        expect(find.textContaining('古筝行动'), findsOneWidget);

        // Load page 2 of comments
        await tester.ensureVisible(find.textContaining('加载更多短评'));
        await tester.tap(find.textContaining('加载更多短评'));
        await tester.pumpAndSettle();
        expect(find.text('原著党'), findsOneWidget);

        // Switch comments sort to 最新
        await tester.tap(find.text('最新'));
        await tester.pumpAndSettle();
        expect(fx.metaService.lastCommentSort, 'time');
        expect(find.text('最新影迷'), findsOneWidget);

        // 5. Multi-source Related Recommendations section
        await tester.scrollUntilVisible(
          find.text('相关推荐'),
          350,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('流浪地球2'), findsAtLeastNWidgets(1));
        expect(find.text('漫长的季节'), findsAtLeastNWidgets(1));

        // Tap a recommendation card -> opens quick source picker modal
        await tester.ensureVisible(find.text('流浪地球2').first);
        await tester.tap(find.text('流浪地球2').first);
        await tester.pumpAndSettle();
        expect(find.text('播放推荐：流浪地球2'), findsOneWidget);
        Navigator.of(tester.element(find.text('播放推荐：流浪地球2'))).pop();
        await tester.pumpAndSettle();

        // 6. Theater Fullscreen toggle hides right panel & reveals fullscreen 选集 pill
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('osd_theater_fullscreen_btn')),
          -500,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('osd_theater_fullscreen_btn')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('player_tab_episodes')), findsNothing);
        expect(find.text('选集'), findsOneWidget);
      },
    );

    testWidgets(
      'narrow mobile layout & light theme render cleanly with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(420, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.light(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('player_tab_episodes')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_tab_sources')), findsOneWidget);
        expect(find.byKey(const ValueKey('player_tab_danmaku')), findsOneWidget);
        expect(find.byKey(const ValueKey('osd_more_btn')), findsOneWidget);

        // Top header row shows only title + source (no episode/status/route clutter)
        final headerFinder =
            find.byKey(const ValueKey('player_embedded_header_row'));
        expect(headerFinder, findsOneWidget);
        expect(
          find.descendant(of: headerFinder, matching: find.text('三体')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: headerFinder, matching: find.text('极速影院')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: headerFinder, matching: find.text('已完结')),
          findsNothing,
        );
        expect(
          find.descendant(of: headerFinder, matching: find.text('主线直连')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: headerFinder,
            matching: find.textContaining('第01集'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'top header shows clean drama title + PanSou cloud source without extra badges',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await buildFixture();
        const pansouVod = VodItem(
          id: 'quark_abc',
          siteKey: 'pansou',
          siteName: '盘搜 · 夸克网盘',
          title: '三体',
          remarks: '共 30 集',
          playSources: [
            PlaySource(
              name: '夸克网盘 · 4K原盘',
              episodes: [
                PlayEpisode(
                  name: 'S01E01.2160p.mkv',
                  url: 'https://pan.quark.cn/s/abc',
                  panProvider: 'quark',
                ),
              ],
            ),
            PlaySource(
              name: '夸克网盘 · 1080P',
              episodes: [
                PlayEpisode(
                  name: 'S01E01.1080p.mkv',
                  url: 'https://pan.quark.cn/s/abc',
                  panProvider: 'quark',
                ),
              ],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: pansouVod,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final headerFinder =
            find.byKey(const ValueKey('player_embedded_header_row'));
        expect(headerFinder, findsOneWidget);
        expect(
          find.descendant(of: headerFinder, matching: find.text('三体')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: headerFinder,
            matching: find.text('盘搜 · 夸克网盘'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: headerFinder, matching: find.text('共 30 集')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: headerFinder,
            matching: find.text('夸克网盘 · 4K原盘'),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'mobile portrait expired cloud share error card renders above OSD, stays unclipped, and buttons are clickable',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
              debugInitialErrorMessage: '该分享链接已失效、被取消或提取码错误',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final errorCard = find.byKey(const ValueKey('player_error_card'));
        final retryBtn = find.byKey(const ValueKey('player_error_retry_btn'));
        final switchBtn =
            find.byKey(const ValueKey('player_error_switch_source_btn'));

        expect(errorCard, findsOneWidget);
        expect(retryBtn, findsOneWidget);
        expect(switchBtn, findsOneWidget);
        expect(find.text('该分享链接已失效、被取消或提取码错误'), findsOneWidget);

        // Card & buttons stay strictly inside screen bounds without clipping
        final cardRect = tester.getRect(errorCard);
        final switchRect = tester.getRect(switchBtn);
        expect(cardRect.left, greaterThanOrEqualTo(0));
        expect(cardRect.right, lessThanOrEqualTo(390));
        expect(switchRect.bottom, lessThanOrEqualTo(cardRect.bottom));

        // Tapping 换源 on the error card succeeds (not blocked by OSD!) and activates 换源 tab
        await tester.tap(switchBtn);
        await tester.pumpAndSettle();
        expect(find.text('多站源智能换源'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'mobile portrait player bottom OSD buttons fit cleanly without crowding or overflow and 音轨/字幕 is reachable via 更多',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final rewindBtn = find.byKey(const ValueKey('osd_rewind_10_btn'));
        final playBtn = find.byKey(const ValueKey('osd_play_pause_btn'));
        final forwardBtn = find.byKey(const ValueKey('osd_forward_10_btn'));
        final danmakuBtn = find.byKey(const ValueKey('osd_danmaku_toggle_btn'));
        final danmakuSettingsBtn =
            find.byKey(const ValueKey('osd_danmaku_settings_btn'));
        final speedBtn = find.byKey(const ValueKey('osd_speed_btn'));
        final moreBtn = find.byKey(const ValueKey('osd_more_btn'));
        final fsBtn = find.byKey(const ValueKey('osd_fullscreen_btn'));

        expect(rewindBtn, findsOneWidget);
        expect(playBtn, findsOneWidget);
        expect(forwardBtn, findsOneWidget);
        expect(danmakuBtn, findsOneWidget);
        expect(danmakuSettingsBtn, findsOneWidget);
        expect(speedBtn, findsOneWidget);
        expect(moreBtn, findsOneWidget);
        expect(fsBtn, findsOneWidget);
        // 音轨/字幕 always lives inside 更多 sheet
        expect(find.byKey(const ValueKey('osd_tracks_btn')), findsNothing);

        final rewindRect = tester.getRect(rewindBtn);
        final playRect = tester.getRect(playBtn);
        final forwardRect = tester.getRect(forwardBtn);
        final danmakuRect = tester.getRect(danmakuBtn);
        final danmakuSettingsRect = tester.getRect(danmakuSettingsBtn);
        final speedRect = tester.getRect(speedBtn);
        final moreRect = tester.getRect(moreBtn);
        final fsRect = tester.getRect(fsBtn);

        expect(rewindRect.right, lessThanOrEqualTo(playRect.left));
        expect(playRect.right, lessThanOrEqualTo(forwardRect.left));
        expect(danmakuRect.right, lessThanOrEqualTo(danmakuSettingsRect.left));
        expect(danmakuSettingsRect.right, lessThanOrEqualTo(speedRect.left));
        expect(speedRect.right, lessThanOrEqualTo(moreRect.left));
        expect(moreRect.right, lessThanOrEqualTo(fsRect.left));
        expect(fsRect.right, lessThanOrEqualTo(390.0));

        // Tapping 弹幕设置 icon opens DanmakuStyleSheet directly
        await tester.tap(danmakuSettingsBtn);
        await tester.pumpAndSettle();
        expect(find.text('弹幕设置'), findsOneWidget);
        Navigator.of(tester.element(find.text('弹幕设置'))).pop();
        await tester.pumpAndSettle();

        // Opening 更多 reveals 播放设置 (自动连播 + 跳过片头片尾) & 音轨与字幕,
        // without 快捷操作 or unnecessary helper subtitles
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        expect(find.text('播放设置'), findsOneWidget);
        expect(find.text('自动连播'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('more_sheet_auto_next_switch')),
          findsOneWidget,
        );
        expect(find.text('跳过片头片尾'), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_tracks_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_quality_btn')), findsNothing);
        expect(find.text('快捷操作'), findsNothing);
        expect(find.text('播放上一集'), findsNothing);
        expect(
          find.text('按当前剧集自动记忆，下次播放或切集时自动跳过'),
          findsNothing,
        );
        expect(find.text('切换多语言音轨 / 内封及外挂字幕'), findsNothing);
        expect(find.text('点击切换自动探测 / 校色模式'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'rewind/forward 10s buttons seek accurately and skip intro/outro sets, persists, and auto-skips on next episode',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await buildFixture();

        // Start at 01:30 (90s) of a 45-minute (2700s) episode
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              initialPositionMs: 90 * 1000,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('01:30'), findsOneWidget);

        // Forward 10s -> 01:40
        await tester.tap(find.byKey(const ValueKey('osd_forward_10_btn')));
        await tester.pumpAndSettle();
        expect(find.text('01:40'), findsOneWidget);

        // Rewind 10s -> 01:30
        await tester.tap(find.byKey(const ValueKey('osd_rewind_10_btn')));
        await tester.pumpAndSettle();
        expect(find.text('01:30'), findsOneWidget);

        // Open 更多 and set current position (01:30) as intro time
        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('more_sheet_set_intro_btn')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('more_sheet_set_intro_btn')));
        await tester.pumpAndSettle();
        expect(find.text('前 01:30 自动跳过'), findsOneWidget);

        // Close sheet, switch to Episode 2 -> should automatically skip intro to 01:30!
        Navigator.of(tester.element(find.text('更多设置'))).pop();
        await tester.pumpAndSettle();

        await tester.tap(find.text('第02集'));
        await tester.pumpAndSettle();
        expect(find.text('01:30'), findsOneWidget);

        // Verify persisted in storage across sessions
        final allSaved = fx.manager.storage.getAllSkipIntroOutroConfigs();
        expect(allSaved.values.any((c) => c.introMs == 90 * 1000 && c.enabled), isTrue);

        // Jump near end (43:00 -> outro = 02:00) using a fresh player at 43:00 to set outro
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              key: const ValueKey('player_outro_instance'),
              sourceManager: fx.manager,
              vod: fx.vod,
              initialPositionMs: 2580 * 1000,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('more_sheet_set_outro_btn')));
        await tester.pumpAndSettle();
        expect(find.text('结尾前 02:00（43:00跳过）'), findsOneWidget);

        // Verify both intro & outro persisted in storage
        final updatedSaved = fx.manager.storage.getAllSkipIntroOutroConfigs();
        expect(
          updatedSaved.values.any(
            (c) => c.introMs == 90 * 1000 && c.outroMs == 120 * 1000 && c.enabled,
          ),
          isTrue,
        );

        // Clearing intro removes intro while preserving outro
        await tester.tap(find.byKey(const ValueKey('more_sheet_clear_intro_btn')));
        await tester.pumpAndSettle();
        expect(find.text('前 01:30 自动跳过'), findsNothing);
        expect(find.text('结尾前 02:00（43:00跳过）'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'More sheet hides controls already visible outside and keeps fallbacks reachable across wide, compact, fullscreen, and live modes',
      (tester) async {
        // 1. Wide desktop embedded VOD (1280x860):
        // Outside TopBar + UtilityBar already expose 截图, 投屏, 缓存, 置顶, 小窗.
        tester.view.physicalSize = const Size(1280, 860);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fx = await buildFixture();

        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('utility_screenshot_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('utility_cast_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('utility_download_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('utility_always_on_top_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('utility_mini_window_btn')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();

        // Unique controls are kept & 定时关闭·循环·AB复读 is grouped under 播放设置
        expect(find.text('播放设置'), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_auto_next_switch')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_sleep_loop_btn')), findsOneWidget);
        expect(find.text('画面比例'), findsOneWidget);
        expect(find.text('音画与解码'), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_tracks_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_video_adjust_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_dovi_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_gif_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_stats_btn')), findsOneWidget);

        final sleepLoopY =
            tester.getTopLeft(find.byKey(const ValueKey('more_sheet_sleep_loop_btn'))).dy;
        final aspectSectionY = tester.getTopLeft(find.text('画面比例')).dy;
        final avSectionY = tester.getTopLeft(find.text('音画与解码')).dy;
        expect(sleepLoopY, lessThan(aspectSectionY));
        expect(aspectSectionY, lessThan(avSectionY));

        // Controls already outside (or unsupported on desktop) are deduplicated
        expect(find.byKey(const ValueKey('more_sheet_screenshot_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_cast_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_download_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_pip_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_bg_audio_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_always_on_top_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_mini_window_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_lock_btn')), findsNothing);

        Navigator.of(tester.element(find.text('更多设置'))).pop();
        await tester.pumpAndSettle();

        // 2. Desktop theater fullscreen VOD:
        // TopBar exposes 截图, 投屏, 置顶, 小窗; UtilityBar is hidden so 缓存 is shown in More.
        await tester.tap(find.byKey(const ValueKey('osd_theater_fullscreen_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('more_sheet_download_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_screenshot_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_cast_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_always_on_top_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_mini_window_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_lock_btn')), findsNothing);

        Navigator.of(tester.element(find.text('更多设置'))).pop();
        await tester.pumpAndSettle();

        // 3. Narrow compact embedded VOD (390x844):
        // Compact TopBar & narrow UtilityBar hide quick tools, so More retains them.
        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.vod(
              key: const ValueKey('player_compact_more_test'),
              sourceManager: fx.manager,
              vod: fx.vod,
              debugDisableNativePlayer: true,
              debugInitialDurationMs: 2700 * 1000,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('more_sheet_screenshot_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_cast_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_download_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_always_on_top_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_mini_window_btn')), findsOneWidget);

        Navigator.of(tester.element(find.text('更多设置'))).pop();
        await tester.pumpAndSettle();

        // 4. Live mode: bottom bar already has 画面比例 pill and top bar has 截图/投屏/置顶/小窗.
        tester.view.physicalSize = const Size(1280, 860);
        await tester.pumpWidget(
          MaterialApp(
            theme: KineoTheme.dark(),
            home: PlayerPage.live(
              key: const ValueKey('player_live_more_test'),
              sourceManager: fx.manager,
              liveGroups: const [
                LiveGroup(
                  name: '央视',
                  channels: [
                    LiveChannel(
                      name: 'CCTV-1',
                      groupName: '央视',
                      urls: ['https://example.com/cctv1.m3u8'],
                    ),
                  ],
                ),
              ],
              debugDisableNativePlayer: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('osd_more_btn')));
        await tester.pumpAndSettle();

        expect(find.text('画面比例'), findsNothing);
        expect(find.text('播放设置'), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_screenshot_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_cast_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_download_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_always_on_top_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_mini_window_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_lock_btn')), findsNothing);
        expect(find.byKey(const ValueKey('more_sheet_tracks_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_video_adjust_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_gif_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('more_sheet_stats_btn')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    test('SkipIntroOutroConfig model and StorageService persistence round-trip cleanly', () async {
      final fx = await buildFixture();
      const cfg = SkipIntroOutroConfig(
        enabled: true,
        introMs: 85 * 1000,
        outroMs: 115 * 1000,
      );
      expect(cfg.hasIntro, isTrue);
      expect(cfg.hasOutro, isTrue);
      expect(cfg.isActive, isTrue);
      // For a 45m episode (2700s), outro triggers at 2585s
      expect(cfg.outroTriggerMs(2700 * 1000), 2585 * 1000);
      // For a too-short clip (150s), outro cannot safely apply because 150-115=35s <= intro+5s
      expect(cfg.outroTriggerMs(150 * 1000), isNull);

      await fx.manager.storage.saveSkipIntroOutro('title:三体:2023', cfg);
      final loaded = fx.manager.storage.getSkipIntroOutro('title:三体:2023');
      expect(loaded.enabled, isTrue);
      expect(loaded.introMs, 85 * 1000);
      expect(loaded.outroMs, 115 * 1000);

      // Clearing both times removes the stored entry cleanly
      await fx.manager.storage.saveSkipIntroOutro(
        'title:三体:2023',
        loaded.copyWith(introMs: 0, outroMs: 0),
      );
      expect(
        fx.manager.storage.getSkipIntroOutro('title:三体:2023').hasAnyTime,
        isFalse,
      );
    });
  });
}
