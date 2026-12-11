import 'dart:convert';
import 'dart:math' as math;

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

/// Native Dart implementation of Youku (`v.youku.com`) danmaku search,
/// `openapi.youku.com` episodes, and `acs.youku.com` mtop-signed barrage fetch.
class YoukuDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'youku';

  @override
  String get displayName => '优酷';

  static final RegExp _vidQueryRe = RegExp(r'vid=([^&]+)');
  static final RegExp _yearRe = RegExp(r'[12][890]\d{2}');
  static final RegExp _htmlTagRe = RegExp(r'<[^>]+>');
  static final RegExp _bracketTagRe = RegExp(r'【.+?】');
  static final RegExp _datePrefixRe = RegExp(
    r'^(?:\d{2,4}-\d{2}-\d{2}|\d{2}-\d{2})\s*(?=(?:第\d+期))|^(?:\d{2,4}-\d{2}-\d{2}|\d{2}-\d{2})\s*:\s*',
  );
  static final RegExp _periodRe = RegExp(r'第\d+期');
  static final RegExp _leadingEpRe = RegExp(r'^第\d+集');
  static final RegExp _h5TkRe = RegExp(r'_m_h5_tk=([^;]+)');
  static final RegExp _h5TkEncRe = RegExp(r'_m_h5_tk_enc=([^;]+)');

  String? _cachedFallbackCna;

  String _getFallbackCna() {
    if (_cachedFallbackCna != null) return _cachedFallbackCna!;
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final rng = math.Random.secure();
    _cachedFallbackCna =
        List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join();
    return _cachedFallbackCna!;
  }

  static String? _extractVideoId(String url) {
    var normalized = url.trim();
    if (normalized.contains('youku.com/video?vid')) {
      final vm = _vidQueryRe.firstMatch(normalized);
      if (vm != null) {
        normalized = 'https://v.youku.com/v_show/id_${vm.group(1)}.html';
      }
    }
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.pathSegments.isEmpty) return null;
    final last = uri.pathSegments.last.split('.').first;
    if (last.startsWith('id_') && last.length > 3) return last.substring(3);
    return last.isNotEmpty ? last : null;
  }

  Future<List<Map<String, dynamic>>> _rawSearch(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    const ua =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.124 Safari/537.36';
    final url =
        'https://search.youku.com/api/search?keyword=${Uri.encodeQueryComponent(keyword)}&userAgent=${Uri.encodeQueryComponent(ua)}&site=1&categories=0&ftype=0&ob=0&pg=1';
    try {
      final data = await ctx.getJson(
        url,
        headers: const {'Referer': 'https://www.youku.com/', 'User-Agent': ua},
      );
      if (data is! Map || data['pageComponentList'] is! List) return const [];
      const skipKeywords = ['中配版', '抢先看', '非正片', '解读', '揭秘', '赏析', '《'];
      final results = <Map<String, dynamic>>[];
      for (final comp in data['pageComponentList'] as List) {
        if (comp is! Map || comp['commonData'] is! Map) continue;
        final cd = comp['commonData'] as Map;
        if (cd['isYouku'] != 1 && cd['hasYouku'] != 1) continue;
        final titleDto = cd['titleDTO'];
        if (titleDto is! Map) continue;
        final rawTitle = (titleDto['displayName'] ?? '').toString();
        if (rawTitle.isEmpty ||
            skipKeywords.any((kw) => rawTitle.contains(kw))) {
          continue;
        }
        final showId = (cd['showId'] ?? '').toString().trim();
        if (showId.isEmpty) continue;

        final feature = (cd['feature'] ?? '').toString();
        final yearMatch = _yearRe.firstMatch(feature);
        final cats = (cd['cats'] ?? '').toString();
        var mediaType = '电视剧';
        final combined = '${cats.toLowerCase()} ${feature.toLowerCase()}';
        if (combined.contains('动漫') || combined.contains('anime')) {
          mediaType = '动漫';
        } else if (combined.contains('电影') || combined.contains('movie')) {
          mediaType = '电影';
        } else if (combined.contains('综艺') || combined.contains('variety')) {
          mediaType = '综艺';
        }

        final cleanTitle = rawTitle
            .replaceAll(_htmlTagRe, '')
            .replaceAll(_bracketTagRe, '')
            .replaceAll(':', '：')
            .trim();
        results.add({
          'mediaId': showId,
          'title': cleanTitle,
          'type': mediaType,
          'year': yearMatch?.group(0) ?? '',
          'imageUrl': ((cd['posterDTO'] as Map?)?['vThumbUrl'] ?? '').toString(),
        });
      }
      return results;
    } catch (_) {
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> fetchShowEpisodes(
    String showId,
    BuiltInDanmakuContext ctx,
  ) async {
    Future<Map<String, dynamic>?> fetchPage(int page) async {
      final url =
          'https://openapi.youku.com/v2/shows/videos.json?client_id=53e6cc67237fc59a&package=com.huawei.hwvplayer.youku&ext=show&show_id=$showId&page=$page&count=100';
      try {
        final data = await ctx.getJson(url);
        return data is Map ? Map<String, dynamic>.from(data) : null;
      } catch (_) {
        return null;
      }
    }

    final first = await fetchPage(1);
    if (first == null || first['videos'] is! List) return const [];
    final all = (first['videos'] as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final total = int.tryParse((first['total'] ?? '0').toString()) ?? all.length;
    if (total > 100) {
      final totalPages = ((total + 99) ~/ 100).clamp(1, 10);
      final pages = await DanmakuSourceHelpers.runBatched(
        List<int>.generate(totalPages - 1, (i) => i + 2),
        fetchPage,
        maxConcurrent: 4,
      );
      for (final p in pages) {
        if (p != null && p['videos'] is List) {
          all.addAll(
            (p['videos'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e)),
          );
        }
      }
    }
    return all;
  }

  Future<BuiltInAnimeEntry?> buildEntryFromShowId({
    required String showId,
    required String title,
    required String type,
    required String year,
    String imageUrl = '',
    required BuiltInDanmakuContext ctx,
  }) async {
    final eps = await fetchShowEpisodes(showId, ctx);
    if (eps.isEmpty) return null;

    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < eps.length; i++) {
      final ep = eps[i];
      final vid = (ep['id'] ?? '').toString().trim();
      if (vid.isEmpty) continue;
      final fullUrl = (ep['link'] ?? '').toString().trim().isNotEmpty
          ? ep['link'].toString().trim()
          : 'https://v.youku.com/v_show/id_$vid.html';
      final seq = int.tryParse((ep['seq'] ?? '').toString());
      final epNum = (seq != null && seq > 0) ? seq : (i + 1);
      var cleanName = (ep['displayName'] ?? ep['title'] ?? '').toString().trim();
      cleanName = cleanName.replaceFirst(_datePrefixRe, '').trim();
      String epTitle;
      if (type == '电影') {
        epTitle = cleanName.isNotEmpty ? cleanName : '正片';
      } else if (type == '综艺') {
        epTitle = _periodRe.hasMatch(cleanName)
            ? cleanName
            : '第$epNum期 $cleanName'.trim();
      } else {
        epTitle = _leadingEpRe.hasMatch(cleanName)
            ? cleanName
            : '第$epNum集 $cleanName'.trim();
      }
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: showId,
          index: i,
          title: '【youku】 $epTitle',
          url: fullUrl,
          platform: 'youku',
          sort: '$epNum',
        ),
      );
    }
    if (links.isEmpty) return null;

    final animeId = DanmakuCodec.stableNumericId('youku:$showId');
    return BuiltInAnimeEntry(
      anime: DanmakuAnime(
        animeId: animeId,
        bangumiId: showId,
        animeTitle: '$title(${year.isEmpty ? 'N/A' : year})【$type】from youku',
        type: type,
        typeDescription: type,
        imageUrl: imageUrl,
        startDate: DanmakuCodec.generateValidStartDate(year),
        episodeCount: links.length,
        source: key,
      ),
      episodes: links,
    );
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
      (item) => buildEntryFromShowId(
        showId: item['mediaId'].toString(),
        title: item['title'].toString(),
        type: item['type'].toString(),
        year: item['year'].toString(),
        imageUrl: (item['imageUrl'] ?? '').toString(),
        ctx: ctx,
      ),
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
    final entry = await buildEntryFromShowId(
      showId: bangumiId,
      title: bangumiId,
      type: '剧集',
      year: '',
      ctx: ctx,
    );
    return entry?.episodes ?? const [];
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final videoId = _extractVideoId(episodeUrlOrId);
    if (videoId == null || videoId.isEmpty) return const [];

    const ua =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/79.0.3945.88 Safari/537.36';

    // 1. Video duration
    double duration = 0;
    try {
      final info = await ctx.getJson(
        'https://openapi.youku.com/v2/videos/show.json?client_id=53e6cc67237fc59a&video_id=$videoId&package=com.huawei.hwvplayer.youku&ext=show',
        headers: const {'User-Agent': ua},
      );
      if (info is Map) {
        duration = double.tryParse((info['duration'] ?? '0').toString()) ?? 0;
      }
    } catch (_) {}
    if (duration <= 0) return const [];

    // 2. cna (mmstat or local fallback)
    var cna = _getFallbackCna();
    try {
      final cnaResp = await ctx.getRaw(
        'https://log.mmstat.com/eg.js',
        headers: const {'User-Agent': ua},
        timeout: const Duration(seconds: 4),
        followRedirects: false,
      );
      final etag = cnaResp.headers.value('etag');
      if (etag != null && etag.trim().isNotEmpty) {
        cna = etag.replaceAll('"', '').trim();
      }
    } catch (_) {}

    // 3. mtop token cookies (_m_h5_tk & _m_h5_tk_enc)
    String? h5Tk;
    String? h5TkEnc;
    try {
      final tkResp = await ctx.getRaw(
        'https://acs.youku.com/h5/mtop.com.youku.aplatform.weakget/1.0/?jsv=2.5.1&appKey=24679788',
        headers: const {'User-Agent': ua},
        followRedirects: false,
      );
      final cookies = tkResp.headers['set-cookie']?.join('; ') ?? '';
      h5Tk = _h5TkRe.firstMatch(cookies)?.group(1);
      h5TkEnc = _h5TkEncRe.firstMatch(cookies)?.group(1);
    } catch (_) {}
    if (h5Tk == null || h5TkEnc == null || h5Tk.length < 32) return const [];

    final tkPrefix = h5Tk.substring(0, 32);
    final cookieHeader = '_m_h5_tk=$h5Tk;_m_h5_tk_enc=$h5TkEnc;';
    final maxMat = (duration ~/ 60) + 1;
    final mats = List<int>.generate(maxMat, (i) => i);

    final batches = await DanmakuSourceHelpers.runBatched(
      mats,
      (mat) async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final msg = <String, dynamic>{
          'ctime': now,
          'ctype': 10004,
          'cver': 'v1.0',
          'guid': cna,
          'mat': mat,
          'mcount': 1,
          'pid': 0,
          'sver': '3.1.0',
          'type': 1,
          'vid': videoId,
        };
        final msgB64 = base64Encode(utf8.encode(jsonEncode(msg)));
        msg['msg'] = msgB64;
        msg['sign'] = DanmakuCodec.md5Hex(
          '${msgB64}MkmC9SoIw6xCkSKHhJ7b5D2r51kBiREr',
        );
        final dataStr = jsonEncode(msg);
        final t = DateTime.now().millisecondsSinceEpoch;
        final mtopSign = DanmakuCodec.md5Hex('$tkPrefix&$t&24679788&$dataStr');
        final qs = DanmakuCodec.buildQueryString({
          'jsv': '2.5.6',
          'appKey': '24679788',
          't': '$t',
          'sign': mtopSign,
          'api': 'mopen.youku.danmu.list',
          'v': '1.0',
          'type': 'originaljson',
          'dataType': 'jsonp',
          'timeout': '20000',
          'jsonpIncPrefix': 'utility',
        });
        final resp = await ctx.postForm(
          'https://acs.youku.com/h5/mopen.youku.danmu.list/1.0/?$qs',
          DanmakuCodec.buildQueryString({'data': dataStr}),
          headers: {
            'Cookie': cookieHeader,
            'Referer': 'https://v.youku.com',
            'User-Agent': ua,
          },
        );
        if (resp is Map && resp['data'] is Map) {
          final rawRes = (resp['data'] as Map)['result'];
          if (rawRes is String && rawRes.isNotEmpty) {
            final parsed = jsonDecode(rawRes);
            if (parsed is Map &&
                parsed['code']?.toString() != '-1' &&
                parsed['data'] is Map &&
                (parsed['data'] as Map)['result'] is List) {
              return ((parsed['data'] as Map)['result'] as List)
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList();
            }
          }
        }
        return const <Map<String, dynamic>>[];
      },
      maxConcurrent: 8,
      isCancelled: () => ctx.cancelled,
    );

    final out = <DanmakuComment>[];
    for (final batch in batches) {
      for (final item in batch) {
        final content = (item['content'] ?? '').toString().trim();
        if (content.isEmpty) continue;
        final playAt =
            (double.tryParse((item['playat'] ?? '0').toString()) ?? 0.0) /
                1000.0;
        var color = 0xFFFFFF;
        var mode = 1;
        final propStr = (item['propertis'] ?? '').toString();
        if (propStr.isNotEmpty) {
          try {
            final prop = jsonDecode(propStr);
            if (prop is Map) {
              if (prop['color'] != null) {
                color = int.tryParse(prop['color'].toString()) ?? 0xFFFFFF;
              }
              if (prop['pos'] == 1) {
                mode = 5;
              } else if (prop['pos'] == 2) {
                mode = 4;
              }
            }
          } catch (_) {}
        }
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: playAt,
            text: content,
            mode: mode,
            colorRgb: color,
            sourceTag: 'youku',
          ),
        );
      }
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(out);
  }
}
