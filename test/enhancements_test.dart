import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:kineo/core/cloud/baidu_drive.dart';
import 'package:kineo/core/cloud/cloud_subtitle_matcher.dart';
import 'package:kineo/core/cloud/local_stream_proxy.dart';
import 'package:kineo/core/cloud/pan_resolver.dart';
import 'package:kineo/core/cloud/quark_drive.dart';
import 'package:kineo/core/models/live_models.dart';
import 'package:kineo/core/models/site_config.dart';
import 'package:kineo/core/models/vod_item.dart';
import 'package:kineo/core/player/m3u8_ad_filter.dart';
import 'package:kineo/core/sources/cms_source_engine.dart';
import 'package:kineo/core/sources/duanju_engine.dart';
import 'package:kineo/core/sources/epg_service.dart';
import 'package:kineo/core/sources/live_engine.dart';
import 'package:kineo/core/sources/pan_site_engine.dart';
import 'package:kineo/core/sources/subscription_loader.dart';
import 'package:kineo/core/storage/storage_service.dart';
import 'package:kineo/core/utils/http_client.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeHttpClientAdapter implements HttpClientAdapter {
  _FakeHttpClientAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  int requestCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

class _StubCmsEngine extends CmsSourceEngine {
  _StubCmsEngine({
    required this.homes,
    required this.categories,
  });

  final Map<String, HomePageData> homes;
  final Map<String, List<VodItem>> categories;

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
    return categories['${site.key}::$typeId::$page'] ??
        categories['${site.key}::$typeId'] ??
        const [];
  }
}

class _StubPanSiteEngine extends PanSiteEngine {
  _StubPanSiteEngine({
    required this.homes,
    required this.categories,
  });

  final Map<String, HomePageData> homes;
  final Map<String, List<VodItem>> categories;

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
    return categories['${site.key}::$typeId::$page'] ??
        categories['${site.key}::$typeId'] ??
        const [];
  }
}

