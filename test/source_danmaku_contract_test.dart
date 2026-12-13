import 'dart:convert';
import 'dart:io' show Directory;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kineo/core/danmaku/danmaku_models.dart';
import 'package:kineo/core/danmaku/danmaku_service.dart';
import 'package:kineo/core/danmaku/danmaku_url_resolver.dart';
import 'package:kineo/core/danmaku/engine/built_in_danmaku_engine.dart';
import 'package:kineo/core/danmaku/engine/danmaku_source_base.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/subscription_loader.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/http_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _StubResponseHandler = Future<ResponseBody> Function(
  RequestOptions options,
);

class _StubHttpAdapter implements HttpClientAdapter {
  _StubHttpAdapter(this.handler);

  final _StubResponseHandler handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

HttpClient _makeStubHttpClient(_StubHttpAdapter adapter) {
  final dio = Dio(
    BaseOptions(
      responseType: ResponseType.plain,
      validateStatus: (status) =>
          status != null && status >= 200 && status < 400,
    ),
  )..httpClientAdapter = adapter;
  return HttpClient(dio: dio);
}

class _CountingBuiltInSource extends BuiltInDanmakuSource {
  _CountingBuiltInSource(this._key, {this.entries = const []});

  final String _key;
  final List<BuiltInAnimeEntry> entries;
  int searchCalls = 0;

  @override
  String get key => _key;

  @override
  String get displayName => _key;

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    searchCalls++;
    return entries;
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    return const [
      DanmakuComment(p: '3.00,1,16777215,[hongguo]', m: '红果兜底弹幕'),
    ];
  }
}

