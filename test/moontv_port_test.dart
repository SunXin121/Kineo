import 'dart:convert';
import 'dart:io';

import 'package:kineo/core/danmaku/danmaku_matcher.dart';
import 'package:kineo/core/danmaku/danmaku_models.dart';
import 'package:kineo/core/danmaku/danmaku_service.dart';
import 'package:kineo/core/danmaku/engine/built_in_danmaku_engine.dart';
import 'package:kineo/core/danmaku/engine/danmaku_source_base.dart';
import 'package:kineo/core/history/play_record_matcher.dart';
import 'package:kineo/core/models/playback_models.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/pansou/pancheck_service.dart';
import 'package:kineo/core/pansou/pansou_models.dart';
import 'package:kineo/core/pansou/pansou_relevance.dart';
import 'package:kineo/core/pansou/pansou_service.dart';
import 'package:kineo/core/sources/source_manager.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/traditional_simplified.dart';
import 'package:kineo/ui/pages/detail_page.dart';
import 'package:kineo/ui/pages/search_page.dart';
import 'package:kineo/ui/pages/settings_page.dart';
import 'package:kineo/ui/theme/kineo_theme.dart';
import 'package:kineo/ui/widgets/danmaku_canvas.dart';
import 'package:kineo/ui/widgets/danmaku_heatmap.dart';
import 'package:kineo/ui/widgets/danmaku_panel.dart';
import 'package:kineo/ui/widgets/pansou_panel.dart';
import 'package:kineo/ui/widgets/tv_focusable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubBuiltInSource extends BuiltInDanmakuSource {
  _StubBuiltInSource({
    required this.onSearch,
    required this.onFetchByBangumiId,
    required this.onFetchDanmu,
  });

  final Future<List<BuiltInAnimeEntry>> Function(String keyword) onSearch;
  final Future<List<BuiltInEpisodeLink>> Function(String bangumiId)
      onFetchByBangumiId;
  final Future<List<DanmakuComment>> Function(String url) onFetchDanmu;

  @override
  String get key => 'douban';

  @override
  String get displayName => 'StubDouban';

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) =>
      onSearch(keyword);

  @override
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) =>
      onFetchByBangumiId(bangumiId);

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) =>
      onFetchDanmu(episodeUrlOrId);
}

class _FakePansouService extends PansouService {
  _FakePansouService({required super.storage});

  final List<List<String>> requestedCloudSets = <List<String>>[];

  @override
  Future<PansouSearchResult> search(
    String keyword, {
    List<String>? cloudTypes,
    bool refresh = false,
    PansouSettings? settingsOverride,
  }) async {
    final effective = (cloudTypes != null && cloudTypes.isNotEmpty)
        ? List<String>.from(cloudTypes)
        : resolveDefaultCloudTypes();
    requestedCloudSets.add(effective);

    final merged = <String, List<PansouLink>>{
      if (effective.contains('quark'))
        'quark': const [
          PansouLink(
            url: 'https://pan.quark.cn/s/qfilter01',
            note: '沙丘2 4K 夸克原画',
          ),
        ],
      if (effective.contains('baidu'))
        'baidu': const [
          PansouLink(
            url: 'https://pan.baidu.com/s/bdfilter01',
            note: '沙丘2 4K 百度原画',
          ),
        ],
      if (effective.contains('uc'))
        'uc': const [
          PansouLink(
            url: 'https://drive.uc.cn/s/ucfilter01',
            note: '沙丘2 4K UC原画',
          ),
        ],
    };
    return PansouSearchResult(
      total: merged.values.fold<int>(0, (s, v) => s + v.length),
      mergedByType: merged,
    );
  }
}

class _FakePancheckService extends PancheckService {
  _FakePancheckService({required super.storage});

  final List<String> checkedUrls = <String>[];

  @override
  Future<PancheckLinkResult> checkOne(
    PancheckLinkInput input, {
    bool force = false,
    PancheckCancellationToken? cancelToken,
  }) async {
    checkedUrls.add(input.url);
    return PancheckLinkResult(
      url: input.url,
      cloudType: input.cloudType,
      valid: true,
      checkedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      contentStatus: PancheckContentStatus.complete,
      episodeCount: 1,
      videoFileCount: 1,
      versionCount: 1,
    );
  }
}