void main() {
  // ===========================================================================
  // 1. Cloud Drive External Subtitle Discovery, Matching & Mounting
  // ===========================================================================
  group('CloudSubtitleMatcher & Cloud External Subtitles', () {
    test('recognizes subtitle extensions, rejects NFO xml, and scores priority',
        () {
      for (final name in const [
        'ep1.ass',
        'ep1.ssa',
        'ep1.srt',
        'ep1.vtt',
        'ep1.sup',
        'ep1.pgs',
        'ep1.idx',
        'ep1.mks',
        'ep1.ttml',
        'ep1.sbv',
        'ep1.lrc',
        'ep1.sub',
      ]) {
        expect(
          CloudSubtitleMatcher.isSubtitleFileName(name),
          isTrue,
          reason: 'expected $name to be recognized as subtitle',
        );
      }
      expect(CloudSubtitleMatcher.isSubtitleFileName('movie.nfo.xml'), isFalse);
      expect(CloudSubtitleMatcher.isSubtitleFileName('poster.jpg'), isFalse);

      // Priority: 双语 ASS > 简中 ASS > 繁中 ASS > 简中 SRT > EN VTT > SUP
      final bilingualAss =
          CloudSubtitleMatcher.subtitlePriorityScore('Movie.chs&eng.ass');
      final chsAss =
          CloudSubtitleMatcher.subtitlePriorityScore('Movie.zh-hans.ass');
      final chtAss =
          CloudSubtitleMatcher.subtitlePriorityScore('Movie.zh-hant.ass');
      final chsSrt = CloudSubtitleMatcher.subtitlePriorityScore('Movie.chs.srt');
      final enVtt = CloudSubtitleMatcher.subtitlePriorityScore('Movie.eng.vtt');
      final sup = CloudSubtitleMatcher.subtitlePriorityScore('Movie.sup');

      expect(bilingualAss, greaterThan(chsAss));
      expect(chsAss, greaterThan(chtAss));
      expect(chtAss, greaterThan(chsSrt));
      expect(chsSrt, greaterThan(enVtt));
      expect(enVtt, greaterThan(sup));
    });

    test('matches subtitles by stem, season/episode across folders, and single fallback',
        () {
      const videos = [
        VideoSubtitleCandidate(
          fid: 'v1',
          fileName: 'Dune.2021.2160p.Remux.mkv',
          pdir: 'dir_movie',
        ),
        VideoSubtitleCandidate(
          fid: 'v2',
          fileName: 'Severance.S02E05.2160p.WEB-DL.mkv',
          pdir: 'dir_s02',
        ),
      ];
      const subs = [
        CloudSubtitleRef(
          provider: 'quark',
          fid: 's1',
          fileName: 'Dune.2021.2160p.Remux.zh-hans.forced.ass',
          pdir: 'dir_movie',
        ),
        CloudSubtitleRef(
          provider: 'quark',
          fid: 's2',
          fileName: 'Dune.2021.2160p.Remux.eng.srt',
          pdir: 'dir_movie',
        ),
        CloudSubtitleRef(
          provider: 'quark',
          fid: 's3',
          fileName: 'Severance.S02E05.双语.ass',
          pdir: 'dir_subs_separate',
        ),
      ];

      final matched = CloudSubtitleMatcher.matchSubtitlesForVideos(
        videos: videos,
        subtitles: subs,
      );
      expect(matched['v1']?.length, 2);
      expect(matched['v1']!.first.fid, 's1');
      expect(matched['v1']!.first.language, 'zh-Hans');
      expect(matched['v1']!.first.label, contains('简体中文'));
      expect(matched['v2']?.length, 1);
      expect(matched['v2']!.first.fid, 's3');
      expect(matched['v2']!.first.label, contains('双语'));

      final singleMatched = CloudSubtitleMatcher.matchSubtitlesForVideos(
        videos: const [
          VideoSubtitleCandidate(fid: 'only', fileName: 'Film.4K.mkv'),
        ],
        subtitles: const [
          CloudSubtitleRef(
            provider: 'uc',
            fid: 'sub_only',
            fileName: '中英特效.ass',
          ),
        ],
      );
      expect(singleMatched['only']?.single.fid, 'sub_only');
    });

    test('normalizes UTF-8 BOM and UTF-16LE/BE subtitles while keeping binary SUP intact',
        () {
      const text = '1\n00:00:01,000 --> 00:00:03,000\n你好世界\n';
      final utf8Bom =
          Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(text)]);
      expect(
        utf8.decode(
          CloudSubtitleMatcher.normalizeSubtitleBytes(utf8Bom, 'a.srt'),
        ),
        text,
      );

      final leBytes = <int>[0xFF, 0xFE];
      for (final u in text.codeUnits) {
        leBytes.add(u & 0xFF);
        leBytes.add((u >> 8) & 0xFF);
      }
      expect(
        utf8.decode(
          CloudSubtitleMatcher.normalizeSubtitleBytes(
            Uint8List.fromList(leBytes),
            'a.srt',
          ),
        ),
        text,
      );

      final rawSup = Uint8List.fromList([0x50, 0x47, 0x00, 0x01, 0xFF, 0xFE]);
      expect(
        CloudSubtitleMatcher.normalizeSubtitleBytes(rawSup, 'movie.sup'),
        rawSup,
      );
    });

    test('PanResolver discovers Quark share subtitles, caches to disk, and reuses cache',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_sub_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      await storage.setQuarkCookie('__pus=test; __puus=ok');

      var subtitleDownloadHits = 0;
      const assBody =
          '[Script Info]\nTitle: Test\n[Events]\nDialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,测试字幕\n';

      final adapter = _FakeHttpClientAdapter((req) async {
        final url = req.uri.toString();
        if (url.contains('share/sharepage/token')) {
          return ResponseBody.fromString(
            jsonEncode({'status': 200, 'data': {'stoken': 'stk_123'}}),
            200,
            headers: {Headers.contentTypeHeader: ['application/json']},
          );
        }
        if (url.contains('share/sharepage/detail')) {
          return ResponseBody.fromString(
            jsonEncode({
              'status': 200,
              'data': {
                'list': [
                  {
                    'fid': 'vid_01',
                    'file_name': 'Show.S01E01.2160p.mkv',
                    'share_fid_token': 'tok_v1',
                    'size': 2000000000,
                    'dir': false,
                    'file_type': 1,
                  },
                  {
                    'fid': 'sub_01',
                    'file_name': 'Show.S01E01.chs&eng.ass',
                    'share_fid_token': 'tok_s1',
                    'size': 48000,
                    'dir': false,
                    'file_type': 1,
                  },
                ],
              },
              'metadata': {'_total': 2},
            }),
            200,
            headers: {Headers.contentTypeHeader: ['application/json']},
          );
        }
        if (url.contains('file/sort')) {
          return ResponseBody.fromString(
            jsonEncode({
              'status': 200,
              'data': {
                'list': [
                  {
                    'fid': 'temp_dir_1',
                    'file_name': QuarkDriveEngine.tempFolderName,
                    'dir': true,
                  },
                ],
              },
            }),
            200,
            headers: {Headers.contentTypeHeader: ['application/json']},
          );
        }
        if (url.contains('share/sharepage/save')) {
          return ResponseBody.fromString(
            jsonEncode({
              'status': 200,
              'data': {'task_id': 'sub_task_1'},
            }),
            200,
            headers: {Headers.contentTypeHeader: ['application/json']},
          );
        }
        if (url.contains('clouddrive/task')) {
          return ResponseBody.fromString(
            jsonEncode({
              'status': 200,
              'data': {
                'status': 2,
                'save_as': {
                  'save_as_top_fids': ['saved_sub_01'],
                },
              },
            }),
            200,
            headers: {Headers.contentTypeHeader: ['application/json']},
          );
        }
        if (url.contains('file/download')) {
          return ResponseBody.fromString(
            jsonEncode({
              'status': 200,
              'data': [
                {'download_url': 'https://dl.quark.test/sub1.ass'},
              ],
            }),
            200,
            headers: {Headers.contentTypeHeader: ['application/json']},
          );
        }
        if (url.contains('dl.quark.test/sub1.ass')) {
          subtitleDownloadHits++;
          return ResponseBody.fromBytes(
            utf8.encode(assBody),
            200,
            headers: {Headers.contentTypeHeader: ['text/plain']},
          );
        }
        return ResponseBody.fromString('{}', 404);
      });

      final dio = Dio(BaseOptions(responseType: ResponseType.plain))
        ..httpClientAdapter = adapter;
      final http = HttpClient(dio: dio);
      final quark = QuarkDriveEngine(httpClient: http);
      final resolver = PanResolver(storage: storage, quarkDrive: quark);

      final episodes = await resolver.expandShareEpisodes(
        const PlayEpisode(
          name: 'Show',
          url: 'https://pan.quark.cn/s/abc123456',
          panProvider: 'quark',
        ),
      );
      expect(episodes.length, 1);
      expect(episodes.first.panSubtitles.length, 1);
      expect(episodes.first.panSubtitles.first.fid, 'sub_01');
      expect(episodes.first.panSubtitles.first.label, contains('双语'));

      final tracks1 = await resolver.resolveEpisodeSubtitles(episodes.first);
      expect(tracks1.length, 1);
      expect(tracks1.first.format, 'ASS');
      expect(File(tracks1.first.url).existsSync(), isTrue);
      expect(File(tracks1.first.url).readAsStringSync(), contains('测试字幕'));
      expect(subtitleDownloadHits, 1);

      // Second resolution hits local disk cache with zero additional download.
      final tracks2 = await resolver.resolveEpisodeSubtitles(episodes.first);
      expect(tracks2.length, 1);
      expect(tracks2.first.url, tracks1.first.url);
      expect(subtitleDownloadHits, 1);
    });

    test('BaiduDriveEngine.parseInlineSharePageHtml captures inline subtitles',
        () {
      const html = '''
        <script>
          locals.mset({"shareid":12345,"share_uk":67890,"file_list":[
            {"fs_id":111,"server_filename":"Ep01.4K.mkv","path":"/show/Ep01.4K.mkv","size":999,"isdir":0},
            {"fs_id":222,"server_filename":"Ep01.4K.chs.srt","path":"/show/Ep01.4K.chs.srt","size":123,"isdir":0}
          ]});
        </script>
      ''';
      final parsed = BaiduDriveEngine.parseInlineSharePageHtml(html);
      expect(parsed.files.length, 1);
      expect(parsed.subtitles.length, 1);
      expect(parsed.subtitles.first.fileName, 'Ep01.4K.chs.srt');
    });
  });

  // ===========================================================================
  // 2. VOD M3U8 Ad-Filtering Engine & LocalStreamProxy Integration
  // ===========================================================================
  group('M3u8AdFilter & LocalStreamProxy VOD Ad Filtering', () {
    test(
        'removes pre-roll, mid-roll divergent discontinuity blocks, keyword ads, and preserves AES-128 EXT-X-KEY',
        () {
      const m3u8 = '''#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXT-X-KEY:METHOD=AES-128,URI="https://main.cdn/k1.key"
#EXTINF:5.0,
https://ad.tracker.net/ads/pre0.ts
#EXT-X-DISCONTINUITY
#EXTINF:10.0,
https://main.cdn/v1/seg001.ts
#EXTINF:10.0,
https://main.cdn/v1/seg002.ts
#EXTINF:10.0,
https://main.cdn/v1/seg003.ts
#EXT-X-DISCONTINUITY
#EXT-X-KEY:METHOD=NONE
#EXTINF:6.0,
https://promo.other.org/clip/xyz01.ts
#EXTINF:6.0,
https://promo.other.org/clip/xyz02.ts
#EXT-X-DISCONTINUITY
#EXT-X-KEY:METHOD=AES-128,URI="https://main.cdn/k1.key"
#EXTINF:10.0,
https://main.cdn/v1/seg004.ts
#EXTINF:4.0,
https://main.cdn/v1/custom_banner_01.ts
#EXTINF:10.0,
https://main.cdn/v1/seg005.ts
#EXT-X-ENDLIST''';

      final result = M3u8AdFilter.filter(
        m3u8,
        config: const M3u8AdFilterConfig(
          enabled: true,
          filterDiscontinuityAds: true,
          stripDiscontinuity: true,
          customKeywords: ['custom_banner'],
        ),
        baseUri: Uri.parse('https://main.cdn/v1/index.m3u8'),
      );

      expect(result.removedSegments, 4);
      expect(result.removedDiscontinuities, 3);
      expect(result.removedDurationSec, closeTo(21.0, 0.01));
      expect(result.filtered, contains('seg001.ts'));
      expect(result.filtered, contains('seg004.ts'));
      expect(result.filtered, contains('seg005.ts'));
      expect(result.filtered, isNot(contains('pre0.ts')));
      expect(result.filtered, isNot(contains('xyz01.ts')));
      expect(result.filtered, isNot(contains('custom_banner_01.ts')));
      expect(result.filtered, isNot(contains('#EXT-X-DISCONTINUITY')));
      expect(result.filtered, contains('#EXT-X-KEY:METHOD=AES-128'));
      expect(result.filtered, isNot(contains('METHOD=NONE')));
    });

    test('does not alter master playlists and persists M3u8AdFilterConfig',
        () async {
      const master = '''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1920x1080
1080p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
720p/index.m3u8''';
      final res = M3u8AdFilter.filter(master);
      expect(res.removedSegments, 0);
      expect(res.filtered, contains('1080p/index.m3u8'));

      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_adcfg_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();

      const customCfg = M3u8AdFilterConfig(
        enabled: true,
        filterDiscontinuityAds: false,
        stripDiscontinuity: true,
        customKeywords: ['promo', '/adv/'],
      );
      await storage.saveAdFilterConfig(customCfg);
      final loaded = storage.getAdFilterConfig();
      expect(loaded.enabled, isTrue);
      expect(loaded.filterDiscontinuityAds, isFalse);
      expect(loaded.customKeywords, ['promo', '/adv/']);
    });

    test('PanResolver routes VOD M3U8 through LocalStreamProxy when enableVodAdFilter is true',
        () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));

      upstream.listen((req) async {
        if (req.uri.path == '/master.m3u8') {
          req.response.statusCode = HttpStatus.ok;
          req.response.write(
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nmedia.m3u8\n',
          );
        } else if (req.uri.path == '/media.m3u8') {
          req.response.statusCode = HttpStatus.ok;
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-TARGETDURATION:10\n'
            '#EXTINF:10.0,\nseg01.ts\n'
            '#EXTINF:10.0,\nseg02.ts\n'
            '#EXTINF:10.0,\nseg03.ts\n'
            '#EXT-X-DISCONTINUITY\n'
            '#EXTINF:5.0,\nhttps://ads.example.com/ad/spot1.ts\n'
            '#EXT-X-DISCONTINUITY\n'
            '#EXTINF:10.0,\nseg04.ts\n'
            '#EXT-X-ENDLIST\n',
          );
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_vod_hls_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();
      // Even if legacy persisted preferences disabled the filter or stored
      // custom keywords, VOD M3U8 ad filtering always runs with built-in defaults.
      await storage.saveAdFilterConfig(
        const M3u8AdFilterConfig(
          enabled: false,
          filterDiscontinuityAds: false,
          stripDiscontinuity: false,
          customKeywords: ['seg01'],
        ),
      );

      final proxy = LocalStreamProxy();
      addTearDown(proxy.dispose);
      final resolver = PanResolver(storage: storage, streamProxy: proxy);

      final masterUrl = 'http://127.0.0.1:${upstream.port}/master.m3u8';
      final prepared = await resolver.prepareStreamForPlayback(
        url: masterUrl,
        headers: const {},
        qualityLabel: '直链',
        useLocalProxy: false,
        enableVodAdFilter: true,
      );
      expect(prepared.isProxied, isTrue);
      expect(prepared.url, contains('/hls.m3u8'));

      final client = HttpClient();
      final rewrittenMaster = await client.getText(prepared.url);
      final subPlaylistLine = rewrittenMaster
          .split('\n')
          .map((l) => l.trim())
          .firstWhere((l) => l.startsWith('http://127.0.0.1:'));
      expect(subPlaylistLine, contains('/hls.m3u8'));

      final filteredMedia = await client.getText(subPlaylistLine);
      expect(filteredMedia, contains('seg01.ts'));
      expect(filteredMedia, contains('seg04.ts'));
      expect(filteredMedia, isNot(contains('spot1.ts')));
      expect(filteredMedia, isNot(contains('#EXT-X-DISCONTINUITY')));
    });
  });

  // ===========================================================================
  // 3. XMLTV + .gz EPG & Live Line Batch Probing
  // ===========================================================================
  group('XMLTV/.gz EPG Service & LiveEngine Batch Probing', () {
    test('extracts x-tvg-url from M3U header and epg field from TVBox lives JSON',
        () {
      const m3u = '#EXTM3U x-tvg-url="https://epg.test/all.xml.gz"\n'
          '#EXTINF:-1 tvg-id="CCTV1" tvg-logo="https://img.test/1.png" group-title="央视",CCTV-1 综合\n'
          'https://cdn1.test/cctv1.m3u8\n';
      final parsed = LiveEngine().parseWithMeta(m3u);
      expect(parsed.tvgUrl, 'https://epg.test/all.xml.gz');
      expect(parsed.groups.length, 1);
      expect(parsed.groups.first.channels.first.epgId, 'CCTV1');

      const tvbox = '''
      {
        "sites": [],
        "lives": [
          {"name": "主力直播", "url": "https://live.test/list.m3u", "epg": "https://epg.test/guide.xml.gz"}
        ]
      }
      ''';
      final imported = SubscriptionLoader().parseSubscriptionText(tvbox);
      expect(imported.lives.length, 1);
      expect(imported.lives.first.epgUrl, 'https://epg.test/guide.xml.gz');
    });

    test('parses plain & GZIP-compressed XMLTV, matches channels fuzzily, and caches to disk',
        () async {
      const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<tv>
  <channel id="1">
    <display-name>CCTV-1</display-name>
    <display-name>CCTV1综合</display-name>
  </channel>
  <programme start="20261210190000 +0800" stop="20261210193000 +0800" channel="1">
    <title>新闻联播</title>
    <desc>每日要闻播报</desc>
  </programme>
  <programme start="20261210193000 +0800" stop="20261210200000 +0800" channel="1">
    <title>焦点访谈</title>
  </programme>
</tv>''';

      final gzBytes = Uint8List.fromList(gzip.encode(utf8.encode(xml)));
      final decoded = EpgService.decodeMaybeGzip(
        gzBytes,
        url: 'https://epg.test/e.xml.gz',
      );
      expect(decoded, contains('新闻联播'));

      var serverHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        serverHits++;
        req.response.statusCode = HttpStatus.ok;
        req.response.add(gzBytes);
        await req.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_epg_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();

      final epgService = EpgService(storage: storage);
      final epgUrl = 'http://127.0.0.1:${server.port}/guide.xml.gz';

      final queryTime = DateTime.utc(2026, 12, 10, 11, 15); // 19:15 +0800
      final schedule = await epgService.queryChannel(
        epgUrl: epgUrl,
        channelName: 'CCTV-1 综合高清',
        now: queryTime,
      );
      expect(schedule.programs.length, 2);
      expect(schedule.currentProgram?.title, '新闻联播');
      expect(schedule.nextProgram?.title, '焦点访谈');
      expect(
        schedule.currentProgram
            ?.progressAt(queryTime.millisecondsSinceEpoch ~/ 1000),
        closeTo(0.5, 0.01),
      );
      expect(serverHits, 1);

      // New EpgService instance should hit 6h disk cache with zero network requests.
      final epgService2 = EpgService(storage: storage);
      final cachedSchedule = await epgService2.queryChannel(
        epgUrl: epgUrl,
        channelName: 'CCTV1',
        now: queryTime,
      );
      expect(cachedSchedule.currentProgram?.title, '新闻联播');
      expect(serverHits, 1);
    });

    test('EpgService default past window retains 7 days of catch-up history and prunes >7d expired programmes',
        () {
      const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<tv>
  <channel id="1"><display-name>CCTV1</display-name></channel>
  <programme start="20261202190000 +0800" stop="20261202193000 +0800" channel="1">
    <title>十天前旧节目</title>
  </programme>
  <programme start="20261206190000 +0800" stop="20261206193000 +0800" channel="1">
    <title>六天前回看节目</title>
  </programme>
  <programme start="20261212190000 +0800" stop="20261212193000 +0800" channel="1">
    <title>今日新闻联播</title>
  </programme>
</tv>''';

      final now = DateTime.utc(2026, 12, 12, 11, 15); // 2026-12-12 19:15 +0800
      final map = EpgService.parseXmltv(xml, now: now);
      final schedule = EpgService.queryChannelFromMap(
        map,
        channelName: 'CCTV1',
        now: now,
      );
      final titles = schedule.programs.map((p) => p.title).toList();
      expect(titles, isNot(contains('十天前旧节目')));
      expect(titles, contains('六天前回看节目'));
      expect(titles, contains('今日新闻联播'));
      expect(schedule.currentProgram?.title, '今日新闻联播');
    });

    test('LiveEngine.probeLines and probeGroupChannels measure latency, throughput, and errors',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final payload = Uint8List(32 * 1024);

      server.listen((req) async {
        if (req.uri.path == '/fast.ts') {
          req.response.statusCode = HttpStatus.ok;
          req.response.add(payload);
        } else if (req.uri.path == '/slow.ts') {
          await Future<void>.delayed(const Duration(milliseconds: 90));
          req.response.statusCode = HttpStatus.ok;
          req.response.add(payload);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final base = 'http://127.0.0.1:${server.port}';
      final engine = LiveEngine();
      final results = await engine.probeLines([
        '$base/fast.ts',
        '$base/slow.ts',
        '$base/dead.ts',
      ]);

      expect(results.length, 3);
      expect(results[0].ok, isTrue);
      expect(results[0].speedBps, greaterThan(0));
      expect(results[1].ok, isTrue);
      expect(results[1].latencyMs, greaterThanOrEqualTo(70));
      expect(results[2].ok, isFalse);
      expect(results[2].statusCode, 404);

      final groupResults = await engine.probeGroupChannels([
        LiveChannel(name: 'Ch1', urls: ['$base/dead.ts', '$base/fast.ts']),
        LiveChannel(name: 'Ch2', urls: ['$base/dead.ts']),
      ]);
      expect(groupResults[0]?.ok, isTrue);
      expect(groupResults[0]?.url, '$base/fast.ts');
      expect(groupResults[1]?.ok, isFalse);
    });
  });

  // ===========================================================================
  // 4. Short Drama (短剧聚合) Engine
  // ===========================================================================
  group('DuanjuEngine', () {
    test('detects short-drama categories across CMS + Pan sites, caches, and deduplicates recommends',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = Directory.systemTemp.createTempSync('kineo_duanju_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final storage = StorageService(supportDirectory: tempDir);
      await storage.init();

      expect(DuanjuEngine.isDuanjuCategoryName('热门短剧'), isTrue);
      expect(DuanjuEngine.isDuanjuCategoryName('反转爽剧'), isTrue);
      expect(DuanjuEngine.isDuanjuCategoryName('微短剧'), isTrue);
      expect(DuanjuEngine.isDuanjuCategoryName('电影'), isFalse);

      const cmsSite = SiteConfig(
        key: 'cms1',
        name: '极速资源',
        type: SiteType.cmsJson,
        apiUrl: 'https://cms1.test/api.php/provide/vod',
      );
      const panSite = SiteConfig(
        key: 'pan1',
        name: '玩偶4K',
        type: SiteType.panHtml,
        apiUrl: 'https://pan1.test',
      );
      const normalSite = SiteConfig(
        key: 'cms2',
        name: '纯电影站',
        type: SiteType.cmsJson,
        apiUrl: 'https://cms2.test/api.php/provide/vod',
      );

      final cms = _StubCmsEngine(
        homes: {
          'cms1': const HomePageData(
            categories: [
              VodCategory(typeId: '1', typeName: '电影'),
              VodCategory(typeId: '28', typeName: '短剧'),
              VodCategory(typeId: '29', typeName: '反转爽剧'),
            ],
          ),
          'cms2': const HomePageData(
            categories: [VodCategory(typeId: '1', typeName: '电影')],
          ),
        },
        categories: {
          'cms1::28::1': const [
            VodItem(
              id: 'd1',
              siteKey: 'cms1',
              siteName: '极速资源',
              title: '《龙王赘婿归来》',
              posterUrl: '',
              remarks: '全80集',
            ),
            VodItem(
              id: 'd2',
              siteKey: 'cms1',
              siteName: '极速资源',
              title: '闪婚总裁太宠我',
              posterUrl: 'https://img.test/d2.jpg',
              remarks: '全60集',
            ),
          ],
        },
      );
      final pan = _StubPanSiteEngine(
        homes: {
          'pan1': const HomePageData(
            categories: [VodCategory(typeId: '6', typeName: '热门短剧')],
          ),
        },
        categories: {
          'pan1::6::1': const [
            VodItem(
              id: 'p1',
              siteKey: 'pan1',
              siteName: '玩偶4K',
              title: '龙王赘婿归来',
              posterUrl: 'https://img.test/d1_hd.jpg',
              remarks: '4K全集',
            ),
          ],
        },
      );

      final engine = DuanjuEngine(
        storage: storage,
        cmsEngine: cms,
        panSiteEngine: pan,
      );

      final detected =
          await engine.detectSources([cmsSite, panSite, normalSite]);
      expect(detected.length, 2);
      expect(detected[0].siteKey, 'cms1');
      expect(detected[0].typeId, '28');
      expect(detected[0].subCategories.length, 1);
      expect(detected[1].siteKey, 'pan1');

      final recs = await engine.fetchRecommends([cmsSite, panSite, normalSite]);
      expect(recs.length, 2);
      expect(recs.first.posterUrl, 'https://img.test/d1_hd.jpg');
      expect(recs.last.title, '闪婚总裁太宠我');
    });
  });
}
