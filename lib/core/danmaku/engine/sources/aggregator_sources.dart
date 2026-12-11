import 'dart:convert';
import 'dart:math' as math;

import '../../../models/site_config.dart';
import '../../danmaku_models.dart';
import '../../danmaku_service.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';
import 'bilibili_source.dart';
import 'domestic_other_sources.dart';
import 'iqiyi_source.dart';
import 'tencent_source.dart';
import 'youku_source.dart';

// =============================================================================
// 1. 360影视 Aggregator (`360`)
// =============================================================================

class Kan360DanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => '360';

  @override
  String get displayName => '360 影视';

  @override
  bool get isAggregator => true;

  static const Map<String, String> _headers = {
    'User-Agent': BuiltInDanmakuContext.macChromeUa,
  };

  Future<List<({String name, String url})>> _getEpisodesV2(
    int cat,
    String entId,
    String site,
    BuiltInDanmakuContext ctx,
  ) async {
    final sParam = jsonEncode([
      {'cat_id': '$cat', 'ent_id': entId, 'site': site},
    ]);
    final url =
        'https://api.so.360kan.com/episodesv2?v_ap=1&s=${Uri.encodeQueryComponent(sParam)}';
    try {
      final data = await ctx.getJson(url, headers: _headers);
      if (data is Map &&
          data['code'] == 0 &&
          data['data'] is List &&
          (data['data'] as List).isNotEmpty) {
        final first = (data['data'] as List).first;
        if (first is Map && first['seriesHTML'] is Map) {
          final sh = first['seriesHTML'] as Map;
          final playlinks = sh['seriesPlaylinks'] ?? sh['series_playlinks'];
          if (playlinks is List) {
            final out = <({String name, String url})>[];
            for (var i = 0; i < playlinks.length; i++) {
              final it = playlinks[i];
              final u = it is String
                  ? it
                  : (it is Map ? (it['url'] ?? '').toString() : '');
              if (u.isNotEmpty) out.add((name: '${i + 1}', url: u));
            }
            return out;
          }
        }
      }
    } catch (_) {}
    return const [];
  }

  Future<List<({String name, String url})>> _getEpisodesV1(
    int cat,
    String id,
    String site,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final countData = await ctx.getJson(
        'https://api.web.360kan.com/v1/detail?cat=$cat&id=$id&site=$site',
        headers: _headers,
      );
      final total = int.tryParse(
            (((countData is Map ? countData['data'] : null) as Map?)?[
                    'allupinfo']?[site] ??
                '0')
                .toString(),
          ) ??
          0;
      if (total <= 0) return const [];
      final out = <({String name, String url})>[];
      for (var start = 1; start <= total; start += 200) {
        final end = math.min(start + 199, total);
        final detail = await ctx.getJson(
          'https://api.web.360kan.com/v1/detail?cat=$cat&id=$id&start=$start&end=$end&site=$site',
          headers: _headers,
        );
        final list =
            ((detail is Map ? detail['data'] : null) as Map?)?['allepidetail']
                ?[site];
        if (list is! List || list.isEmpty) break;
        for (final it in list) {
          if (it is Map && (it['url'] ?? '').toString().isNotEmpty) {
            out.add((
              name: (it['playlink_num'] ?? '${out.length + 1}').toString(),
              url: it['url'].toString(),
            ));
          }
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<({String title, String url, String sort})>> _getZongyi(
    String entId,
    String site,
    String year,
    BuiltInDanmakuContext ctx,
  ) async {
    final out = <({String title, String url, String sort})>[];
    for (var j = 0; j <= 8; j++) {
      try {
        final data = await ctx.getJson(
          'https://api.so.360kan.com/episodeszongyi?entid=$entId&site=$site&y=$year&count=20&offset=${j * 20}',
          headers: _headers,
        );
        final list = (data is Map ? (data['data'] as Map?) : null)?['list'];
        if (list is! List || list.isEmpty) break;
        for (final ep in list) {
          if (ep is! Map) continue;
          final u = (ep['url'] ?? '').toString();
          if (u.isEmpty) continue;
          final name = (ep['name'] ?? '').toString();
          final period = (ep['period'] ?? '').toString();
          out.add((
            title: '【$site】 $name $period'.trim(),
            url: u,
            sort: (ep['sort'] ?? '').toString(),
          ));
        }
        if (list.length < 20) break;
      } catch (_) {
        break;
      }
    }
    return out;
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    try {
      final data = await ctx.getJson(
        'https://api.so.360kan.com/index?force_v=1&kw=${Uri.encodeQueryComponent(keyword)}&from=&pageno=1&v_ap=1&tab=all',
        headers: _headers,
      );
      final rows =
          ((data is Map ? data['data'] : null) as Map?)?['longData']?['rows'];
      if (rows is! List) return const [];

      final filtered = rows.whereType<Map>().where((anime) {
        return DanmakuSourceHelpers.titleMatches(
          anime['titleTxt']?.toString(),
          keyword,
          targetSeason: targetSeason,
        );
      }).toList();

      final entries = await DanmakuSourceHelpers.runBatched(
        filtered.take(10).toList(),
        (anime) async {
          final catName = (anime['cat_name'] ?? '').toString();
          final titleTxt = (anime['titleTxt'] ?? '').toString().trim();
          final year = (anime['year'] ?? '').toString().trim();
          final idStr = (anime['id'] ?? '').toString().trim();
          final enId = (anime['en_id'] ?? idStr).toString().trim();
          if (titleTxt.isEmpty || idStr.isEmpty) return null;

          final links = <BuiltInEpisodeLink>[];
          if (catName == '电影' && anime['playlinks'] is Map) {
            final playlinks = anime['playlinks'] as Map;
            for (final siteKey in playlinks.keys) {
              final sk = siteKey.toString();
              if (!BuiltInDanmakuContext.vodAllowedPlatforms.contains(sk)) {
                continue;
              }
              final u = (playlinks[siteKey] ?? '').toString();
              if (u.isEmpty) continue;
              links.add(
                DanmakuSourceHelpers.makeEpisodeLink(
                  sourceKey: key,
                  animeKey: idStr,
                  index: links.length,
                  title: '【$sk】 $titleTxt($year)',
                  url: u,
                  platform: sk,
                  sort: '1',
                ),
              );
            }
          } else if (catName == '电视剧' || catName == '动漫') {
            final cat = catName == '电视剧' ? 2 : 4;
            final seriesLinks = anime['seriesPlaylinks'];
            final seriesSite = (anime['seriesSite'] ?? '').toString();
            if (seriesLinks is List &&
                seriesLinks.isNotEmpty &&
                BuiltInDanmakuContext.vodAllowedPlatforms.contains(seriesSite)) {
              for (var i = 0; i < seriesLinks.length; i++) {
                final it = seriesLinks[i];
                var epUrl = '';
                if (it is Map) {
                  epUrl = (it['url'] ?? '').toString();
                } else if (it is String && anime['playlinks'] is Map) {
                  epUrl = ((anime['playlinks'] as Map)[seriesSite] ?? '')
                      .toString();
                }
                if (epUrl.isEmpty) continue;
                links.add(
                  DanmakuSourceHelpers.makeEpisodeLink(
                    sourceKey: key,
                    animeKey: idStr,
                    index: i,
                    title: '【$seriesSite】 第${i + 1}集',
                    url: epUrl,
                    platform: seriesSite,
                    sort: '${i + 1}',
                  ),
                );
              }
            } else if (anime['playlinks'] is Map) {
              for (final siteKey in (anime['playlinks'] as Map).keys) {
                final sk = siteKey.toString();
                if (!BuiltInDanmakuContext.vodAllowedPlatforms.contains(sk)) {
                  continue;
                }
                var eps = await _getEpisodesV2(cat, enId, sk, ctx);
                if (eps.isEmpty) {
                  eps = await _getEpisodesV1(cat, enId, sk, ctx);
                }
                for (final ep in eps) {
                  links.add(
                    DanmakuSourceHelpers.makeEpisodeLink(
                      sourceKey: key,
                      animeKey: idStr,
                      index: links.length,
                      title: '【$sk】 第${ep.name}集',
                      url: ep.url,
                      platform: sk,
                      sort: ep.name,
                    ),
                  );
                }
              }
            }
          } else if (catName == '综艺' && anime['playlinks_year'] is Map) {
            final py = anime['playlinks_year'] as Map;
            for (final siteKey in py.keys) {
              final sk = siteKey.toString();
              if (!BuiltInDanmakuContext.vodAllowedPlatforms.contains(sk)) {
                continue;
              }
              final years = py[siteKey];
              if (years is! List) continue;
              for (final y in years.take(2)) {
                final zLinks = await _getZongyi(idStr, sk, y.toString(), ctx);
                for (final zl in zLinks) {
                  links.add(
                    DanmakuSourceHelpers.makeEpisodeLink(
                      sourceKey: key,
                      animeKey: idStr,
                      index: links.length,
                      title: zl.title,
                      url: zl.url,
                      platform: sk,
                      sort: zl.sort,
                    ),
                  );
                }
              }
            }
          }

          if (links.isEmpty) return null;
          final numericId = int.tryParse(idStr) ??
              DanmakuCodec.stableNumericId('360:$idStr');
          return BuiltInAnimeEntry(
            anime: DanmakuAnime(
              animeId: numericId,
              bangumiId: idStr,
              animeTitle: '$titleTxt($year)【$catName】from 360',
              type: catName,
              typeDescription: catName,
              imageUrl: (anime['cover'] ?? '').toString(),
              startDate: DanmakuCodec.generateValidStartDate(year),
              episodeCount: links.length,
              source: key,
            ),
            episodes: links,
          );
        },
        maxConcurrent: 4,
        isCancelled: () => ctx.cancelled,
      );
      return DanmakuSourceHelpers.sortByYearDescending(
        entries.whereType<BuiltInAnimeEntry>().toList(),
      );
    } catch (_) {
      return const [];
    }
  }
}

// =============================================================================
// 2. Douban Aggregator (`douban`)
// =============================================================================

class DoubanDanmakuSource extends BuiltInDanmakuSource {
  DoubanDanmakuSource({
    required this.tencent,
    required this.iqiyi,
    required this.youku,
    required this.bilibili,
    required this.migu,
  });

  final TencentDanmakuSource tencent;
  final IqiyiDanmakuSource iqiyi;
  final YoukuDanmakuSource youku;
  final BilibiliDanmakuSource bilibili;
  final MiguDanmakuSource migu;

  @override
  String get key => 'douban';

  @override
  String get displayName => '豆瓣';

  @override
  bool get isAggregator => true;

  static final RegExp _miguContentIdRe = RegExp(r'"contentID":"([^"]+)"');

  Map<String, String> _doubanHeaders(BuiltInDanmakuContext ctx) => {
        'Referer': 'https://m.douban.com/movie/',
        'User-Agent': BuiltInDanmakuContext.macChromeUa,
        if (ctx.settings.doubanCookie.trim().isNotEmpty)
          'Cookie': ctx.settings.doubanCookie.trim(),
      };

  Future<List<Map<String, dynamic>>> _searchSubjects(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    final headers = _doubanHeaders(ctx);
    final items = <Map<String, dynamic>>[];
    try {
      final data = await ctx.getJson(
        'https://m.douban.com/rexxar/api/v2/search?q=${Uri.encodeQueryComponent(keyword)}&start=0&count=15&type=movie',
        headers: headers,
      );
      if (data is Map) {
        final subj = (data['subjects'] as Map?)?['items'];
        if (subj is List) {
          items.addAll(subj.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
        }
        if (data['smart_box'] is List) {
          items.addAll(
            (data['smart_box'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e)),
          );
        }
      }
    } catch (_) {}

    if (items.isEmpty) {
      try {
        final pub = await ctx.postJson(
          'https://api.douban.com/v2/movie/search',
          {
            'q': keyword,
            'start': 0,
            'count': 15,
            'apikey': '0ac44ae016490db2204ce0a042db2916',
          },
          headers: const {'Referer': 'https://api.douban.com'},
        );
        if (pub is Map && pub['subjects'] is List) {
          for (final s in pub['subjects'] as List) {
            if (s is! Map) continue;
            final sub = s['subtype'] == 'movie' ? '电影' : '电视剧';
            items.add({
              'layout': 'subject',
              'type_name': sub,
              'target_id': (s['id'] ?? '').toString(),
              'target': {
                'title': (s['title'] ?? '').toString(),
                'cover_url': ((s['images'] as Map?)?['large'] ?? '').toString(),
                'year': (s['year'] ?? '').toString(),
              },
            });
          }
        }
      } catch (_) {}
    }
    return items;
  }

  Future<List<BuiltInAnimeEntry>> resolveDoubanSubjects(
    List<Map<String, dynamic>> subjects,
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final headers = _doubanHeaders(ctx);
    final filtered = subjects.where((s) {
      if (s['layout'] != 'subject') return false;
      final tName = (s['type_name'] ?? '').toString();
      if (tName != '电影' && tName != '电视剧') return false;
      final title = ((s['target'] as Map?)?['title'] ?? '').toString();
      return DanmakuSourceHelpers.titleMatches(
        title,
        keyword,
        targetSeason: targetSeason,
      );
    }).toList();

    final nested = await DanmakuSourceHelpers.runBatched(
      filtered.take(6).toList(),
      (subject) async {
        final doubanId = (subject['target_id'] ?? '').toString().trim();
        if (doubanId.isEmpty) return const <BuiltInAnimeEntry>[];
        final detail = await ctx.getJson(
          'https://m.douban.com/rexxar/api/v2/movie/$doubanId?for_mobile=1',
          headers: headers,
        );
        if (detail is! Map || detail['vendors'] is! List) {
          return const <BuiltInAnimeEntry>[];
        }
        final title = (detail['title'] ??
                (subject['target'] as Map?)?['title'] ??
                '')
            .toString()
            .trim();
        final year = (detail['year'] ?? '').toString().trim();
        final cover = ((subject['target'] as Map?)?['cover_url'] ?? '').toString();
        final rawType = (subject['type_name'] ?? '电视剧').toString();
        final genres =
            (detail['genres'] is List ? detail['genres'] as List : const [])
                .map((e) => e.toString())
                .toList();
        var animeType = rawType;
        if (genres.contains('真人秀')) {
          animeType = '综艺';
        } else if (genres.contains('纪录片')) {
          animeType = '纪录片';
        } else if (genres.contains('动画')) {
          animeType = rawType == '电影' ? '动画电影' : '动漫';
        }

        final found = <BuiltInAnimeEntry>[];
        for (final v in detail['vendors'] as List) {
          if (v is! Map) continue;
          final vid = (v['id'] ?? '').toString();
          final vUriStr = (v['uri'] ?? '').toString();
          final vUri = Uri.tryParse(vUriStr);
          if (vUri == null) continue;
          try {
            BuiltInAnimeEntry? entry;
            switch (vid) {
              case 'qq':
                final cid = vUri.queryParameters['cid'];
                if (cid != null && cid.isNotEmpty) {
                  entry = await tencent.buildEntryFromCid(
                    cid: cid,
                    title: title,
                    type: animeType,
                    year: year,
                    imageUrl: cover,
                    ctx: ctx,
                  );
                }
              case 'iqiyi':
                final tvid = vUri.queryParameters['tvid'];
                if (tvid != null && tvid.isNotEmpty) {
                  entry = await iqiyi.buildEntryFromMediaId(
                    mediaId: rawType == '电影' ? 'movie_$tvid' : tvid,
                    title: title,
                    type: animeType,
                    year: year,
                    imageUrl: cover,
                    ctx: ctx,
                    targetSeason: targetSeason,
                  );
                }
              case 'youku':
                final showId = vUri.queryParameters['showid'];
                if (showId != null && showId.isNotEmpty) {
                  entry = await youku.buildEntryFromShowId(
                    showId: showId,
                    title: title,
                    type: animeType,
                    year: year,
                    imageUrl: cover,
                    ctx: ctx,
                  );
                }
              case 'bilibili':
                final segs = vUri.pathSegments.where((e) => e.isNotEmpty).toList();
                if (segs.isNotEmpty) {
                  entry = await bilibili.buildEntryFromSeasonId(
                    seasonId: 'ss${segs.last}',
                    title: title,
                    type: animeType,
                    year: year,
                    imageUrl: cover,
                    ctx: ctx,
                  );
                }
              case 'miguvideo':
                final decoded = Uri.decodeComponent(vUriStr);
                final cm = _miguContentIdRe.firstMatch(decoded);
                if (cm != null) {
                  entry = await migu.buildEntryFromContentInfo(
                    contentInfoUrl:
                        'https://v3-sc.miguvideo.com/program/v4/cont/content-info/${cm.group(1)}/1',
                    title: title,
                    type: animeType,
                    year: year,
                    imageUrl: cover,
                    epsId: cm.group(1),
                    ctx: ctx,
                  );
                }
            }
            if (entry != null) found.add(entry);
          } catch (_) {}
        }
        return found;
      },
      maxConcurrent: 3,
      isCancelled: () => ctx.cancelled,
    );

    final out = <BuiltInAnimeEntry>[];
    for (final list in nested) {
      out.addAll(list);
    }
    return DanmakuSourceHelpers.sortByYearDescending(out);
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final subjects = await _searchSubjects(keyword, ctx);
    if (subjects.isEmpty) return const [];
    return resolveDoubanSubjects(
      subjects,
      keyword,
      ctx,
      targetSeason: targetSeason,
    );
  }
}

// =============================================================================
// 3. TMDB Aggregator (`tmdb` -> IMDb -> Douban -> official platforms)
// =============================================================================

class TmdbDanmakuSource extends BuiltInDanmakuSource {
  TmdbDanmakuSource({required this.douban});

  final DoubanDanmakuSource douban;

  @override
  String get key => 'tmdb';

  @override
  String get displayName => 'TMDB';

  @override
  bool get isAggregator => true;

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final token = ctx.tmdbToken.trim();
    if (token.isEmpty) return const [];
    final headers = token.length > 40
        ? {'Authorization': 'Bearer $token'}
        : const <String, String>{};
    final keyParam = token.length <= 40 ? '&api_key=$token' : '';

    try {
      final data = await ctx.getJson(
        'https://api.themoviedb.org/3/search/multi?query=${Uri.encodeQueryComponent(keyword)}&language=zh-CN&page=1$keyParam',
        headers: headers,
      );
      if (data is! Map || data['results'] is! List) return const [];
      final matches = (data['results'] as List).whereType<Map>().where((item) {
        final mt = (item['media_type'] ?? '').toString();
        if (mt != 'movie' && mt != 'tv') return false;
        final t = (item['name'] ?? item['title'] ?? '').toString();
        return DanmakuSourceHelpers.titleMatches(
          t,
          keyword,
          targetSeason: targetSeason,
        );
      }).toList();

      final doubanSubjects = <Map<String, dynamic>>[];
      for (final item in matches.take(3)) {
        final mt = item['media_type'].toString();
        final id = item['id'];
        try {
          final ext = await ctx.getJson(
            'https://api.themoviedb.org/3/$mt/$id/external_ids?language=zh-CN$keyParam',
            headers: headers,
          );
          final imdbId = (ext is Map ? ext['imdb_id'] : null)?.toString() ?? '';
          if (imdbId.isEmpty) continue;
          final dbInfo = await ctx.postJson(
            'https://api.douban.com/v2/movie/imdb/$imdbId',
            {'apikey': '0ac44ae016490db2204ce0a042db2916'},
            headers: const {'Referer': 'https://api.douban.com'},
          );
          if (dbInfo is Map && dbInfo['id'] != null) {
            final dbId = dbInfo['id'].toString().split('/').last;
            doubanSubjects.add({
              'layout': 'subject',
              'target_id': dbId,
              'type_name': mt == 'movie' ? '电影' : '电视剧',
              'target': {
                'title': (dbInfo['alt_title'] ??
                        item['name'] ??
                        item['title'] ??
                        keyword)
                    .toString(),
                'cover_url': (dbInfo['image'] ?? '').toString(),
              },
            });
          }
        } catch (_) {}
      }

      if (doubanSubjects.isEmpty) return const [];
      return await douban.resolveDoubanSubjects(
        doubanSubjects,
        keyword,
        ctx,
        targetSeason: targetSeason,
      );
    } catch (_) {
      return const [];
    }
  }
}

// =============================================================================
// 4. Configured CMS VOD Sites Aggregator (`vod`)
// =============================================================================

class VodDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'vod';

  @override
  String get displayName => '已配资源站';

  @override
  bool get isAggregator => true;

  static final RegExp _trailingSlashesRe = RegExp(r'/+$');

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cmsSites = ctx.vodSites
        .where((s) => s.enabled && s.type == SiteType.cmsJson)
        .take(5)
        .toList();
    if (cmsSites.isEmpty) return const [];

    final safeKw = Uri.encodeQueryComponent(
      DanmakuSourceHelpers.sanitizeKeyword(keyword),
    );
    final nested = await DanmakuSourceHelpers.runBatched(
      cmsSites,
      (site) async {
        final base = site.apiUrl.trim().replaceAll(_trailingSlashesRe, '');
        final url = base.contains('?')
            ? '$base&ac=detail&wd=$safeKw&pg=1'
            : '$base?ac=detail&wd=$safeKw&pg=1';
        final data = await ctx.getJson(url, timeout: const Duration(seconds: 8));
        if (data is! Map || data['list'] is! List) {
          return const <BuiltInAnimeEntry>[];
        }
        final out = <BuiltInAnimeEntry>[];
        for (final raw in data['list'] as List) {
          if (raw is! Map) continue;
          final name = (raw['vod_name'] ?? '').toString().trim();
          if (!DanmakuSourceHelpers.titleMatches(
            name,
            keyword,
            targetSeason: targetSeason,
          )) {
            continue;
          }
          final fromList = (raw['vod_play_from'] ?? '')
              .toString()
              .split(r'$$$')
              .map((p) {
            final low = p.trim().toLowerCase();
            if (low == 'mgtv') return 'imgo';
            if (low == 'bilibili') return 'bilibili1';
            return low;
          }).toList();
          final urlGroups =
              (raw['vod_play_url'] ?? '').toString().split(r'$$$');
          final links = <BuiltInEpisodeLink>[];
          final vodId = (raw['vod_id'] ?? name).toString();
          for (var i = 0; i < fromList.length && i < urlGroups.length; i++) {
            final plat = fromList[i];
            if (!BuiltInDanmakuContext.vodAllowedPlatforms.contains(plat)) {
              continue;
            }
            for (final epStr in urlGroups[i].split('#')) {
              final parts = epStr.split(r'$');
              if (parts.length < 2) continue;
              final epUrl = parts[1].trim();
              if (!epUrl.startsWith('http')) continue;
              links.add(
                DanmakuSourceHelpers.makeEpisodeLink(
                  sourceKey: key,
                  animeKey: '${site.key}:$vodId',
                  index: links.length,
                  title: '【$plat】 ${parts[0].trim()}',
                  url: epUrl,
                  platform: plat,
                  sort: '${links.length + 1}',
                ),
              );
            }
          }
          if (links.isEmpty) continue;
          final year = (raw['vod_year'] ?? '').toString().trim();
          final type = (raw['type_name'] ?? '剧集').toString().trim();
          out.add(
            BuiltInAnimeEntry(
              anime: DanmakuAnime(
                animeId: DanmakuCodec.stableNumericId('vod:${site.key}:$vodId'),
                bangumiId: vodId,
                animeTitle:
                    '$name(${year.isEmpty ? 'N/A' : year})【$type】from ${site.name}',
                type: type,
                typeDescription: type,
                imageUrl: (raw['vod_pic'] ?? '').toString(),
                startDate: DanmakuCodec.generateValidStartDate(year),
                episodeCount: links.length,
                source: key,
              ),
              episodes: links,
            ),
          );
        }
        return out;
      },
      maxConcurrent: 5,
      isCancelled: () => ctx.cancelled,
    );

    final all = <BuiltInAnimeEntry>[];
    for (final list in nested) {
      all.addAll(list);
    }
    return DanmakuSourceHelpers.sortByYearDescending(all);
  }
}

// =============================================================================
// 5. Third-party URL Danmaku Fallback (`other` - api.danmu.icu)
// =============================================================================

class OtherFallbackDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'other';

  @override
  String get displayName => '第三方兜底';

  static const String defaultServer = 'https://api.danmu.icu';

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    if (!episodeUrlOrId.startsWith('http')) return const [];
    try {
      final url =
          '$defaultServer/?url=${Uri.encodeQueryComponent(episodeUrlOrId)}&ac=dm';
      final raw = await ctx.getText(
        url,
        headers: const {'User-Agent': BuiltInDanmakuContext.macChromeUa},
        timeout: const Duration(seconds: 15),
      );
      if (raw.trim().isEmpty) return const [];
      return await DanmakuService.parseCommentsPayloadAsync(raw);
    } catch (_) {
      return const [];
    }
  }
}