void main() {
  // ---------------------------------------------------------------------------
  // 1. Unified Per-Movie Watch History & Cross-Source Progress Sync
  // ---------------------------------------------------------------------------
  group('Unified Watch History (moontv-desktop parity)', () {
    test('unifies same movie across different sources & prevents clobbering',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_hist_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();

      // Watch "庆余年" on Source A up to Episode 5, 18:40
      await storage.upsertWatchHistory(
        WatchHistoryItem(
          vodKey: 'site_a::101',
          siteKey: 'site_a',
          siteName: '极速影院',
          vodId: '101',
          title: '庆余年 4K HDR',
          posterUrl: 'https://img.example.com/qyn.jpg',
          year: '2019',
          episodeName: '第5集',
          episodeIndex: 4,
          routeIndex: 0,
          positionMs: 1120000,
          durationMs: 2700000,
          totalEpisodes: 46,
          updatedAt: 1000,
        ),
      );

      // Accidental 2-second open on Episode 0 from Source B must NOT erase Source A's progress
      await storage.upsertWatchHistory(
        WatchHistoryItem(
          vodKey: 'site_b::999',
          siteKey: 'site_b',
          siteName: '玩偶4K',
          vodId: '999',
          title: '【高码】慶餘年 (2019)',
          episodeName: '第1集',
          episodeIndex: 0,
          routeIndex: 0,
          positionMs: 2000,
          durationMs: 2700000,
          totalEpisodes: 46,
          updatedAt: 2000,
        ),
      );

      // Unified view collapses both into ONE movie entry and keeps the meaningful progress!
      final unifiedAfterAccidental = storage.getWatchHistory();
      expect(unifiedAfterAccidental, hasLength(1));
      expect(unifiedAfterAccidental.first.episodeIndex, 4);
      expect(unifiedAfterAccidental.first.positionMs, 1120000);

      // Now watch meaningfully on Source B (Episode 6, 10:00) -> supersedes Source A in storage!
      await storage.upsertWatchHistory(
        WatchHistoryItem(
          vodKey: 'site_b::999',
          siteKey: 'site_b',
          siteName: '玩偶4K',
          vodId: '999',
          title: '【高码】慶餘年 (2019)',
          episodeName: '第6集',
          episodeIndex: 5,
          routeIndex: 0,
          positionMs: 600000,
          durationMs: 2700000,
          totalEpisodes: 46,
          updatedAt: 3000,
        ),
      );

      final rawAfterConsolidation = storage.getRawWatchHistory();
      expect(rawAfterConsolidation, hasLength(1));
      expect(rawAfterConsolidation.first.siteKey, 'site_b');
      expect(rawAfterConsolidation.first.episodeIndex, 5);
      // Preserves poster from Source A sibling!
      expect(rawAfterConsolidation.first.posterUrl, 'https://img.example.com/qyn.jpg');

      // Cross-source lookup from a brand-new Source C finds the unified history!
      final foundFromC = storage.findWatchHistory(
        'site_c',
        '777',
        title: '庆余年',
        year: '2019',
      );
      expect(foundFromC, isNotNull);
      expect(foundFromC!.episodeIndex, 5);
      expect(foundFromC.positionMs, 600000);
    });

    test('distinguishes seasons, sequels, remakes, and preserves numeric titles',
        () {
      expect(
        PlayRecordMatcher.normalizeProgressTitle('1917 (2019) 4K HDR.mkv'),
        '1917',
      );
      expect(
        PlayRecordMatcher.normalizeProgressTitle('沙丘2 2160P DV'),
        '沙丘2',
      );

      final qynS1 = WatchHistoryItem(
        vodKey: 's1::1',
        siteKey: 's1',
        siteName: '站1',
        vodId: '1',
        title: '庆余年',
        totalEpisodes: 46,
        updatedAt: 100,
      );
      final qynS2 = WatchHistoryItem(
        vodKey: 's2::2',
        siteKey: 's2',
        siteName: '站2',
        vodId: '2',
        title: '庆余年 第二季',
        totalEpisodes: 36,
        updatedAt: 200,
      );
      expect(PlayRecordMatcher.areSameMedia(qynS1, qynS2), isFalse);

      final dune1984 = WatchHistoryItem(
        vodKey: 's1::10',
        siteKey: 's1',
        siteName: '站1',
        vodId: '10',
        title: '沙丘',
        year: '1984',
        updatedAt: 100,
      );
      final dune2021 = WatchHistoryItem(
        vodKey: 's2::11',
        siteKey: 's2',
        siteName: '站2',
        vodId: '11',
        title: '沙丘',
        year: '2021',
        updatedAt: 200,
      );
      expect(PlayRecordMatcher.areSameMedia(dune1984, dune2021), isFalse);

      // Cross-source episode mapping on shifted episode list (starting at Ep 2)
      final rec = WatchHistoryItem(
        vodKey: 'site_a::50',
        siteKey: 'site_a',
        siteName: '站A',
        vodId: '50',
        title: '三体',
        episodeName: '第4集',
        episodeIndex: 3,
        positionMs: 900000,
        durationMs: 2700000,
        totalEpisodes: 30,
        updatedAt: 500,
      );
      const targetVod = VodItem(
        id: '99',
        siteKey: 'site_b',
        siteName: '站B',
        title: '三体',
        playSources: [
          PlaySource(
            name: '夸克网盘',
            episodes: [
              PlayEpisode(name: 'S01E02.mkv', url: 'https://pan.quark.cn/s/a'),
              PlayEpisode(name: 'S01E03.mkv', url: 'https://pan.quark.cn/s/a'),
              PlayEpisode(name: 'S01E04.mkv', url: 'https://pan.quark.cn/s/a'),
              PlayEpisode(name: 'S01E05.mkv', url: 'https://pan.quark.cn/s/a'),
            ],
          ),
        ],
      );
      final synced = PlayRecordMatcher.resolveSyncedResume(rec, targetVod);
      expect(synced.isCrossSource, isTrue);
      expect(synced.episodeIndex, 2); // S01E04 is at index 2!
      expect(synced.positionMs, 900000);
    });

    test('removeWatchHistory deletes all cross-source siblings of a movie',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_hist_del_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();

      // Seed 2 legacy source-specific rows for the same movie directly
      await storage.upsertWatchHistory(
        WatchHistoryItem(
          vodKey: 's1::1',
          siteKey: 's1',
          siteName: 'A',
          vodId: '1',
          title: '盗梦空间',
          positionMs: 300000,
          durationMs: 7200000,
          updatedAt: 100,
        ),
      );
      await storage.upsertWatchHistory(
        WatchHistoryItem(
          vodKey: 's2::2',
          siteKey: 's2',
          siteName: 'B',
          vodId: '2',
          title: '盗梦空间',
          positionMs: 1000, // non-meaningful, coexists in raw list
          durationMs: 7200000,
          updatedAt: 200,
        ),
      );
      expect(storage.getRawWatchHistory(), hasLength(2));
      expect(storage.getWatchHistory(), hasLength(1));

      await storage.removeWatchHistory('s1::1');
      expect(storage.getRawWatchHistory(), isEmpty);
      expect(storage.getWatchHistory(), isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // 2. Danmaku Engine, Matching, XML/JSON, Heatmap & Canvas Layout
  // ---------------------------------------------------------------------------
  group('Danmaku Engine & Layout', () {
    test('TraditionalSimplifiedConverter converts common Traditional CJK', () {
      expect(
        TraditionalSimplifiedConverter.toSimplified('葬送的芙莉蓮 慶餘年 彈幕開關'),
        '葬送的芙莉莲 庆余年 弹幕开关',
      );
    });

    test('DanmakuMatcher cleans titles, builds filenames, scores anime & episode',
        () {
      expect(
        DanmakuMatcher.cleanMediaTitle('[动漫国] 葬送的芙莉莲 [2160p][HDR][HEVC].mkv'),
        '葬送的芙莉莲',
      );

      final names = DanmakuMatcher.buildMatchFileNames(
        title: '庆余年 第二季',
        fileName: '4K高码率.mp4',
        episodeIndex: 4,
        totalFiles: 36,
        season: 2,
        episode: 5,
      );
      expect(names, ['庆余年 第二季 S02E05.mp4', '庆余年 第二季 第5集.mp4']);

      final pickedAnime = DanmakuMatcher.pickBestDanmakuAnime(
        const [
          DanmakuAnime(
            animeId: 10,
            animeTitle: '三体 剧场版',
            startDate: '2020-01-01',
            episodeCount: 1,
          ),
          DanmakuAnime(
            animeId: 20,
            animeTitle: '三体',
            startDate: '2023-01-15',
            episodeCount: 30,
          ),
        ],
        '三体',
        year: '2023',
        totalFiles: 30,
      );
      expect(pickedAnime?.animeId, 20);

      final pickedEp = DanmakuMatcher.pickBestDanmakuEpisode(
        const [
          DanmakuEpisode(episodeId: 101, episodeTitle: '第1话 序章'),
          DanmakuEpisode(episodeId: 102, episodeTitle: '第2话 旅途'),
        ],
        episodeIndex: 1,
        episodeNumber: 2,
        totalFiles: 28,
      );
      expect(pickedEp?.episodeId, 102);
    });

    test('parses XML/CDATA/JSON, filters T2S & rules, computes heatmap & layout',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_dm_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      final service = DanmakuService(storage: storage);

      expect(
        DanmakuSettings.defaults.sourceOrder,
        defaultDanmakuSourceOrder,
      );
      expect(
        BuiltInDanmakuEngine.resolveSourceKeyForUrl(
          'https://v.qq.com/x/cover/abc/def.html',
        ),
        'tencent',
      );
      expect(
        BuiltInDanmakuEngine.resolveSourceKeyForUrl(
          'https://www.bilibili.com/video/BV1xx411c7mD',
        ),
        'bilibili',
      );

      const sampleXml = '''
<i>
  <d p="12.5,1,25,16777215,1700000000,0,abc,9001">前方高能 &amp; 精彩 &lt;1&gt;</d>
  <d p='18.0,5,25,16711680,1700000001,0,def,9002'><![CDATA[劇透警告]]></d>
  <d p="25.0,4,25,65280,1700000002,0,ghi,9003">這是繁體彈幕</d>
</i>
''';
      final parsed = DanmakuService.parseXmlDanmaku(sampleXml);
      expect(parsed, hasLength(3));
      expect(parsed[0].m, '前方高能 & 精彩 <1>');
      expect(parsed[0].cid, 9001);
      expect(parsed[1].m, '劇透警告');

      // Add substring + regex filter rules via import parser
      final importedRules = DanmakuService.parseImportedFilterRules(
        '# comment\n剧透\n/^广告.*/\n',
      );
      expect(importedRules, hasLength(2));
      await storage.importDanmakuFilters(importedRules);

      final imported = await service.importLocalXml(
        rawXml: sampleXml,
        title: '测试本地弹幕',
        durationHintSec: 120,
        settingsOverride: const DanmakuSettings(
          traditionalToSimplified: true,
        ),
      );
      expect(imported.info.episodeId, lessThan(0));
      expect(imported.info.totalCount, 3);
      // "劇透警告" -> T2S -> "剧透警告" -> blocked by "剧透" filter!
      expect(imported.items, hasLength(2));
      expect(imported.items[1].s, '这是繁体弹幕');
      expect(imported.heatmap.buckets, hasLength(120));
      expect(imported.heatmap.maxCount, greaterThan(0));

      final stats = await storage.getDanmakuCacheStats();
      expect(stats.count, 1);
      expect(stats.totalBytes, greaterThan(0));

      // Verify layout engine places scroll & fixed comments cleanly
      final layout = DanmakuLayoutEngine.layout(
        items: imported.items,
        width: 1920,
        height: 1080,
        settings: DanmakuSettings.defaults,
      );
      expect(layout.placed, hasLength(2));
      expect(layout.placed[0].isFixed, isFalse);
      expect(layout.placed[1].isFixed, isTrue);
      expect(DanmakuLayoutEngine.strokeColorForRgb(0x000000), Colors.white);
      expect(DanmakuLayoutEngine.strokeColorForRgb(0xFFFFFF), Colors.black);
    });

    test('3-stage autoMatchAndLoad uses BuiltInDanmakuEngine and remembers anime across restarts',
        () async {
      var searchCalls = 0;
      var fetchByBangumiCalls = 0;
      final fakeSource = _StubBuiltInSource(
        onSearch: (kw) async {
          searchCalls++;
          return [
            const BuiltInAnimeEntry(
              anime: DanmakuAnime(
                animeId: 500,
                animeTitle: '葬送的芙莉莲(2023)【动漫】from stub',
                type: '动漫',
                episodeCount: 2,
                source: 'douban',
                bangumiId: 'frieren_s1',
              ),
              episodes: [
                BuiltInEpisodeLink(
                  episodeId: 50001,
                  title: '第1集 冒险的终点',
                  url: 'https://v.qq.com/x/cover/stub/ep1.html',
                  platform: 'douban',
                ),
                BuiltInEpisodeLink(
                  episodeId: 50002,
                  title: '第2集 不必是魔法',
                  url: 'https://v.qq.com/x/cover/stub/ep2.html',
                  platform: 'douban',
                ),
              ],
            ),
          ];
        },
        onFetchByBangumiId: (bid) async {
          fetchByBangumiCalls++;
          return const [
            BuiltInEpisodeLink(
              episodeId: 50001,
              title: '第1集 冒险的终点',
              url: 'https://v.qq.com/x/cover/stub/ep1.html',
              platform: 'douban',
            ),
            BuiltInEpisodeLink(
              episodeId: 50002,
              title: '第2集 不必是魔法',
              url: 'https://v.qq.com/x/cover/stub/ep2.html',
              platform: 'douban',
            ),
          ];
        },
        onFetchDanmu: (url) async => const [
          DanmakuComment(p: '10.0,1,16777215,[douban]', m: '好听！', cid: 1),
          DanmakuComment(p: '20.0,5,16776960,[douban]', m: '神作', cid: 2),
        ],
      );

      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_dm_engine_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.saveDanmakuSettings(
        const DanmakuSettings(sourceOrder: ['douban']),
      );
      final engine = BuiltInDanmakuEngine(
        customSources: {'douban': fakeSource, 'tencent': fakeSource},
      );
      final service = DanmakuService(storage: storage, engine: engine);

      // Episode 1: resolves at Stage 2 via BuiltInDanmakuEngine and remembers animeId + source + bangumiId
      final ep1 = await service.autoMatchAndLoad(
        title: '葬送的芙莉莲',
        fileName: '葬送的芙莉莲 S01E01.mkv',
        episodeIndex: 0,
        episodeNumber: 1,
        totalFiles: 28,
        mediaKey: 'title:葬送的芙莉莲',
      );
      expect(ep1.kind, DanmakuAutoMatchKind.loaded);
      expect(ep1.loaded!.info.episodeId, 50001);
      expect(ep1.loaded!.items, hasLength(2));
      expect(searchCalls, 1);

      final memory = storage.getDanmakuMemory('title:葬送的芙莉莲');
      expect(memory?.source, 'douban');
      expect(memory?.bangumiId, 'frieren_s1');

      // Simulate app restart (empty engine in-memory cache): Stage 1 restores episodes via bangumiId!
      engine.clearCache();
      final ep2 = await service.autoMatchAndLoad(
        title: '葬送的芙莉莲',
        fileName: '葬送的芙莉莲 S01E02.mkv',
        episodeIndex: 1,
        episodeNumber: 2,
        totalFiles: 28,
        mediaKey: 'title:葬送的芙莉莲',
      );
      expect(ep2.kind, DanmakuAutoMatchKind.loaded);
      expect(ep2.loaded!.info.episodeId, 50002);
      expect(fetchByBangumiCalls, 1);
      expect(searchCalls, 1); // Did NOT need to re-search!
    });
  });

  // ---------------------------------------------------------------------------
  // 3. PanSou API, Relevance Scoring & PanCheck Completeness Analysis
  // ---------------------------------------------------------------------------
  group('PanSou & PanCheck Engines', () {
    test('PansouRelevance 4-tier scoring, short tokens, Roman numerals & tags',
        () {
      expect(PansouRelevance.scoreNoteRelevance('庆余年', '慶餘年 全46集 4K HDR'), 3);
      expect(PansouRelevance.scoreNoteRelevance('F1', 'F1.2025.2160P.HDR'), 3);
      expect(PansouRelevance.scoreNoteRelevance('F1', 'AF1000 纪录片'), 0);
      expect(PansouRelevance.scoreNoteRelevance('1917 4K', '1917 蓝光原盘'), 2);
      expect(
        PansouRelevance.scoreNoteRelevance('斗破苍穹：双帝之战', '双帝之战 4K高帧率'),
        1,
      );
      expect(PansouRelevance.scoreNoteRelevance('沙丘2', '流浪地球2 4K'), 0);

      final rel = PansouRelevance.filterAndSortByRelevance('庆余年', const {
        'quark': [
          PansouLink(url: 'https://pan.quark.cn/s/bad', note: '无关影片 4K'),
          PansouLink(url: 'https://pan.quark.cn/s/good', note: '庆余年 2160P 杜比视界 中字'),
        ],
      });
      expect(rel.filteredIrrelevantCount, 1);
      expect(rel.filteredByType['quark'], hasLength(1));

      final tags = PansouRelevance.extractNoteTags(
        '沙丘2 2160P REMUX 杜比视界 HDR10+ 60FPS 中字',
      );
      expect(tags, containsAll(['Remux', '4K', '杜比视界', 'HDR10+', '高帧率', '中字']));
    });

    test('PansouService authenticates, retries on 401, filters blacklist & healthChecks',
        () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      var loginCount = 0;
      var searchCount = 0;
      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/api/health') {
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'status': 'ok'}));
        } else if (path == '/api/auth/login') {
          loginCount++;
          req.response
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'token': 'tok_$loginCount',
                'expires_at': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
              }),
            );
        } else if (path == '/api/search') {
          searchCount++;
          if (searchCount == 1) {
            // Force a 401 on first attempt to verify auto-relogin retry!
            req.response.statusCode = 401;
          } else {
            req.response
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'data': {
                    'total': 3,
                    'merged_by_type': {
                      'quark': [
                        {
                          'url': 'https://pan.quark.cn/s/ok123',
                          'password': 'ab12',
                          'note': '沙丘2 4K 原盘',
                          'source': 'tg:4k',
                        },
                        {
                          'url': 'https://pan.quark.cn/s/spam',
                          'note': '沙丘2 枪版 抢先版',
                          'source': 'tg:spam',
                        },
                      ],
                      'aliyun': [
                        {
                          'url': 'https://www.alipan.com/s/disabled1',
                          'note': '沙丘2 阿里',
                        },
                      ],
                    },
                  },
                }),
              );
          }
        }
        await req.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_ps_http_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.savePansouSettings(
        PansouSettings(
          enabled: true,
          apiUrl: 'http://127.0.0.1:${server.port}',
          username: 'alice',
          password: 'secret',
          keywordBlacklist: const ['枪版'],
          enabledCloudTypes: const ['quark', 'uc', 'baidu'],
        ),
      );
      final service = PansouService(storage: storage);

      final health = await service.healthCheck('http://127.0.0.1:${server.port}');
      expect(health, contains('连接正常'));

      final res = await service.search('沙丘2');
      expect(loginCount, 2); // Initial login + 401 retry re-login
      expect(searchCount, 2);
      expect(res.mergedByType.keys, ['quark']); // aliyun stripped as disabled
      expect(res.mergedByType['quark'], hasLength(1)); // blacklist stripped spam
      expect(res.mergedByType['quark']!.first.password, 'ab12');
    });

    test('ShareCompletenessAnalyzer detects complete, multi-version, missing & empty',
        () {
      expect(
        ShareCompletenessAnalyzer.extractExpectedEpisodesFromNote('三体 全30集 4K'),
        30,
      );
      expect(
        ShareCompletenessAnalyzer.extractExpectedEpisodesFromNote('三体 更新至12集 全30集'),
        isNull,
      );

      // 3 episodes x 2 qualities = 6 files -> episodeCount=3, versionCount=2, complete
      final multiQuality = ShareCompletenessAnalyzer.analyze(const [
        ShareVideoInput(name: 'S01E01.2160p.mkv', folderPath: '4K', size: 500000000),
        ShareVideoInput(name: 'S01E02.2160p.mkv', folderPath: '4K', size: 500000000),
        ShareVideoInput(name: 'S01E03.2160p.mkv', folderPath: '4K', size: 500000000),
        ShareVideoInput(name: 'S01E01.1080p.mkv', folderPath: '1080P', size: 200000000),
        ShareVideoInput(name: 'S01E02.1080p.mkv', folderPath: '1080P', size: 200000000),
        ShareVideoInput(name: 'S01E03.1080p.mkv', folderPath: '1080P', size: 200000000),
        // Tiny decoy ad clip < 2MB should be ignored
        ShareVideoInput(name: '关注公众号防走丢.mp4', folderPath: '', size: 500000),
      ]);
      expect(multiQuality.contentStatus, PancheckContentStatus.complete);
      expect(multiQuality.episodeCount, 3);
      expect(multiQuality.versionCount, 2);
      expect(multiQuality.videoFileCount, 6);

      // Missing middle episode (Ep 2) -> incomplete
      final gap = ShareCompletenessAnalyzer.analyze(const [
        ShareVideoInput(name: '第01集.mkv', size: 500000000),
        ShareVideoInput(name: '第03集.mkv', size: 500000000),
      ]);
      expect(gap.contentStatus, PancheckContentStatus.incomplete);
      expect(gap.missingEpisodes, [2]);
      expect(gap.missingSummary, contains('2'));

      // Empty share -> empty
      final empty = ShareCompletenessAnalyzer.analyze(const []);
      expect(empty.contentStatus, PancheckContentStatus.empty);

      // Round-robin batch builder
      final batch = PancheckService.buildBatchInputs(
        const {
          'quark': [
            PansouLink(url: 'https://pan.quark.cn/s/q1'),
            PansouLink(url: 'https://pan.quark.cn/s/q2'),
          ],
          'baidu': [
            PansouLink(url: 'https://pan.baidu.com/s/b1'),
          ],
        },
        orderedCloudKeys: const ['quark', 'baidu'],
      );
      expect(
        batch.map((e) => e.url).toList(),
        [
          'https://pan.quark.cn/s/q1',
          'https://pan.baidu.com/s/b1',
          'https://pan.quark.cn/s/q2',
        ],
      );
    });
  });

  // ---------------------------------------------------------------------------
  // 4. Widget Tests for Settings, Search, Detail, DanmakuCanvas & Heatmap
  // ---------------------------------------------------------------------------
  group('Widget Integration', () {
    testWidgets(
        'SettingsPage renders PanSou section and omits relocated Danmaku settings',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_set_port_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      final manager = SourceManager(storage: storage);
      await manager.init();

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(body: SettingsPage(sourceManager: manager)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('PanSou 盘搜配置'), findsOneWidget);
      // PanSou prioritize-bound & auto-check are always active (no Settings toggles)
      expect(find.text('优先显示已绑定网盘'), findsNothing);
      expect(find.text('自动测活过滤失效链接'), findsNothing);
      // VOD M3U8 Ad Filter engine is always active (section removed from Settings)
      expect(find.text('VOD M3U8 去广告引擎'), findsNothing);
      // Danmaku configuration was moved into the player menu
      expect(find.text('弹幕设置'), findsNothing);
      expect(find.byKey(const ValueKey('settings_danmaku_custom')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'SearchPage switches to PanSou tab and DetailPage shows cross-source resume & PanSou tab',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_ui_port_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.setDoubanScrapeEnabled(false);

      // Save watch history from Source A
      await storage.upsertWatchHistory(
        WatchHistoryItem(
          vodKey: 'source_a::1',
          siteKey: 'source_a',
          siteName: '源A',
          vodId: '1',
          title: '星际穿越',
          episodeName: '正片',
          episodeIndex: 0,
          positionMs: 900000,
          durationMs: 7200000,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );

      final manager = SourceManager(storage: storage);
      await manager.init();

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1) SearchPage switches to PanSou mode cleanly
      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(
            body: SearchPage(
              sourceManager: manager,
              onOpenDetail: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('search_mode_pansou')));
      await tester.pumpAndSettle();
      expect(find.text('未配置 PanSou API'), findsOneWidget);

      // 2) DetailPage opened from Source B automatically recognizes Source A history!
      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: DetailPage(
            sourceManager: manager,
            initialItem: const VodItem(
              id: '999',
              siteKey: 'source_b',
              siteName: '源B',
              title: '星际穿越 4K',
              playSources: [
                PlaySource(
                  name: '高速直连',
                  episodes: [
                    PlayEpisode(
                      name: '正片',
                      url: 'https://example.invalid/interstellar.m3u8',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('继续播放 正片 15:00'), findsOneWidget);

      // Switch to PanSou tab on DetailPage
      await tester.tap(find.byKey(const ValueKey('detail_tab_pansou')));
      await tester.pumpAndSettle();
      expect(find.text('未配置 PanSou API'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'PansouPanel defaults to all configured cloud drives and supports in-search cloud filtering',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_ps_filter_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      late _FakePansouService fakePansou;
      late _FakePancheckService fakePancheck;
      final manager = (await tester.runAsync(() async {
        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();
        // Configure ONLY Quark and Baidu (leave UC unbound)
        await storage.setQuarkCookie('__pus=q_ok');
        await storage.setBaiduCookie('BDUSS=bd_ok; STOKEN=s1');
        // Legacy persisted false flags for prioritizeConfigured/autoCheck must
        // normalize to enabled by default on reload.
        final normalized = PansouSettings.fromJson(const {
          'enabled': true,
          'apiUrl': 'https://pansou.example.test',
          'prioritizeConfigured': false,
          'autoCheck': false,
        });
        expect(normalized.prioritizeConfigured, isTrue);
        expect(normalized.autoCheck, isTrue);
        await storage.savePansouSettings(normalized);
        fakePansou = _FakePansouService(storage: storage);
        fakePancheck = _FakePancheckService(storage: storage);
        final m = SourceManager(
          storage: storage,
          pansouService: fakePansou,
          pancheckService: fakePancheck,
        );
        await m.init();
        return m;
      }))!;

      // Verify service default cloud types match configured drives only
      expect(
        manager.pansouService.resolveDefaultCloudTypes().toSet(),
        equals({'quark', 'baidu'}),
      );

      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: PansouPanel(
                sourceManager: manager,
                keyword: '沙丘2',
                autoSearch: true,
                onPlayVod: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default search sent ONLY configured drives (quark + baidu), runs
      // auto-check automatically, shows uniform cloud labels without ★, and
      // displays both healthy results.
      expect(fakePansou.requestedCloudSets, isNotEmpty);
      expect(
        fakePansou.requestedCloudSets.first.toSet(),
        equals({'quark', 'baidu'}),
      );
      expect(
        fakePancheck.checkedUrls,
        containsAll([
          'https://pan.quark.cn/s/qfilter01',
          'https://pan.baidu.com/s/bdfilter01',
        ]),
      );
      expect(find.textContaining('★'), findsNothing);
      expect(find.text('夸克(1)'), findsOneWidget);
      expect(find.text('UC'), findsOneWidget);
      expect(find.text('百度(1)'), findsOneWidget);
      expect(
        tester
            .widget<KineoFocusPill>(
              find.byKey(const ValueKey('pansou_filter_quark')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<KineoFocusPill>(
              find.byKey(const ValueKey('pansou_filter_baidu')),
            )
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<KineoFocusPill>(
              find.byKey(const ValueKey('pansou_filter_uc')),
            )
            .selected,
        isFalse,
      );
      expect(find.text('沙丘2 4K 夸克原画'), findsOneWidget);
      expect(find.text('沙丘2 4K 百度原画'), findsOneWidget);
      expect(find.text('沙丘2 4K UC原画'), findsNothing);

      // Uncheck Baidu -> instant local filter leaves only Quark (no new network call)
      final countBefore = fakePansou.requestedCloudSets.length;
      await tester.tap(find.byKey(const ValueKey('pansou_filter_baidu')));
      await tester.pumpAndSettle();
      expect(fakePansou.requestedCloudSets.length, countBefore);
      expect(find.text('沙丘2 4K 夸克原画'), findsOneWidget);
      expect(find.text('沙丘2 4K 百度原画'), findsNothing);

      // Toggle UC ON -> triggers search including UC and displays UC result below bound Quark!
      await tester.tap(find.byKey(const ValueKey('pansou_filter_uc')));
      await tester.pumpAndSettle();
      expect(fakePansou.requestedCloudSets.length, greaterThan(countBefore));
      expect(fakePansou.requestedCloudSets.last.toSet(), contains('uc'));
      expect(find.text('沙丘2 4K UC原画'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('沙丘2 4K 夸克原画')).dy,
        lessThan(tester.getTopLeft(find.text('沙丘2 4K UC原画')).dy),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('DanmakuCanvas, DanmakuHeatmap & DanmakuStyleSheet render cleanly',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(
            body: Stack(
              children: [
                const Positioned.fill(
                  child: DanmakuCanvas(
                    items: [
                      DanmakuRenderItem(t: 5.0, m: 1, c: 0xFFFFFF, s: '前方高能'),
                      DanmakuRenderItem(t: 5.0, m: 5, c: 0xFF0000, s: '顶部弹幕'),
                    ],
                    settings: DanmakuSettings.defaults,
                    positionSec: 6.0,
                    isPlaying: false,
                    speed: 1.0,
                    visible: true,
                  ),
                ),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: DanmakuHeatmap(
                    data: const DanmakuHeatmapData(
                      buckets: [0.1, 0.5, 0.9, 0.4, 0.2],
                      rawCounts: [2, 10, 20, 8, 4],
                      maxCount: 20,
                      durationSec: 120,
                    ),
                    positionSec: 40,
                    durationSec: 120,
                    onSeek: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.pumpWidget(
        MaterialApp(
          theme: KineoTheme.dark(),
          home: Scaffold(
            body: DanmakuStyleSheet(
              initialSettings: DanmakuSettings.defaults,
              renderedCount: 256,
              visible: true,
              hasLoaded: true,
              onSettingsChanged: (_) {},
              onToggleVisible: () {},
              onOpenMatchPanel: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('弹幕设置'), findsOneWidget);
      expect(find.text('256 条'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