void main() {
  group('Unified Subscription & CMS Danmaku Parsing', () {
    test('SiteConfig serializes and restores danmakuUrl and aliases', () {
      const site = SiteConfig(
        key: 'open_apex_drama',
        name: '红果短剧 · Apex',
        type: SiteType.cmsJson,
        apiUrl: 'https://drama.example.com/t/sec/api.php/provide/vod/',
        danmakuUrl:
            'https://drama.example.com/t/sec/danmaku/{vodId}/{playId}.xml',
      );
      final encoded = site.toJson();
      expect(encoded['danmakuUrl'], site.danmakuUrl);

      final roundTrip = SiteConfig.fromJson(encoded);
      expect(roundTrip.danmakuUrl, site.danmakuUrl);

      final alias = SiteConfig.fromJson(const {
        'key': 's2',
        'name': 'Alias',
        'type': 'cmsJson',
        'apiUrl': 'https://a.example.com/api.php/provide/vod/',
        'danmaku': 'https://dm.example.com/?url={playUrl}',
      });
      expect(alias.danmakuUrl, 'https://dm.example.com/?url={playUrl}');
    });

    test('SubscriptionLoader preserves {placeholders} in site danmaku templates',
        () {
      final loader = SubscriptionLoader();
      final subText = jsonEncode({
        'sites': [
          {
            'key': 'open_apex_drama',
            'name': '红果短剧 · Apex',
            'type': 1,
            'api': 'https://drama.example.com/t/mysecret/api.php/provide/vod/',
            'danmaku':
                'https://drama.example.com/t/mysecret/danmaku/{vodId}/{playId}.xml',
          },
          {
            'key': 'relative_src',
            'name': '相对路径源',
            'type': 1,
            'api': 'api.php/provide/vod/',
            'danmaku': 'danmaku/{vodId}/{playId}.xml',
          },
        ],
      });

      final result = loader.parseSubscriptionText(
        subText,
        baseUrl: 'https://drama.example.com/t/mysecret/tvbox.json',
      );
      expect(result.sites, hasLength(2));
      expect(
        result.sites[0].danmakuUrl,
        'https://drama.example.com/t/mysecret/danmaku/{vodId}/{playId}.xml',
      );
      expect(
        result.sites[1].danmakuUrl,
        'https://drama.example.com/t/mysecret/danmaku/{vodId}/{playId}.xml',
      );
    });

    test(
      'CmsSourceEngine applies single shared vod_danmaku_url group across all quality routes',
      () {
        const site = SiteConfig(
          key: 'open_apex_drama',
          name: '红果短剧 · Apex',
          type: SiteType.cmsJson,
          apiUrl: 'https://drama.example.com/t/sec/api.php/provide/vod/',
        );
        final engine = CmsSourceEngine();
        final parsed = engine.parseJsonHome({
          'code': 1,
          'list': [
            {
              'vod_id': '710001',
              'vod_name': '龙王归来',
              'type_name': '短剧',
              'vod_play_from': '自动最高清\$\$\$1080P',
              'vod_play_url':
                  '第1集\$https://drama.example.com/t/sec/play/810001.mp4?q=best&sid=710001'
                      '#第2集\$https://drama.example.com/t/sec/play/810002.mp4?q=best&sid=710001'
                      '\$\$\$'
                      '第1集\$https://drama.example.com/t/sec/play/810001.mp4?q=1080p&sid=710001'
                      '#第2集\$https://drama.example.com/t/sec/play/810002.mp4?q=1080p&sid=710001',
              'vod_danmaku_url':
                  '第1集\$https://drama.example.com/t/sec/danmaku/710001/810001.xml'
                      '#第2集\$/t/sec/danmaku/710001/810002.xml',
            },
          ],
        }, site);

        expect(parsed.items, hasLength(1));
        final vod = parsed.items.first;
        expect(vod.playSources, hasLength(2));
        for (final route in vod.playSources) {
          expect(route.episodes, hasLength(2));
          expect(
            route.episodes[0].danmakuUrl,
            'https://drama.example.com/t/sec/danmaku/710001/810001.xml',
          );
          expect(
            route.episodes[1].danmakuUrl,
            'https://drama.example.com/t/sec/danmaku/710001/810002.xml',
          );
        }

        // PlayEpisode serialization preserves danmakuUrl cleanly
        final epRoundTrip =
            PlayEpisode.fromJson(vod.playSources.first.episodes.first.toJson());
        expect(
          epRoundTrip.danmakuUrl,
          'https://drama.example.com/t/sec/danmaku/710001/810001.xml',
        );
      },
    );

    test('CmsSourceEngine supports per-route vod_danmaku_url and XML <danmaku>',
        () {
      final sources = CmsSourceEngine.parsePlaySources(
        '线路A\$\$\$线路B',
        '第1集\$https://cdn.example.com/a1.mp4\$\$\$第1集\$https://cdn.example.com/b1.mp4',
        danmakuUrl:
            'https://dm.example.com/a1.xml\$\$\$https://dm.example.com/b1.xml',
      );
      expect(sources, hasLength(2));
      expect(sources[0].episodes[0].danmakuUrl, 'https://dm.example.com/a1.xml');
      expect(sources[1].episodes[0].danmakuUrl, 'https://dm.example.com/b1.xml');

      const xmlSite = SiteConfig(
        key: 'xml_site',
        name: 'XML站',
        type: SiteType.cmsXml,
        apiUrl: 'https://xml.example.com/api.php/provide/vod/at/xml/',
      );
      final xmlHome = CmsSourceEngine().parseXmlHome('''
<?xml version="1.0" encoding="UTF-8"?>
<rss><list>
  <video>
    <id>42</id>
    <name>测试剧</name>
    <danmaku><![CDATA[/dm/42/1.xml]]></danmaku>
    <dl><dd flag="mp4"><![CDATA[第1集\$https://xml.example.com/v/1.mp4]]></dd></dl>
  </video>
</list></rss>
''', xmlSite);
      expect(xmlHome.items, hasLength(1));
      expect(
        xmlHome.items.first.playSources.first.episodes.first.danmakuUrl,
        'https://xml.example.com/dm/42/1.xml',
      );
    });
  });

  group('DanmakuSourceUrlResolver', () {
    const vod = VodItem(
      id: '710001',
      siteKey: 'open_apex_drama',
      siteName: '红果短剧 · Apex',
      title: '龙王归来',
      year: '2026',
    );

    test('prioritizes explicit episode danmakuUrl over site template', () {
      const site = SiteConfig(
        key: 'open_apex_drama',
        name: '红果短剧 · Apex',
        type: SiteType.cmsJson,
        apiUrl: 'https://drama.example.com/t/sec/api.php/provide/vod/',
        danmakuUrl:
            'https://drama.example.com/t/sec/danmaku/{vodId}/{playId}.xml',
      );
      const ep = PlayEpisode(
        name: '第1集',
        url: 'https://drama.example.com/t/sec/play/810001.mp4?q=best&sid=710001',
        danmakuUrl: 'https://custom.example.com/explicit.xml',
      );
      expect(
        DanmakuSourceUrlResolver.resolve(vod: vod, episode: ep, site: site),
        'https://custom.example.com/explicit.xml',
      );
    });

    test('expands site template placeholders and bare gateway endpoints', () {
      const ep = PlayEpisode(
        name: '第3集',
        url: 'https://drama.example.com/t/sec/play/810003.mp4?q=best&sid=710001',
      );
      const tplSite = SiteConfig(
        key: 'open_apex_drama',
        name: '红果短剧 · Apex',
        type: SiteType.cmsJson,
        apiUrl: 'https://drama.example.com/t/sec/api.php/provide/vod/',
        danmakuUrl:
            'https://drama.example.com/t/sec/danmaku/{vodId}/{playId}.xml',
      );
      expect(
        DanmakuSourceUrlResolver.resolve(
          vod: vod,
          episode: ep,
          site: tplSite,
          episodeIndex: 2,
          episodeNumber: 3,
        ),
        'https://drama.example.com/t/sec/danmaku/710001/810003.xml',
      );

      const gatewaySite = SiteConfig(
        key: 'gw',
        name: '通用弹幕网关源',
        type: SiteType.cmsJson,
        apiUrl: 'https://gw.example.com/api.php/provide/vod/',
        danmakuUrl: 'https://dm.example.com/api',
      );
      expect(
        DanmakuSourceUrlResolver.resolve(
          vod: vod,
          episode: ep,
          site: gatewaySite,
        ),
        'https://dm.example.com/api?url=${Uri.encodeQueryComponent(ep.url)}',
      );

      const titleSite = SiteConfig(
        key: 'title_dm',
        name: '片名模板源',
        type: SiteType.cmsJson,
        apiUrl: 'https://t.example.com/api.php/provide/vod/',
        danmakuUrl: 'https://dm.example.com/search?title={title}&ep={epNumber}',
      );
      expect(
        DanmakuSourceUrlResolver.resolve(
          vod: vod,
          episode: ep,
          site: titleSite,
          episodeIndex: 2,
          episodeNumber: 3,
          cleanTitle: '龙王归来',
        ),
        'https://dm.example.com/search?title=${Uri.encodeComponent('龙王归来')}&ep=3',
      );
    });

    test(
      'derives legacy open-apex-source danmaku URL when neither vod_danmaku_url nor site template exists',
      () {
        const legacySite = SiteConfig(
          key: 'open_apex_drama',
          name: '红果短剧 · Apex',
          type: SiteType.cmsJson,
          apiUrl: 'https://drama.example.com/t/mysecret/api.php/provide/vod/',
        );
        const ep = PlayEpisode(
          name: '第1集',
          url:
              'https://drama.example.com/t/mysecret/play/810001.mp4?q=best&sid=710001',
        );
        expect(
          DanmakuSourceUrlResolver.resolve(
            vod: vod,
            episode: ep,
            site: legacySite,
          ),
          'https://drama.example.com/t/mysecret/danmaku/710001/810001.xml',
        );

        // Must NOT trigger for unrelated third-party CDNs on a different host
        const otherSite = SiteConfig(
          key: 'other',
          name: '其他站',
          type: SiteType.cmsJson,
          apiUrl: 'https://other-cms.example.com/api.php/provide/vod/',
        );
        expect(
          DanmakuSourceUrlResolver.resolve(
            vod: vod,
            episode: ep,
            site: otherSite,
          ),
          isEmpty,
        );
      },
    );
  });

  group('DanmakuService Multi-Format Parser & Stage 0 Remote Loader', () {
    test('unescapes Go xml.EscapeText entities (&#34;, &#39;, &#xA;) without double-unescaping',
        () {
      const xml =
          '<?xml version="1.0" encoding="UTF-8"?><i>'
          '<d p="2.500,1,25,16777215,1700000000,0,0,dm1">'
          '前方高能 &#34;双引号&#34; &#39;单引号&#39; &lt;测试&gt; &amp;lt;原样&amp;gt;'
          '</d></i>';
      final comments = DanmakuService.parseXmlDanmaku(xml);
      expect(comments, hasLength(1));
      expect(
        comments.first.m,
        '前方高能 "双引号" \'单引号\' <测试> &lt;原样&gt;',
      );
      final parsedP = DanmakuService.parsePAttr(comments.first.p);
      expect(parsedP?.time, closeTo(2.5, 0.001));
      expect(parsedP?.mode, 1);
      expect(parsedP?.colorRgb, 0xFFFFFF);
    });

    test('parses DPlayer/ArtPlayer JSON tuples and object arrays uniformly',
        () {
      final dplayerPayload = jsonEncode({
        'code': 0,
        'data': [
          [12.5, 0, '#ff0000', 'u1', '滚动弹幕'],
          [25.0, 'top', 16776960, 'u2', '顶部弹幕'],
          [30.0, 2, 'rgb(0, 255, 0)', 'u3', '底部弹幕'],
        ],
      });
      final comments = DanmakuService.parseCommentsPayload(dplayerPayload);
      expect(comments, hasLength(3));
      expect(comments[0].m, '滚动弹幕');
      expect(DanmakuService.parsePAttr(comments[0].p)?.mode, 1);
      expect(DanmakuService.parsePAttr(comments[0].p)?.colorRgb, 0xFF0000);
      expect(DanmakuService.parsePAttr(comments[1].p)?.mode, 5);
      expect(DanmakuService.parsePAttr(comments[1].p)?.colorRgb, 0xFFFF00);
      expect(DanmakuService.parsePAttr(comments[2].p)?.mode, 4);
      expect(DanmakuService.parsePAttr(comments[2].p)?.colorRgb, 0x00FF00);

      final objectPayload = jsonEncode({
        'danmaku': [
          {'offset_ms': 4500, 'type': 'top', 'color': '#0af', 'text': '对象格式'},
        ],
      });
      final objComments = DanmakuService.parseCommentsPayload(objectPayload);
      expect(objComments, hasLength(1));
      expect(objComments.first.m, '对象格式');
      expect(DanmakuService.parsePAttr(objComments.first.p)?.time,
          closeTo(4.5, 0.001));
      expect(DanmakuService.parsePAttr(objComments.first.p)?.mode, 5);
      expect(DanmakuService.parsePAttr(objComments.first.p)?.colorRgb, 0x00AAFF);
    });

    test(
      'autoMatchAndLoad Stage 0 loads remote XML, caches it, supports forceRefresh, and falls back to hongguo on short dramas',
      () async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('kineo_src_dm_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final storage = StorageService(supportDirectory: tempDir);
        await storage.init();

        var remoteHits = 0;
        final adapter = _StubHttpAdapter((options) async {
          final uri = options.uri.toString();
          if (uri.endsWith('/danmaku/710001/810001.xml')) {
            remoteHits++;
            return ResponseBody.fromString(
              '<?xml version="1.0" encoding="UTF-8"?><i>'
              '<d p="1.500,1,25,16777215,1700000000,0,0,dm$remoteHits">'
              '第$remoteHits次拉取 &#34;高能&#34;</d></i>',
              200,
              headers: {
                Headers.contentTypeHeader: ['application/xml; charset=utf-8'],
              },
            );
          }
          return ResponseBody.fromString('<?xml version="1.0"?><i></i>', 200);
        });

        final hongguoStub = _CountingBuiltInSource(
          'hongguo',
          entries: [
            const BuiltInAnimeEntry(
              anime: DanmakuAnime(
                animeId: 9901,
                animeTitle: '无弹幕站短剧【短剧】from hongguo',
                type: '短剧',
                episodeCount: 1,
                source: 'hongguo',
                bangumiId: '799999',
              ),
              episodes: [
                BuiltInEpisodeLink(
                  episodeId: 990101,
                  title: '【hongguo】 第1集',
                  url: 'hongguo:v1:799999:899999:90',
                  platform: 'hongguo',
                ),
              ],
            ),
          ],
        );
        final doubanStub = _CountingBuiltInSource('douban');
        final engine = BuiltInDanmakuEngine(
          customSources: {
            'douban': doubanStub,
            'hongguo': hongguoStub,
          },
        );
        final service = DanmakuService(
          storage: storage,
          httpClient: _makeStubHttpClient(adapter),
          engine: engine,
        );

        // 1. Stage 0 loads open-apex-source XML directly without touching built-in search.
        final outcome = await service.autoMatchAndLoad(
          title: '龙王归来',
          fileName: '第1集',
          episodeIndex: 0,
          mediaKey: 'title:龙王归来',
          sourceDanmakuUrl:
              'https://drama.example.com/t/sec/danmaku/710001/810001.xml',
          sourceDanmakuLabel: '红果短剧 · Apex · 弹幕',
          preferShortDramaSource: true,
        );
        expect(outcome.kind, DanmakuAutoMatchKind.loaded);
        expect(outcome.loaded!.info.animeTitle, '红果短剧 · Apex · 弹幕');
        expect(outcome.loaded!.info.totalCount, 1);
        expect(outcome.loaded!.items.first.s, '第1次拉取 "高能"');
        expect(remoteHits, 1);
        expect(doubanStub.searchCalls, 0);
        expect(hongguoStub.searchCalls, 0);
        expect(
          service.canForceRefreshEpisode(outcome.loaded!.info.episodeId),
          isTrue,
        );

        // 2. Second load hits cache without extra HTTP call.
        final cached = await service.autoMatchAndLoad(
          title: '龙王归来',
          fileName: '第1集',
          episodeIndex: 0,
          sourceDanmakuUrl:
              'https://drama.example.com/t/sec/danmaku/710001/810001.xml',
        );
        expect(cached.loaded!.info.fromCache, isTrue);
        expect(remoteHits, 1);

        // 3. Force refresh via loadEpisode re-fetches remote URL cleanly.
        final refreshed = await service.loadEpisode(
          episodeId: outcome.loaded!.info.episodeId,
          animeTitle: outcome.loaded!.info.animeTitle,
          episodeTitle: outcome.loaded!.info.episodeTitle,
          forceRefresh: true,
        );
        expect(remoteHits, 2);
        expect(refreshed.items.first.s, '第2次拉取 "高能"');

        // 4. Empty remote XML + preferShortDramaSource falls back to built-in hongguo
        //    even when default sourceOrder does not include hongguo!
        final fallback = await service.autoMatchAndLoad(
          title: '无弹幕站短剧',
          fileName: '第1集',
          episodeIndex: 0,
          sourceDanmakuUrl:
              'https://drama.example.com/t/sec/danmaku/710001/empty.xml',
          preferShortDramaSource: true,
          settingsOverride: const DanmakuSettings(sourceOrder: ['douban']),
        );
        expect(fallback.kind, DanmakuAutoMatchKind.loaded);
        expect(fallback.loaded!.items.first.s, '红果兜底弹幕');
        expect(hongguoStub.searchCalls, greaterThan(0));
      },
    );
  });
}
