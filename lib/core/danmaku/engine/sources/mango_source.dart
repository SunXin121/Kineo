import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

/// Native Dart implementation of Mango TV (`mgtv.com`) danmaku search,
/// monthly showlist episodes, and `galaxy.bz.mgtv.com` CDN/rdbarrage fetching.
class MangoDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'imgo';

  @override
  String get displayName => '芒果 TV';

  String? _deviceId;

  static final RegExp _htmlTagRe = RegExp(r'<[^>]+>');
  static final RegExp _yearRe = RegExp(r'[12][890]\d{2}');

  static final RegExp _blacklistRe = RegExp(
    r'^(.*?)(抢先(看|版)|加更(版)?|花絮|预告|特辑|(特别|惊喜|纳凉)?企划|彩蛋|专访|幕后(花絮)?|直播|纯享|未播|衍生|番外|合伙人手记|会员(专享|加长)|片花|精华|看点|速看|解读|reaction|超前营业|超前(vlog)?|陪看(记)?|影评)(.*?)$',
    caseSensitive: false,
  );

  static int _rgbMapToInt(dynamic rgb) {
    if (rgb is! Map) return -1;
    final r = int.tryParse((rgb['r'] ?? '').toString());
    final g = int.tryParse((rgb['g'] ?? '').toString());
    final b = int.tryParse((rgb['b'] ?? '').toString());
    if (r == null || g == null || b == null) return -1;
    return ((r & 0xFF) << 16) | ((g & 0xFF) << 8) | (b & 0xFF);
  }

  static int _transformV2Color(dynamic v2Color) {
    if (v2Color is! Map) return 0xFFFFFF;
    final l = _rgbMapToInt(v2Color['color_left']);
    final r = _rgbMapToInt(v2Color['color_right']);
    if (l < 0 && r < 0) return 0xFFFFFF;
    if (l < 0) return r;
    if (r < 0) return l;
    return (l + r) ~/ 2;
  }

  String _extractMediaType(String raw) {
    final s = raw.toLowerCase();
    if (s.contains('电影') || s.contains('movie')) return '电影';
    if (s.contains('动漫') || s.contains('动画') || s.contains('anime')) return '动漫';
    if (s.contains('综艺') || s.contains('真人秀') || s.contains('variety')) {
      return '综艺';
    }
    if (s.contains('纪录片') || s.contains('documentary')) return '纪录片';
    return '电视剧';
  }

  Future<List<Map<String, dynamic>>> _rawSearch(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    _deviceId ??= DanmakuCodec.md5Hex(
      'danmu-api-mango-${DateTime.now().millisecondsSinceEpoch}',
    );
    final ts = DateTime.now().millisecondsSinceEpoch;
    final seqId = DanmakuCodec.md5Hex('$_deviceId.$ts');
    final url =
        'https://mobileso.bz.mgtv.com/aphone/search/rebirth/v2?q=${Uri.encodeQueryComponent(keyword)}&_support=10100001&device=23127PN0CC&osVersion=16&appVersion=9.3.3&did=$_deviceId&mac=$_deviceId&seqId=$seqId&ticket=&userId=0&osType=android&type=10&abroad=0';

    try {
      final data = await ctx.getJson(
        url,
        headers: const {
          'User-Agent':
              'Dalvik/2.1.0 (Linux; U; Android 16; 23127PN0CC Build/AP1A.240505.003)',
        },
      );
      final contents = (data is Map ? (data['data'] as Map?) : null)?['contents'];
      if (contents is! List) return const [];

      final results = <Map<String, dynamic>>[];
      for (final c in contents) {
        if (c is! Map || c['type'] != 'mediaRebirthV2' || c['data'] is! List) {
          continue;
        }
        for (final item in c['data'] as List) {
          if (item is! Map) continue;
          final src = (item['source'] ?? '').toString();
          if (src.isNotEmpty && src != 'imgo') continue;
          final clipId = (item['clipId'] ?? '').toString().trim();
          if (clipId.isEmpty) continue;
          final title = (item['title'] ?? '')
              .toString()
              .replaceAll(_htmlTagRe, '')
              .replaceAll(':', '：')
              .trim();
          final descRaw = item['desc'];
          final descText = descRaw is List && descRaw.isNotEmpty
              ? descRaw.first.toString()
              : (descRaw ?? '').toString();
          final yearMatch = _yearRe.firstMatch(descText);
          final typeMatch =
              descText.split('/').first.replaceAll('类型:', '').trim();
          results.add({
            'mediaId': clipId,
            'title': title,
            'type': _extractMediaType(typeMatch),
            'year': yearMatch?.group(0) ?? '',
            'imageUrl': (item['img'] ?? '').toString(),
          });
        }
      }
      return results;
    } catch (_) {
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> fetchCollectionEpisodes(
    String collectionId,
    BuiltInDanmakuContext ctx, {
    bool isMovie = false,
  }) async {
    const headers = {'Referer': 'https://www.mgtv.com/'};
    try {
      if (isMovie) {
        final data = await ctx.getJson(
          'https://pcweb.api.mgtv.com/variety/showlist?allowedRC=1&collection_id=$collectionId&month=&page=1&_support=10000000',
          headers: headers,
        );
        final list = (data is Map ? (data['data'] as Map?) : null)?['list'];
        if (list is! List || list.isEmpty) return const [];
        final maps =
            list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        final intact = maps.where((e) => e['isIntact']?.toString() == '1');
        if (intact.isNotEmpty) return [intact.first];
        final nonTrailer = maps.where((e) => e['isnew']?.toString() != '2');
        if (nonTrailer.isNotEmpty) return [nonTrailer.first];
        return [maps.first];
      }

      final all = <Map<String, dynamic>>[];
      var month = '';
      var pageIndex = 0;
      var totalPages = 1;
      List<String> months = const [];

      while (pageIndex < totalPages && pageIndex < 24) {
        final url =
            'https://pcweb.api.mgtv.com/variety/showlist?allowedRC=1&collection_id=$collectionId&month=$month&page=1&_support=10000000';
        final data = await ctx.getJson(url, headers: headers);
        final inner = data is Map ? data['data'] : null;
        if (inner is! Map || inner['list'] is! List) break;
        for (final ep in inner['list'] as List) {
          if (ep is Map &&
              (ep['src_clip_id'] == null ||
                  ep['src_clip_id'].toString() == collectionId)) {
            all.add(Map<String, dynamic>.from(ep));
          }
        }
        if (pageIndex == 0 && inner['tab_m'] is List) {
          months = (inner['tab_m'] as List)
              .whereType<Map>()
              .map((m) => (m['m'] ?? '').toString())
              .toList();
          totalPages = months.isNotEmpty ? months.length : 1;
        }
        pageIndex++;
        if (pageIndex < months.length) {
          month = months[pageIndex];
        }
      }

      return all.where((ep) {
        if (ep['isnew']?.toString() == '2') return false;
        final title = '${ep['t2'] ?? ''} ${ep['t1'] ?? ''}'.trim();
        if (_blacklistRe.hasMatch(title)) return false;
        return true;
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final raw = await _rawSearch(keyword, ctx);
    final matched = raw
        .where(
          (item) => DanmakuSourceHelpers.titleMatches(
            item['title']?.toString(),
            keyword,
            targetSeason: targetSeason,
          ),
        )
        .toList();

    final entries = await DanmakuSourceHelpers.runBatched(
      matched.take(8).toList(),
      (item) async {
        final mediaId = item['mediaId'].toString();
        final type = item['type'].toString();
        final eps = await fetchCollectionEpisodes(
          mediaId,
          ctx,
          isMovie: type == '电影',
        );
        if (eps.isEmpty) return null;

        final links = <BuiltInEpisodeLink>[];
        for (var i = 0; i < eps.length; i++) {
          final ep = eps[i];
          final vid = (ep['video_id'] ?? '').toString().trim();
          if (vid.isEmpty) continue;
          final title = type == '电影'
              ? (ep['t3'] ?? ep['t1'] ?? '正片').toString().trim()
              : '${ep['t2'] ?? ''} ${ep['t1'] ?? ''}'.trim();
          links.add(
            DanmakuSourceHelpers.makeEpisodeLink(
              sourceKey: key,
              animeKey: mediaId,
              index: i,
              title: '【imgo】 ${title.isEmpty ? '第${i + 1}集' : title}',
              url: 'https://www.mgtv.com/b/$mediaId/$vid.html',
              platform: 'imgo',
              sort: '${i + 1}',
            ),
          );
        }
        if (links.isEmpty) return null;

        final year = (item['year'] ?? '').toString();
        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: DanmakuCodec.stableNumericId('imgo:$mediaId'),
            bangumiId: mediaId,
            animeTitle:
                '${item['title']}(${year.isEmpty ? 'N/A' : year})【$type】from imgo',
            type: type,
            typeDescription: type,
            imageUrl: (item['imageUrl'] ?? '').toString(),
            startDate: DanmakuCodec.generateValidStartDate(year),
            episodeCount: links.length,
            source: key,
          ),
          episodes: links,
        );
      },
      maxConcurrent: 4,
    );

    return DanmakuSourceHelpers.sortByYearDescending(
      entries.whereType<BuiltInAnimeEntry>().toList(),
    );
  }

  @override
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final eps = await fetchCollectionEpisodes(bangumiId, ctx);
    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < eps.length; i++) {
      final ep = eps[i];
      final vid = (ep['video_id'] ?? '').toString().trim();
      if (vid.isEmpty) continue;
      final title = '${ep['t2'] ?? ''} ${ep['t1'] ?? ''}'.trim();
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: bangumiId,
          index: i,
          title: '【imgo】 ${title.isEmpty ? '第${i + 1}集' : title}',
          url: 'https://www.mgtv.com/b/$bangumiId/$vid.html',
          platform: 'imgo',
          sort: '${i + 1}',
        ),
      );
    }
    return links;
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final uri = Uri.tryParse(episodeUrlOrId.trim());
    if (uri == null || uri.pathSegments.length < 2) return const [];
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.length < 2) return const [];
    final cid = segs[segs.length - 2];
    final vid = segs[segs.length - 1].split('.').first;
    if (cid.isEmpty || vid.isEmpty) return const [];

    const headers = {'User-Agent': BuiltInDanmakuContext.macChromeUa};

    double durationSec = 0;
    try {
      final vInfo = await ctx.getJson(
        'https://pcweb.api.mgtv.com/video/info?cid=$cid&vid=$vid',
        headers: headers,
      );
      final rawTime =
          ((vInfo is Map ? vInfo['data'] : null) as Map?)?['info']?['time'];
      durationSec = DanmakuCodec.parseTimeToSeconds(rawTime);
    } catch (_) {}
    if (durationSec <= 0) return const [];

    final segUrls = <String>[];
    try {
      final ctl = await ctx.getJson(
        'https://galaxy.bz.mgtv.com/getctlbarrage?version=8.1.39&abroad=0&uuid=&os=10.15.7&platform=0&mac=&vid=$vid&pid=&cid=$cid&ticket=',
        headers: headers,
      );
      final ctlData = ctl is Map ? ctl['data'] : null;
      if (ctlData is Map &&
          (ctlData['cdn_list'] ?? '').toString().isNotEmpty &&
          (ctlData['cdn_version'] ?? '').toString().isNotEmpty) {
        final cdnHost = ctlData['cdn_list'].toString().split(',').first.trim();
        final cdnVer = ctlData['cdn_version'].toString().trim();
        final totalSegs = (durationSec / 60.0).ceil();
        for (var i = 0; i < totalSegs; i++) {
          segUrls.add('https://$cdnHost/$cdnVer/$i.json');
        }
      }
    } catch (_) {}

    if (segUrls.isEmpty) {
      for (var t = 0; t < durationSec; t += 60) {
        segUrls.add(
          'https://galaxy.bz.mgtv.com/rdbarrage?vid=$vid&cid=$cid&time=${t * 1000}',
        );
      }
    }

    final batches = await DanmakuSourceHelpers.runBatched(
      segUrls,
      (url) async {
        final data = await ctx.getJson(url, headers: headers);
        final items = (data is Map ? (data['data'] as Map?) : null)?['items'];
        if (items is List) {
          return items
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        return const <Map<String, dynamic>>[];
      },
      maxConcurrent: 20,
      isCancelled: () => ctx.cancelled,
    );

    final out = <DanmakuComment>[];
    for (final batch in batches) {
      for (final item in batch) {
        final text = (item['content'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        final timeSec =
            (double.tryParse((item['time'] ?? '0').toString()) ?? 0.0) / 1000.0;
        var mode = 1;
        final pos = item['v2_position'];
        if (pos == 1) {
          mode = 5;
        } else if (pos == 2) {
          mode = 4;
        }
        final color = _transformV2Color(item['v2_color']);
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: timeSec,
            text: text,
            mode: mode,
            colorRgb: color,
            sourceTag: 'imgo',
          ),
        );
      }
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(out);
  }
}
