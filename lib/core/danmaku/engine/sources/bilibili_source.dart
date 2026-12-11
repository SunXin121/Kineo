import 'dart:isolate';
import 'dart:typed_data';

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

/// Native Dart implementation of Bilibili (`bilibili.com` / `b23.tv`) danmaku
/// search (WBI signed), PGC/UGC episode extraction, and `dm/web/seg.so`
/// Protobuf barrage parsing.
class BilibiliDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'bilibili';

  @override
  String get displayName => '哔哩哔哩';

  static const int _isolateSegBytesThreshold = 16384; // 16 KB

  static final RegExp _htmlTagRe = RegExp(r'<[^>]+>');
  static final RegExp _ssPrefixRe = RegExp(r'^ss', caseSensitive: false);
  static final RegExp _digitsOnlyRe = RegExp(r'^\d+$');
  static final RegExp _bvRe = RegExp(r'/video/(BV[0-9A-Za-z]+)');
  static final RegExp _avRe =
      RegExp(r'/video/av(\d+)', caseSensitive: false);
  static final RegExp _epRe = RegExp(r'/ep(\d+)');
  static final RegExp _ssPathRe = RegExp(r'/ss(\d+)');

  static const List<int> _wbiMixinTable = [
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49,
    33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40,
    61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11,
    36, 20, 34, 44, 52,
  ];

  String? _wbiMixinKey;
  int _wbiFetchedAtSec = 0;

  Map<String, String> _biliHeaders(BuiltInDanmakuContext ctx) => {
        'User-Agent': BuiltInDanmakuContext.chromeUa,
        'Referer': 'https://www.bilibili.com/',
        if (ctx.settings.bilibiliCookie.trim().isNotEmpty)
          'Cookie': ctx.settings.bilibiliCookie.trim(),
      };

  Future<String> _getWbiMixinKey(BuiltInDanmakuContext ctx) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (_wbiMixinKey != null && now - _wbiFetchedAtSec < 3600) {
      return _wbiMixinKey!;
    }
    try {
      final data = await ctx.getJson(
        'https://api.bilibili.com/x/web-interface/nav',
        headers: _biliHeaders(ctx),
      );
      if (data is Map && data['data'] is Map) {
        final wbiImg = (data['data'] as Map)['wbi_img'];
        if (wbiImg is Map) {
          final imgKey = (wbiImg['img_url'] ?? '')
              .toString()
              .split('/')
              .last
              .split('.')
              .first;
          final subKey = (wbiImg['sub_url'] ?? '')
              .toString()
              .split('/')
              .last
              .split('.')
              .first;
          final raw = imgKey + subKey;
          if (raw.length >= 64) {
            final buf = StringBuffer();
            for (final idx in _wbiMixinTable) {
              buf.write(raw[idx]);
            }
            _wbiMixinKey = buf.toString().substring(0, 32);
            _wbiFetchedAtSec = now;
            return _wbiMixinKey!;
          }
        }
      }
    } catch (_) {}
    return 'dba4a5925b345b4598b7452c75070bca';
  }

  Map<String, String> _signWbi(Map<String, String> params, String mixinKey) {
    final signed = Map<String, String>.from(params);
    signed['wts'] = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final keys = signed.keys.toList()..sort();
    final qs = keys
        .map(
          (k) =>
              '${Uri.encodeQueryComponent(k)}=${Uri.encodeQueryComponent(signed[k] ?? '')}',
        )
        .join('&');
    signed['w_rid'] = DanmakuCodec.md5Hex('$qs$mixinKey');
    return signed;
  }

  String _extractMediaType(String? raw) {
    final s = (raw ?? '').toLowerCase();
    if (s.contains('电影') || s.contains('movie')) return '电影';
    if (s.contains('番剧') ||
        s.contains('国创') ||
        s.contains('动漫') ||
        s.contains('anime')) {
      return '动漫';
    }
    if (s.contains('纪录片') || s.contains('documentary')) return '纪录片';
    if (s.contains('综艺') || s.contains('variety')) return '综艺';
    return '电视剧';
  }

  Future<List<Map<String, dynamic>>> _searchByType(
    String keyword,
    String searchType,
    String mixinKey,
    BuiltInDanmakuContext ctx,
  ) async {
    final signed = _signWbi(
      {'keyword': keyword, 'search_type': searchType},
      mixinKey,
    );
    final url =
        'https://api.bilibili.com/x/web-interface/wbi/search/type?${DanmakuCodec.buildQueryString(signed)}';
    try {
      final data = await ctx.getJson(url, headers: _biliHeaders(ctx));
      if (data is! Map || data['code'] != 0) return const [];
      final list = (data['data'] as Map?)?['result'];
      if (list is! List) return const [];

      final out = <Map<String, dynamic>>[];
      for (final item in list) {
        if (item is! Map) continue;
        final seasonId = item['season_id'];
        final bvid = item['bvid'];
        final mediaId = seasonId != null
            ? 'ss$seasonId'
            : (bvid != null ? 'bv$bvid' : '');
        if (mediaId.isEmpty) continue;
        final title = DanmakuCodec.decodeHtmlEntities(
          (item['title'] ?? '').toString().replaceAll(_htmlTagRe, ''),
        ).replaceAll(':', '：').trim();
        final orgTitle = DanmakuCodec.decodeHtmlEntities(
          (item['org_title'] ?? '').toString().replaceAll(_htmlTagRe, ''),
        ).trim();
        String year = '';
        final pub = item['pubtime'] ?? item['pubdate'];
        if (pub is num && pub > 0) {
          year = DateTime.fromMillisecondsSinceEpoch(pub.toInt() * 1000)
              .year
              .toString();
        } else if (pub is String && pub.length >= 4) {
          year = pub.substring(0, 4);
        }
        out.add({
          'mediaId': mediaId,
          'title': title,
          'aliases': orgTitle.isNotEmpty && orgTitle != title
              ? [orgTitle]
              : const <String>[],
          'type': _extractMediaType(item['season_type_name']?.toString()),
          'year': year,
          'imageUrl': (item['cover'] ?? '').toString(),
          'eps': item['eps'],
        });
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> fetchPgcEpisodes(
    String seasonId,
    BuiltInDanmakuContext ctx,
  ) async {
    final cleanId = seasonId.replaceFirst(_ssPrefixRe, '');
    final apis = [
      'https://api.bilibili.com/pgc/view/web/season?season_id=$cleanId',
      'https://api.bilibili.com/pgc/web/season/section?season_id=$cleanId',
    ];
    for (final url in apis) {
      try {
        final data = await ctx.getJson(url, headers: _biliHeaders(ctx));
        if (data is! Map || data['code'] != 0) continue;
        final result = data['result'];
        if (result is Map) {
          if (result['episodes'] is List && (result['episodes'] as List).isNotEmpty) {
            return (result['episodes'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }
          if (result['main_section'] is Map &&
              (result['main_section'] as Map)['episodes'] is List) {
            return ((result['main_section'] as Map)['episodes'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }
        }
      } catch (_) {}
    }
    return const [];
  }

  Future<BuiltInAnimeEntry?> buildEntryFromSeasonId({
    required String seasonId,
    required String title,
    required String type,
    required String year,
    String imageUrl = '',
    List<String> aliases = const [],
    dynamic inlineEps,
    required BuiltInDanmakuContext ctx,
  }) async {
    var eps = await fetchPgcEpisodes(seasonId, ctx);
    if (eps.isEmpty && inlineEps is List) {
      eps = inlineEps
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    if (eps.isEmpty) return null;

    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < eps.length; i++) {
      final ep = eps[i];
      // Skip trailers/previews when badge indicates 预告
      final badge = (ep['badge'] ?? '').toString();
      if (badge.contains('预告')) continue;
      final epId = (ep['id'] ?? ep['ep_id'] ?? '').toString().trim();
      var url = (ep['link'] ?? ep['url'] ?? '').toString().trim();
      if (url.isEmpty && epId.isNotEmpty) {
        url = 'https://www.bilibili.com/bangumi/play/ep$epId';
      }
      if (url.isEmpty) continue;
      final epTitle =
          '${ep['title'] ?? ''} ${ep['long_title'] ?? ''}'.trim();
      final label = epTitle.isEmpty
          ? '第${i + 1}话'
          : (_digitsOnlyRe.hasMatch(epTitle) ? '第$epTitle话' : epTitle);
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: seasonId,
          index: i,
          title: '【bilibili1】 $label',
          url: url,
          platform: 'bilibili1',
          sort: '${i + 1}',
        ),
      );
    }
    if (links.isEmpty) return null;

    return BuiltInAnimeEntry(
      anime: DanmakuAnime(
        animeId: DanmakuCodec.stableNumericId('bilibili:$seasonId'),
        bangumiId: seasonId,
        animeTitle:
            '$title(${year.isEmpty ? 'N/A' : year})【$type】from bilibili',
        type: type,
        typeDescription: type,
        imageUrl: imageUrl,
        startDate: DanmakuCodec.generateValidStartDate(year),
        episodeCount: links.length,
        source: key,
      ),
      episodes: links,
      aliases: aliases,
    );
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final mixinKey = await _getWbiMixinKey(ctx);
    final lists = await Future.wait([
      _searchByType(keyword, 'media_bangumi', mixinKey, ctx),
      _searchByType(keyword, 'media_ft', mixinKey, ctx),
    ]);
    final combined = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final list in lists) {
      for (final item in list) {
        final id = item['mediaId'].toString();
        if (seen.add(id)) combined.add(item);
      }
    }

    final matched = combined.where((item) {
      if (DanmakuSourceHelpers.titleMatches(
        item['title']?.toString(),
        keyword,
        targetSeason: targetSeason,
      )) {
        return true;
      }
      final aliases = item['aliases'] as List<String>? ?? const [];
      return aliases.any(
        (a) => DanmakuSourceHelpers.titleMatches(
          a,
          keyword,
          targetSeason: targetSeason,
        ),
      );
    }).toList();

    final entries = await DanmakuSourceHelpers.runBatched(
      matched.take(8).toList(),
      (item) => buildEntryFromSeasonId(
        seasonId: item['mediaId'].toString(),
        title: item['title'].toString(),
        type: item['type'].toString(),
        year: item['year'].toString(),
        imageUrl: (item['imageUrl'] ?? '').toString(),
        aliases: (item['aliases'] as List<String>?) ?? const [],
        inlineEps: item['eps'],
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
    final entry = await buildEntryFromSeasonId(
      seasonId: bangumiId,
      title: bangumiId,
      type: '动漫',
      year: '',
      ctx: ctx,
    );
    return entry?.episodes ?? const [];
  }

  Future<String> _resolveB23(String url, BuiltInDanmakuContext ctx) async {
    if (!url.contains('b23.tv')) return url;
    try {
      final resp = await ctx.getRaw(
        url,
        followRedirects: false,
        validateStatus: (s) => s != null && s >= 200 && s < 400,
      );
      final loc = resp.headers.value('location');
      if (loc != null && loc.isNotEmpty) {
        return Uri.parse(url).resolve(loc).toString();
      }
    } catch (_) {}
    return url;
  }

  Future<({int cid, int? aid, double duration})?> _extractVideoInfo(
    String rawUrl,
    BuiltInDanmakuContext ctx,
  ) async {
    final url = await _resolveB23(rawUrl, ctx);
    final headers = _biliHeaders(ctx);

    // 1. Regular UGC video (BV / av)
    final bvMatch = _bvRe.firstMatch(url);
    final avMatch = _avRe.firstMatch(url);
    if (bvMatch != null || avMatch != null) {
      final param = bvMatch != null
          ? 'bvid=${bvMatch.group(1)}'
          : 'aid=${avMatch!.group(1)}';
      final pIdx =
          (int.tryParse(Uri.tryParse(url)?.queryParameters['p'] ?? '1') ?? 1) -
              1;
      try {
        final data = await ctx.getJson(
          'https://api.bilibili.com/x/web-interface/view?$param',
          headers: headers,
        );
        if (data is Map && data['code'] == 0 && data['data'] is Map) {
          final d = data['data'] as Map;
          final aid = int.tryParse((d['aid'] ?? '').toString());
          if (d['pages'] is List && (d['pages'] as List).isNotEmpty) {
            final pages = d['pages'] as List;
            final page = pages[pIdx.clamp(0, pages.length - 1)];
            if (page is Map) {
              final cid = int.tryParse((page['cid'] ?? '').toString()) ?? 0;
              final dur =
                  double.tryParse((page['duration'] ?? '0').toString()) ?? 0;
              if (cid > 0) return (cid: cid, aid: aid, duration: dur);
            }
          }
          final cid = int.tryParse((d['cid'] ?? '').toString()) ?? 0;
          final dur = double.tryParse((d['duration'] ?? '0').toString()) ?? 0;
          if (cid > 0) return (cid: cid, aid: aid, duration: dur);
        }
      } catch (_) {}
      return null;
    }

    // 2. Bangumi / PGC episode (ep / ss)
    final epMatch = _epRe.firstMatch(url);
    final ssMatch = _ssPathRe.firstMatch(url);
    if (epMatch != null || ssMatch != null) {
      final query = epMatch != null
          ? 'ep_id=${epMatch.group(1)}'
          : 'season_id=${ssMatch!.group(1)}';
      try {
        final data = await ctx.getJson(
          'https://api.bilibili.com/pgc/view/web/season?$query',
          headers: headers,
        );
        if (data is Map && data['code'] == 0 && data['result'] is Map) {
          final eps = (data['result'] as Map)['episodes'];
          if (eps is List && eps.isNotEmpty) {
            Map? target;
            if (epMatch != null) {
              final targetId = epMatch.group(1)!;
              for (final e in eps) {
                if (e is Map &&
                    (e['id']?.toString() == targetId ||
                        e['ep_id']?.toString() == targetId)) {
                  target = e;
                  break;
                }
              }
            }
            target ??= eps.first is Map ? eps.first as Map : null;
            if (target != null) {
              final cid = int.tryParse((target['cid'] ?? '').toString()) ?? 0;
              final aid = int.tryParse((target['aid'] ?? '').toString());
              final rawDur =
                  double.tryParse((target['duration'] ?? '0').toString()) ?? 0;
              final dur = rawDur > 10000 ? rawDur / 1000.0 : rawDur;
              if (cid > 0) return (cid: cid, aid: aid, duration: dur);
            }
          }
        }
      } catch (_) {}
    }
    return null;
  }

  static List<DanmakuComment> _decodeBilibiliSegmentsBatch(
    List<Uint8List> rawSegments,
  ) {
    final out = <DanmakuComment>[];
    for (var s = 0; s < rawSegments.length; s++) {
      final segElems = DanmakuCodec.parseBilibiliDmSeg(rawSegments[s]);
      for (var i = 0; i < segElems.length; i++) {
        final e = segElems[i];
        final text = (e['content'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        final progressMs = (e['progress'] is num)
            ? (e['progress'] as num).toDouble()
            : 0.0;
        final mode = (e['mode'] is num) ? (e['mode'] as num).toInt() : 1;
        final color =
            (e['color'] is num) ? (e['color'] as num).toInt() : 0xFFFFFF;
        final id = (e['id'] is num) ? (e['id'] as num).toInt() : 0;
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: progressMs / 1000.0,
            text: text,
            mode: mode,
            colorRgb: color,
            sourceTag: 'bilibili1',
            cid: id,
          ),
        );
      }
    }
    return DanmakuSourceHelpers.dedupAndSort(out);
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final info = await _extractVideoInfo(episodeUrlOrId, ctx);
    if (info == null || ctx.cancelled) return const [];

    final maxSegs =
        info.duration > 0 ? (info.duration / 360.0).ceil().clamp(1, 60) : 20;
    final headers = _biliHeaders(ctx);
    final rawSegments = <Uint8List>[];
    var totalBytes = 0;

    const batchSize = 6;
    for (var start = 1; start <= maxSegs && !ctx.cancelled; start += batchSize) {
      final end = (start + batchSize - 1).clamp(1, maxSegs);
      final segIndices = List<int>.generate(end - start + 1, (i) => start + i);
      var hitEnd = false;
      final results = await Future.wait(
        segIndices.map((idx) async {
          final segUrl = info.aid != null
              ? 'https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=${info.cid}&pid=${info.aid}&segment_index=$idx'
              : 'https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=${info.cid}&segment_index=$idx';
          try {
            final bytes = await ctx.getBytes(segUrl, headers: headers);
            return bytes.isEmpty ? null : bytes;
          } catch (_) {
            return null;
          }
        }),
      );
      for (final segBytes in results) {
        if (segBytes == null) {
          hitEnd = true;
          continue;
        }
        rawSegments.add(segBytes);
        totalBytes += segBytes.length;
      }
      if (hitEnd && info.duration <= 0) break;
    }

    if (rawSegments.isEmpty || ctx.cancelled) return const [];
    if (totalBytes >= _isolateSegBytesThreshold) {
      return Isolate.run(() => _decodeBilibiliSegmentsBatch(rawSegments));
    }
    return _decodeBilibiliSegmentsBatch(rawSegments);
  }
}
