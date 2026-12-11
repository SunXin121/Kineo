import 'dart:convert';
import 'dart:math' as math;

import '../../../utils/traditional_simplified.dart';
import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

// =============================================================================
// 1. Bahamut (巴哈姆特动画疯)
// =============================================================================

class BahamutDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'bahamut';

  @override
  String get displayName => '巴哈姆特';

  static const Map<String, String> _headers = {
    'Content-Type': 'application/json',
    'User-Agent':
        'Anime/2.29.2 (7N5749MM3F.tw.com.gamer.anime; build:972; iOS 26.0.0) Alamofire/5.6.4',
  };

  static final RegExp _jaKanaRe = RegExp(r'[\u3040-\u309F\u30A0-\u30FF]');
  static final RegExp _year4Re = RegExp(r'((?:19|20)\d{2})');
  static final RegExp _snQueryRe = RegExp(r'sn=(\d+)');

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword);
    if (cleanKw.isEmpty) return const [];

    final tradKw = TraditionalSimplifiedConverter.toTraditional(cleanKw);
    final resp = await ctx.getJson(
      'https://api.gamer.com.tw/mobile_app/anime/v1/search.php?kw=${Uri.encodeQueryComponent(tradKw)}',
      headers: _headers,
      timeout: const Duration(seconds: 10),
    );
    final rawAnimes = resp is Map ? resp['anime'] : null;
    if (rawAnimes is! List || rawAnimes.isEmpty) return const [];

    final isJa = _jaKanaRe.hasMatch(cleanKw);
    final matched = <Map<String, dynamic>>[];
    for (final item in rawAnimes) {
      if (item is! Map) continue;
      final title = (item['title'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      if (isJa ||
          DanmakuSourceHelpers.titleMatches(
            title,
            cleanKw,
            targetSeason: targetSeason,
            threshold: 0.65,
          )) {
        matched.add(Map<String, dynamic>.from(item));
      }
    }
    if (matched.isEmpty) return const [];

    final seenSn = <String>{};
    final unique = matched.where((m) {
      final sn = (m['video_sn'] ?? '').toString().trim();
      return sn.isNotEmpty && seenSn.add(sn);
    }).take(8).toList();

    final entries = await DanmakuSourceHelpers.runBatched<Map<String, dynamic>, BuiltInAnimeEntry?>(
      unique,
      (item) async {
        final sn = item['video_sn'].toString();
        final detailData = await _fetchVideoDetail(sn, ctx);
        if (detailData == null) return null;

        final animeInfo = detailData['anime'] is Map
            ? Map<String, dynamic>.from(detailData['anime'] as Map)
            : const <String, dynamic>{};
        final videoInfo = detailData['video'] is Map
            ? Map<String, dynamic>.from(detailData['video'] as Map)
            : const <String, dynamic>{};

        final eps = _extractEpisodesFromDetail(sn, animeInfo);
        if (eps.isEmpty) return null;

        var yearStr = '';
        final seasonStart = (animeInfo['seasonStart'] ?? '').toString();
        final upTime = (videoInfo['upTime'] ?? item['info'] ?? '').toString();
        final ym = _year4Re.firstMatch('$seasonStart $upTime');
        if (ym != null) yearStr = ym.group(1)!;

        final rawTitle = (item['title'] ?? '').toString();
        final displayTitle = TraditionalSimplifiedConverter.toSimplified(rawTitle);
        final fullTitle = (animeInfo['title'] ?? videoInfo['title'] ?? '').toString();
        var itemType = '动漫';
        if (fullTitle.contains('[電影]')) {
          itemType = '剧场版';
        } else if (fullTitle.contains('[特別篇]')) {
          itemType = 'OVA';
        }

        final cover = (animeInfo['cover'] ?? item['cover'] ?? videoInfo['cover'] ?? '')
            .toString();
        final animeId = int.tryParse(sn) ?? DanmakuCodec.stableNumericId('bahamut:$sn');

        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle:
                '$displayTitle(${yearStr.isNotEmpty ? yearStr : 'N/A'})【$itemType】from bahamut',
            type: '动漫',
            typeDescription: itemType,
            imageUrl: cover,
            startDate: DanmakuCodec.generateValidStartDate(yearStr),
            episodeCount: eps.length,
            source: key,
            bangumiId: sn,
          ),
          episodes: eps,
          aliases: rawTitle != displayTitle ? [rawTitle] : const [],
        );
      },
      maxConcurrent: 4,
    );

    return DanmakuSourceHelpers.sortByYearDescending(
      entries.whereType<BuiltInAnimeEntry>().toList(),
    );
  }

  Future<Map<String, dynamic>?> _fetchVideoDetail(
    String videoSn,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final resp = await ctx.getJson(
        'https://api.gamer.com.tw/anime/v1/video.php?videoSn=$videoSn',
        headers: _headers,
        timeout: const Duration(seconds: 10),
      );
      if (resp is Map && resp['data'] is Map) {
        final d = Map<String, dynamic>.from(resp['data'] as Map);
        if (d['video'] is Map && d['anime'] is Map) return d;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  List<BuiltInEpisodeLink> _extractEpisodesFromDetail(
    String animeSn,
    Map<String, dynamic> animeInfo,
  ) {
    final epMap = animeInfo['episodes'];
    List<dynamic>? rawEps;
    if (epMap is Map) {
      final zero = epMap['0'];
      if (zero is List) {
        rawEps = zero;
      } else {
        for (final v in epMap.values) {
          if (v is List && v.isNotEmpty) {
            rawEps = v;
            break;
          }
        }
      }
    } else if (epMap is List) {
      rawEps = epMap;
    }
    if (rawEps == null || rawEps.isEmpty) return const [];

    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < rawEps.length; i++) {
      final ep = rawEps[i];
      if (ep is! Map) continue;
      final epSn = (ep['videoSn'] ?? '').toString().trim();
      if (epSn.isEmpty) continue;
      final epNo = (ep['episode'] ?? (i + 1)).toString();
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: animeSn,
          index: i,
          title: '【bahamut】 第$epNo集',
          url: 'bahamut:$epSn',
          platform: key,
          sort: epNo,
        ),
      );
    }
    return links;
  }

  @override
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final detail = await _fetchVideoDetail(bangumiId, ctx);
    if (detail == null || detail['anime'] is! Map) return const [];
    return _extractEpisodesFromDetail(
      bangumiId,
      Map<String, dynamic>.from(detail['anime'] as Map),
    );
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    var sn = episodeUrlOrId.trim();
    if (sn.startsWith('bahamut:')) {
      sn = sn.substring('bahamut:'.length);
    } else {
      final m = _snQueryRe.firstMatch(sn);
      if (m != null) sn = m.group(1)!;
    }
    if (sn.isEmpty) return const [];

    try {
      final resp = await ctx.getJson(
        'https://api.gamer.com.tw/anime/v1/danmu.php?geo=TW%2CHK&videoSn=$sn',
        headers: _headers,
        timeout: const Duration(seconds: 10),
      );
      final respData = resp is Map ? resp['data'] : null;
      final rawList = respData is Map ? respData['danmu'] : null;
      if (rawList is! List || rawList.isEmpty) return const [];

      const posMap = {0: 1, 1: 5, 2: 4};
      final comments = <DanmakuComment>[];
      for (final c in rawList) {
        if (c is! Map) continue;
        final text = (c['text'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        final tVal = (c['time'] is num)
            ? (c['time'] as num).toDouble()
            : (double.tryParse((c['time'] ?? '').toString()) ?? 0.0);
        final pos = int.tryParse((c['position'] ?? '0').toString()) ?? 0;
        final mode = posMap[pos] ?? 1;
        final color = DanmakuCodec.hexColorToInt(c['color']?.toString());
        final cid = int.tryParse((c['sn'] ?? '0').toString()) ?? 0;
        comments.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: tVal / 10.0,
            text: text,
            mode: mode,
            colorRgb: color,
            sourceTag: 'bahamut',
            cid: cid,
          ),
        );
      }
      return await DanmakuSourceHelpers.dedupAndSortAsync(comments);
    } catch (_) {
      return const [];
    }
  }
}

// =============================================================================
// 2. DanDanPlay (弹弹play + 可选 NipaPlay 账号中转)
// =============================================================================

typedef RelatedUrlDanmakuFetcher = Future<List<DanmakuComment>> Function(
  String url,
  BuiltInDanmakuContext ctx,
);

class DandanDanmakuSource extends BuiltInDanmakuSource {
  DandanDanmakuSource({this.relatedUrlFetcher});

  final RelatedUrlDanmakuFetcher? relatedUrlFetcher;

  @override
  String get key => 'dandan';

  @override
  String get displayName => '弹弹play';

  static const String _mirrorBase = 'https://api.danmaku.weeblify.app/ddp/v1';
  static const List<String> _nipaplayGateways = [
    'https://nipaplay.aimes-soft.com/dandanplay',
    'http://43.142.85.190/dandanplay',
  ];
  static const String _ua = 'LogVar Danmu API/1.15';

  static final RegExp _seasonStripRe = RegExp(
    r'(?:第\s*[0-9一二三四五六七八九十百千万]+\s*[季期部])|(?:S(?:eason)?\s*\d+)|(?:Part\s*\d+)',
    caseSensitive: false,
  );
  static final RegExp _year4Re = RegExp(r'((?:19|20)\d{2})');
  static final RegExp _pHexColorRe = RegExp(r'([A-Za-z]+)([0-9a-fA-F]{6})');
  static final RegExp _outerBracketsRe = RegExp(r'^\[|\]$');

  String? _nipaplayToken;
  String _nipaplayAccount = '';
  int _nipaplayTokenExpireMs = 0;

  Map<String, String> get _headers => const {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'User-Agent': _ua,
      };

  bool _hasNipaplayCredentials(BuiltInDanmakuContext ctx) =>
      ctx.settings.dandanplayAccount.trim().isNotEmpty &&
      ctx.settings.dandanplayPassword.isNotEmpty;

  Future<String?> _getNipaplayToken(BuiltInDanmakuContext ctx) async {
    if (!_hasNipaplayCredentials(ctx)) return null;
    final account = ctx.settings.dandanplayAccount.trim();
    final password = ctx.settings.dandanplayPassword;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_nipaplayToken != null &&
        _nipaplayAccount == account &&
        (_nipaplayTokenExpireMs == 0 ||
            now < _nipaplayTokenExpireMs - 86400000)) {
      return _nipaplayToken;
    }

    for (final gw in _nipaplayGateways) {
      try {
        final data = await ctx.postJson(
          '$gw/api/v2/login',
          {'userName': account, 'password': password},
          headers: _headers,
          timeout: const Duration(seconds: 8),
        );
        if (data is Map && data['token'] is String && (data['token'] as String).isNotEmpty) {
          _nipaplayToken = data['token'] as String;
          _nipaplayAccount = account;
          final exp = DateTime.tryParse((data['tokenExpireTime'] ?? '').toString());
          _nipaplayTokenExpireMs = exp?.millisecondsSinceEpoch ?? 0;
          return _nipaplayToken;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<Map<String, dynamic>?> _fetchBangumiDetail(
    String animeId,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final path = '/v2/bangumi/$animeId';
      final data = await ctx.getJson(
        '$_mirrorBase?path=${Uri.encodeQueryComponent(path)}',
        headers: _headers,
        timeout: const Duration(seconds: 10),
      );
      if (data is Map && data['bangumi'] is Map) {
        final b = Map<String, dynamic>.from(data['bangumi'] as Map);
        final eps = b['episodes'];
        if (eps is List && eps.isNotEmpty) return b;
      }
    } catch (_) {}

    // Fallback to NipaPlay gateway when credentials configured
    final token = await _getNipaplayToken(ctx);
    if (token != null) {
      for (final gw in _nipaplayGateways) {
        try {
          final data = await ctx.getJson(
            '$gw/api/v2/bangumi/$animeId',
            headers: {..._headers, 'Authorization': 'Bearer $token'},
            timeout: const Duration(seconds: 10),
          );
          if (data is Map && data['bangumi'] is Map) {
            return Map<String, dynamic>.from(data['bangumi'] as Map);
          }
        } catch (_) {}
      }
    }
    return null;
  }

  List<BuiltInEpisodeLink> _episodesFromDetail(
    String animeId,
    Map<String, dynamic> detail,
  ) {
    final rawEps = detail['episodes'];
    if (rawEps is! List) return const [];
    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < rawEps.length; i++) {
      final ep = rawEps[i];
      if (ep is! Map) continue;
      final epId = (ep['episodeId'] ?? '').toString().trim();
      if (epId.isEmpty) continue;
      final epTitle = (ep['episodeTitle'] ?? '').toString().trim().isNotEmpty
          ? ep['episodeTitle'].toString().trim()
          : '第${ep['episodeNumber'] ?? (i + 1)}集';
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: animeId,
          index: i,
          title: '【dandan】 $epTitle',
          url: 'dandan:$epId',
          platform: key,
          sort: (ep['episodeNumber'] ?? (i + 1)).toString(),
        ),
      );
    }
    return links;
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword);
    if (cleanKw.isEmpty) return const [];

    Future<List<Map<String, dynamic>>> runSearch(String q) async {
      try {
        final path = '/v2/search/anime?keyword=${Uri.encodeQueryComponent(q)}';
        final data = await ctx.getJson(
          '$_mirrorBase?path=${Uri.encodeQueryComponent(path)}',
          headers: _headers,
          timeout: const Duration(seconds: 10),
        );
        final list = data is Map ? data['animes'] : null;
        if (list is! List) return const [];
        return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      } catch (_) {
        return const [];
      }
    }

    var rawList = await runSearch(cleanKw);
    if (rawList.isEmpty) {
      final stripped = cleanKw.replaceAll(_seasonStripRe, '').trim();
      if (stripped.isNotEmpty && stripped != cleanKw) {
        rawList = await runSearch(stripped);
      }
    }
    if (rawList.isEmpty) return const [];

    final filtered = rawList.where((a) {
      final t = (a['animeTitle'] ?? a['title'] ?? '').toString();
      return DanmakuSourceHelpers.titleMatches(
        t,
        cleanKw,
        targetSeason: targetSeason,
        threshold: 0.72,
      );
    }).take(8).toList();

    final candidates = filtered.isNotEmpty ? filtered : rawList.take(5).toList();

    final entries = await DanmakuSourceHelpers.runBatched<Map<String, dynamic>, BuiltInAnimeEntry?>(
      candidates,
      (item) async {
        final animeIdStr = (item['animeId'] ?? '').toString().trim();
        if (animeIdStr.isEmpty) return null;
        final detail = await _fetchBangumiDetail(animeIdStr, ctx);
        if (detail == null) return null;
        final links = _episodesFromDetail(animeIdStr, detail);
        if (links.isEmpty) return null;

        final aliases = <String>[];
        final seenAliases = <String>{};
        final rawTitles = detail['titles'];
        if (rawTitles is List) {
          for (final t in rawTitles) {
            if (t is Map && t['title'] != null) {
              final s = t['title'].toString().trim();
              if (s.isNotEmpty && seenAliases.add(s)) aliases.add(s);
            }
          }
        }
        final typeDesc =
            (detail['typeDescription'] ?? item['typeDescription'] ?? 'TV动画')
                .toString();
        final startDate =
            (item['startDate'] ?? detail['airDate'] ?? '').toString();
        final ym = _year4Re.firstMatch(startDate);
        final yearStr = ym?.group(1) ?? '未知';
        final title = (item['animeTitle'] ?? detail['animeTitle'] ?? '').toString();
        final animeId = int.tryParse(animeIdStr) ??
            DanmakuCodec.stableNumericId('dandan:$animeIdStr');

        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle: '$title($yearStr)【$typeDesc】from dandan',
            type: (detail['type'] ?? item['type'] ?? 'tvseries').toString(),
            typeDescription: typeDesc,
            imageUrl: (detail['imageUrl'] ?? item['imageUrl'] ?? '').toString(),
            startDate: startDate,
            episodeCount: links.length,
            source: key,
            bangumiId: animeIdStr,
          ),
          episodes: links,
          aliases: aliases,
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
    final detail = await _fetchBangumiDetail(bangumiId, ctx);
    if (detail == null) return const [];
    return _episodesFromDetail(bangumiId, detail);
  }

  List<DanmakuComment> _parseDandanComments(dynamic rawComments) {
    if (rawComments is! List) return const [];
    final out = <DanmakuComment>[];
    for (final c in rawComments) {
      if (c is! Map) continue;
      final text = (c['m'] ?? '').toString().trim();
      final pRaw = (c['p'] ?? '').toString();
      if (text.isEmpty || pRaw.isEmpty) continue;

      final normalizedP = pRaw.replaceAllMapped(_pHexColorRe, (m) {
        final dec = int.tryParse(m.group(2)!, radix: 16) ?? 0xFFFFFF;
        return '${m.group(1)}$dec';
      });
      final parts = normalizedP.split(',');
      final t = parts.isNotEmpty ? (double.tryParse(parts[0]) ?? 0.0) : 0.0;
      final mode = parts.length > 1 ? (int.tryParse(parts[1]) ?? 1) : 1;
      final color =
          parts.length > 2 ? (int.tryParse(parts[2]) ?? 0xFFFFFF) : 0xFFFFFF;
      final source = parts.length > 3 ? parts[3].trim() : 'dandan';
      final cid = int.tryParse((c['cid'] ?? '0').toString()) ?? 0;

      out.add(
        DanmakuSourceHelpers.buildComment(
          timeSec: t,
          text: text,
          mode: mode,
          colorRgb: color,
          sourceTag: source.isEmpty
              ? 'dandan'
              : source.replaceAll(_outerBracketsRe, ''),
          cid: cid,
        ),
      );
    }
    return out;
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    var epId = episodeUrlOrId.trim();
    if (epId.startsWith('dandan:')) epId = epId.substring('dandan:'.length);
    if (epId.isEmpty) return const [];

    // Try NipaPlay gateway first when user configured DanDanPlay credentials
    final token = await _getNipaplayToken(ctx);
    if (token != null) {
      for (final gw in _nipaplayGateways) {
        try {
          final resp = await ctx.getRaw(
            '$gw/api/v2/comment/$epId?withRelated=true&chConvert=0',
            headers: {..._headers, 'Authorization': 'Bearer $token'},
            timeout: const Duration(seconds: 10),
            followRedirects: false,
            validateStatus: (s) => s != null && (s == 200 || s == 302 || s == 401),
          );
          if (resp.statusCode == 401) {
            _nipaplayToken = null;
            break;
          }
          final collected = <DanmakuComment>[];
          if (resp.statusCode == 200 && resp.data != null) {
            final parsed = jsonDecode(resp.data!);
            collected.addAll(_parseDandanComments(parsed?['comments']));
          } else if (resp.statusCode == 302) {
            final loc = resp.headers.value('location');
            if (loc != null && loc.isNotEmpty) {
              try {
                final nativeData = await ctx.getJson(loc, headers: _headers);
                collected.addAll(_parseDandanComments(nativeData?['comments']));
              } catch (_) {}

              // Dispatch 302 related platform URLs if fetcher wired
              if (relatedUrlFetcher != null) {
                final locUri = Uri.tryParse(loc);
                final urlsParam = locUri?.queryParameters['urls'] ?? '';
                final shiftsParam = locUri?.queryParameters['shift'] ?? '';
                if (urlsParam.isNotEmpty) {
                  final urls = urlsParam.split('|').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
                  final shifts = shiftsParam
                      .split(',')
                      .map((e) => double.tryParse(e.trim()) ?? 0.0)
                      .toList();
                  for (var i = 0; i < urls.length; i++) {
                    try {
                      final relComments = await relatedUrlFetcher!(urls[i], ctx);
                      final shift = i < shifts.length ? shifts[i] : 0.0;
                      if (shift == 0) {
                        collected.addAll(relComments);
                      } else {
                        for (final c in relComments) {
                          final parts = c.p.split(',');
                          final t = (parts.isNotEmpty ? double.tryParse(parts[0]) : null) ?? 0.0;
                          final shifted = math.max(0.0, t + shift);
                          parts[0] = shifted.toStringAsFixed(2);
                          collected.add(DanmakuComment(p: parts.join(','), m: c.m, cid: c.cid));
                        }
                      }
                    } catch (_) {}
                  }
                }
              }
            }
          }
          if (collected.isNotEmpty) {
            return await DanmakuSourceHelpers.dedupAndSortAsync(collected);
          }
        } catch (_) {}
      }
    }

    // Anonymous mirror fallback
    try {
      final path = '/v2/comment/$epId?from=0&withRelated=true&chConvert=0';
      final data = await ctx.getJson(
        '$_mirrorBase?path=${Uri.encodeQueryComponent(path)}',
        headers: _headers,
        timeout: const Duration(seconds: 10),
      );
      return await DanmakuSourceHelpers.dedupAndSortAsync(
        _parseDandanComments(data is Map ? data['comments'] : null),
      );
    } catch (_) {
      return const [];
    }
  }
}

// =============================================================================
// 3. Animeko (OpenAni / Bangumi)
// =============================================================================

class AnimekoDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'animeko';

  @override
  String get displayName => 'Animeko';

  static const String _ua = 'kineo-danmaku/1.0 (https://github.com/open-ani/animeko)';
  static const List<String> _animekoNodes = [
    'https://api.animeko.org',
    'https://danmaku-global.myani.org',
    'https://danmaku-cn.myani.org',
    'https://s1.animeko.openani.org',
  ];
  static const List<String> _bangumiBases = [
    'https://api.bangumi.lat',
    'https://api.bgm.tv',
  ];

  static final RegExp _dotUnderRe = RegExp(r'[._]');
  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _year4Re = RegExp(r'((?:19|20)\d{2})');

  String _healthyDanmuNode = _animekoNodes.first;
  String _healthySubjectNode = _animekoNodes.first;

  Map<String, String> get _headers => const {
        'Content-Type': 'application/json',
        'User-Agent': _ua,
      };

  Future<List<Map<String, dynamic>>> _fetchEpisodesForSubject(
    String subjectId,
    BuiltInDanmakuContext ctx,
  ) async {
    // Try Animeko V2 nodes first
    final nodes = [
      _healthySubjectNode,
      ..._animekoNodes.where((n) => n != _healthySubjectNode),
    ];
    for (final node in nodes) {
      try {
        final data = await ctx.getJson(
          '$node/v2/subjects/$subjectId',
          headers: _headers,
          timeout: const Duration(seconds: 5),
        );
        if (data is Map && data['episodes'] is List) {
          _healthySubjectNode = node;
          final raw = data['episodes'] as List;
          return raw
              .whereType<Map>()
              .map((ep) => {
                    'id': (ep['episodeId'] ?? '').toString(),
                    'sort': int.tryParse((ep['sort'] ?? '0').toString()) ?? 0,
                    'ep': ep['ep'],
                    'type': ep['type'] == 'MAIN' || ep['type'] == 0 ? 0 : 1,
                    'name': (ep['name'] ?? '').toString(),
                    'name_cn': (ep['nameCn'] ?? '').toString(),
                    'airdate': (ep['airdate'] ?? '').toString(),
                  })
              .toList();
        }
      } catch (_) {}
    }

    // Fallback to Bangumi V0 API
    for (final base in _bangumiBases) {
      try {
        final data = await ctx.getJson(
          '$base/v0/episodes?subject_id=$subjectId&limit=200&offset=0',
          headers: _headers,
          timeout: const Duration(seconds: 6),
        );
        final list = data is Map ? data['data'] : null;
        if (list is List && list.isNotEmpty) {
          return list
              .whereType<Map>()
              .map((ep) => {
                    'id': (ep['id'] ?? '').toString(),
                    'sort': int.tryParse((ep['sort'] ?? '0').toString()) ?? 0,
                    'ep': ep['ep'],
                    'type': ep['type'] == 0 ? 0 : 1,
                    'name': (ep['name'] ?? '').toString(),
                    'name_cn': (ep['name_cn'] ?? '').toString(),
                    'airdate': (ep['airdate'] ?? '').toString(),
                  })
              .toList();
        }
      } catch (_) {}
    }
    return const [];
  }

  List<BuiltInEpisodeLink> _buildEpisodeLinks(
    String subjectId,
    List<Map<String, dynamic>> eps,
  ) {
    final sorted = List<Map<String, dynamic>>.from(eps)
      ..sort((a, b) => (a['sort'] as int).compareTo(b['sort'] as int));
    final links = <BuiltInEpisodeLink>[];
    for (final ep in sorted) {
      if (ep['type'] != 0) continue; // Main episodes only
      final epId = (ep['id'] ?? '').toString().trim();
      if (epId.isEmpty) continue;
      final epNum = (ep['sort'] != 0 ? ep['sort'] : ep['ep'])?.toString() ??
          '${links.length + 1}';
      final epName = (ep['name_cn'] as String).isNotEmpty
          ? ep['name_cn'] as String
          : (ep['name'] as String);
      final title = '第$epNum话 $epName'.trim();
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: subjectId,
          index: links.length,
          title: '【animeko】 $title',
          url: 'animeko:$epId',
          platform: key,
          sort: epNum,
        ),
      );
    }
    return links;
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword)
        .replaceAll(_dotUnderRe, ' ')
        .replaceAll(_wsRe, ' ')
        .trim();
    if (cleanKw.isEmpty) return const [];

    List<dynamic>? rawBatch;
    for (final base in _bangumiBases) {
      try {
        final data = await ctx.postJson(
          '$base/v0/search/subjects?limit=20&offset=0',
          {
            'keyword': cleanKw,
            'filter': {'type': [2]},
          },
          headers: _headers,
          timeout: const Duration(seconds: 8),
        );
        if (data is Map && data['data'] is List) {
          rawBatch = data['data'] as List;
          break;
        }
      } catch (_) {}
    }
    if (rawBatch == null || rawBatch.isEmpty) return const [];

    final matched = <Map<String, dynamic>>[];
    for (final item in rawBatch) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      final titles = <String>[
        if (map['name'] != null) map['name'].toString(),
        if (map['name_cn'] != null) map['name_cn'].toString(),
      ];
      final infobox = map['infobox'];
      if (infobox is List) {
        for (final info in infobox) {
          if (info is Map && info['key'] == '别名' && info['value'] is List) {
            for (final v in info['value'] as List) {
              if (v is Map && v['v'] != null) titles.add(v['v'].toString());
            }
          }
        }
      }
      final ok = titles.any(
        (t) => DanmakuSourceHelpers.titleMatches(
          t,
          cleanKw,
          targetSeason: targetSeason,
          threshold: 0.72,
        ),
      );
      if (ok) {
        map['_aliases'] = titles;
        matched.add(map);
      }
    }
    if (matched.isEmpty) return const [];

    final entries = await DanmakuSourceHelpers.runBatched<Map<String, dynamic>, BuiltInAnimeEntry?>(
      matched.take(8).toList(),
      (item) async {
        final subjectId = (item['id'] ?? '').toString().trim();
        if (subjectId.isEmpty) return null;
        final eps = await _fetchEpisodesForSubject(subjectId, ctx);
        final links = _buildEpisodeLinks(subjectId, eps);
        if (links.isEmpty) return null;

        final displayName = (item['name_cn']?.toString().trim().isNotEmpty == true)
            ? item['name_cn'].toString().trim()
            : (item['name'] ?? '').toString().trim();
        final airDate = (item['date'] ?? item['airDate'] ?? '').toString();
        final ym = _year4Re.firstMatch(airDate);
        final yearStr = ym?.group(1) ?? '';
        final imgs = item['images'] is Map ? item['images'] as Map : const {};
        final cover = (imgs['common'] ?? imgs['large'] ?? '').toString();
        final animeId = int.tryParse(subjectId) ??
            DanmakuCodec.stableNumericId('animeko:$subjectId');

        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle: '$displayName($yearStr)【动漫】from animeko',
            type: '动漫',
            typeDescription: '动漫',
            imageUrl: cover,
            startDate: airDate,
            episodeCount: links.length,
            source: key,
            bangumiId: subjectId,
          ),
          episodes: links,
          aliases: (item['_aliases'] as List?)?.cast<String>() ?? const [],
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
    final eps = await _fetchEpisodesForSubject(bangumiId, ctx);
    return _buildEpisodeLinks(bangumiId, eps);
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    var epId = episodeUrlOrId.trim();
    if (epId.startsWith('animeko:')) epId = epId.substring('animeko:'.length);
    if (epId.contains('/')) epId = epId.split('/').last;
    if (epId.contains('?')) epId = epId.split('?').first;
    if (epId.isEmpty) return const [];

    final nodes = [
      _healthyDanmuNode,
      ..._animekoNodes.where((n) => n != _healthyDanmuNode),
    ];
    for (final node in nodes) {
      try {
        final data = await ctx.getJson(
          '$node/v1/danmaku/$epId',
          headers: _headers,
          timeout: const Duration(seconds: 6),
        );
        final list = data is Map ? data['danmakuList'] : null;
        if (list is List) {
          _healthyDanmuNode = node;
          const locMap = {'NORMAL': 1, 'TOP': 5, 'BOTTOM': 4};
          final comments = <DanmakuComment>[];
          for (final item in list) {
            if (item is! Map || item['danmakuInfo'] is! Map) continue;
            final info = item['danmakuInfo'] as Map;
            final text = (info['text'] ?? '').toString().trim();
            if (text.isEmpty) continue;
            final playMs = (info['playTime'] is num)
                ? (info['playTime'] as num).toDouble()
                : (double.tryParse((info['playTime'] ?? '').toString()) ?? 0.0);
            final mode = locMap[(info['location'] ?? '').toString()] ?? 1;
            final rawColor = int.tryParse((info['color'] ?? '-1').toString()) ?? -1;
            final color = rawColor < 0 ? 0xFFFFFF : rawColor;
            final cid = int.tryParse((item['id'] ?? '0').toString()) ?? 0;
            comments.add(
              DanmakuSourceHelpers.buildComment(
                timeSec: playMs / 1000.0,
                text: text,
                mode: mode,
                colorRgb: color,
                sourceTag: 'animeko',
                cid: cid,
              ),
            );
          }
          return await DanmakuSourceHelpers.dedupAndSortAsync(comments);
        }
      } catch (_) {}
    }
    return const [];
  }
}

// =============================================================================
// 4. Lanerc (DoH TXT AES-256-ECB host discovery + custom-alphabet AES-256-ECB)
// =============================================================================

class LanercDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'lanerc';

  @override
  String get displayName => 'Lanerc';

  static const String apiKey = '8f81c2519e3b661834219e7142000093';
  static const String dohKey = '2dd30ebfb8ed481a3317036eaf7ed3da';
  static const String signSecret = '4x2g5efd84fb46a9';

  static const List<String> _dohNames = [
    'dohx.lanerc.moe',
    'doh.lanercdns1.cc',
    'doh.uminadns2.cc',
  ];
  static const List<String> _dohResolvers = [
    'https://doh.pub/',
    'https://dns.alidns.com/',
    'https://doh.360.cn/',
    'https://dns.google/',
  ];
  static const List<String> _fallbackHosts = [
    'https://api777.jngaoke.cn/',
    'https://lol.jngaoke.cn/',
    'https://server.jngaoke.cn/',
    'https://v3.yyghk.com/',
  ];

  final math.Random _rng = math.Random();
  String _cachedHost = '';
  int _hostExpireMs = 0;

  static const Map<String, String> _headers = {
    'Content-Type': 'application/json',
    'User-Agent': 'Dart/3.9.2',
  };

  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _outerQuotesRe = RegExp(r'''^['"]+|['"]+$''');
  static final RegExp _quotedGapRe = RegExp(r'"\s+"');
  static final RegExp _nonB64Re = RegExp(r'[^A-Za-z0-9+/=]');
  static final RegExp _httpSchemeRe =
      RegExp(r'^https?://', caseSensitive: false);
  static final RegExp _leadingSlashesRe = RegExp(r'^/+');
  static final RegExp _lcMainRe =
      RegExp(r'LC\s*-?\s*Main', caseSensitive: false);
  static final RegExp _domesticAnimeRe = RegExp(r'国产|国漫|大陆');
  static final RegExp _movieAnimeRe = RegExp(r'电影|剧场版');

  /// Restores Lanerc's substituted Base64 alphabet in a single O(N) pass
  /// (1->9, 5->1, 9->5, /->+, -->/) with zero intermediate string copies.
  static String restoreLanercAlphabet(String value) {
    final len = value.length;
    if (len == 0) return value;
    final out = List<int>.filled(len, 0, growable: false);
    for (var i = 0; i < len; i++) {
      final cu = value.codeUnitAt(i);
      out[i] = switch (cu) {
        0x31 /* 1 */ => 0x39 /* 9 */,
        0x35 /* 5 */ => 0x31 /* 1 */,
        0x39 /* 9 */ => 0x35 /* 5 */,
        0x2F /* / */ => 0x2B /* + */,
        0x2D /* - */ => 0x2F /* / */,
        _ => cu,
      };
    }
    return String.fromCharCodes(out);
  }

  static dynamic decryptPayload(String value, {String keyStr = apiKey}) {
    final clean = value.contains(_wsRe) ? value.replaceAll(_wsRe, '') : value;
    final restored = restoreLanercAlphabet(clean);
    final plain = DanmakuCodec.aesEcbDecryptBase64(restored, keyStr);
    if (plain == null) return null;
    try {
      return jsonDecode(plain);
    } catch (_) {
      return null;
    }
  }

  static String decryptDohText(String value, {String keyStr = dohKey}) {
    final clean = value
        .replaceAll(_outerQuotesRe, '')
        .replaceAll(_quotedGapRe, '')
        .replaceAll(_nonB64Re, '');
    if (clean.isEmpty) return '';
    return DanmakuCodec.aesEcbDecryptBase64(clean, keyStr) ?? '';
  }

  static String normalizeHost(String raw) {
    var h = raw.trim().replaceAll(_outerQuotesRe, '');
    if (h.isEmpty) return '';
    if (!_httpSchemeRe.hasMatch(h)) {
      h = 'https://${h.replaceFirst(_leadingSlashesRe, '')}';
    }
    return h.endsWith('/') ? h : '$h/';
  }

  String _signedPath(String path) {
    final clean = path.replaceFirst(_leadingSlashesRe, '');
    final sec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final nonce = List.generate(6, (_) => chars[_rng.nextInt(chars.length)]).join();
    final sig = DanmakuCodec.md5Hex('/$clean@$sec@$nonce@$signSecret');
    final sep = clean.contains('?') ? '&' : '?';
    return '$clean${sep}sign=$sec-$nonce-$sig';
  }

  Future<bool> _probeHost(String host, BuiltInDanmakuContext ctx) async {
    try {
      final sec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final sig = DanmakuCodec.md5Hex('/app/health@$sec@$signSecret');
      final data = await ctx.getJson(
        '${host}app/health?sign=$sig',
        headers: _headers,
        timeout: const Duration(seconds: 4),
      );
      if (data is! Map) return false;
      final status = data['status'];
      final code = int.tryParse((data['code'] ?? '').toString());
      return status == true ||
          status?.toString().toLowerCase() == 'true' ||
          code == 0 ||
          code == 200 ||
          code == 201;
    } catch (_) {
      return false;
    }
  }

  Future<String> _getApiHost(BuiltInDanmakuContext ctx, {bool refresh = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!refresh && _cachedHost.isNotEmpty && now < _hostExpireMs) {
      return _cachedHost;
    }
    for (final resolver in _dohResolvers) {
      for (final name in _dohNames) {
        try {
          final data = await ctx.getJson(
            '${resolver}resolve?name=${Uri.encodeQueryComponent(name)}&type=TXT',
            headers: const {'Accept': 'application/dns-json'},
            timeout: const Duration(seconds: 4),
          );
          final ans = data is Map ? data['Answer'] : null;
          final list = ans is List ? ans : (ans != null ? [ans] : const []);
          for (final a in list) {
            if (a is! Map) continue;
            final host = normalizeHost(decryptDohText((a['data'] ?? '').toString()));
            if (host.isNotEmpty && await _probeHost(host, ctx)) {
              _cachedHost = host;
              _hostExpireMs = now + 600000;
              return host;
            }
          }
        } catch (_) {}
      }
    }
    for (final fallback in _fallbackHosts) {
      final host = normalizeHost(fallback);
      if (host.isNotEmpty && await _probeHost(host, ctx)) {
        _cachedHost = host;
        _hostExpireMs = now + 600000;
        return host;
      }
    }
    return '';
  }

  Future<dynamic> _requestJson(String path, BuiltInDanmakuContext ctx) async {
    Future<dynamic> runAt(String host) async {
      final raw = await ctx.getJson(
        '$host${_signedPath(path)}',
        headers: _headers,
        timeout: const Duration(seconds: 8),
      );
      dynamic decoded = raw;
      if (raw is Map &&
          int.tryParse((raw['code'] ?? '').toString()) == 201 &&
          raw['data'] is String) {
        decoded = decryptPayload(raw['data'] as String);
      }
      if (decoded is! Map) return null;
      final code = int.tryParse((decoded['code'] ?? '').toString());
      if (code != null && code >= 400) return null;
      dynamic cur = decoded;
      for (var i = 0; i < 4; i++) {
        if (cur is Map && cur.containsKey('data')) {
          cur = cur['data'];
        } else {
          break;
        }
      }
      return cur;
    }

    var host = await _getApiHost(ctx);
    if (host.isEmpty) return null;
    try {
      final res = await runAt(host);
      if (res != null) return res;
    } catch (_) {}
    host = await _getApiHost(ctx, refresh: true);
    if (host.isEmpty) return null;
    try {
      return await runAt(host);
    } catch (_) {
      return null;
    }
  }

  List<BuiltInEpisodeLink> _extractEpisodes(String vodId, dynamic detail) {
    if (detail is! Map) return const [];
    final lines = detail['video_play_list'];
    if (lines is! List || lines.isEmpty) return const [];
    final lineMaps = lines.whereType<Map>().toList()
      ..sort(
        (a, b) => (int.tryParse((a['sort'] ?? '0').toString()) ?? 0)
            .compareTo(int.tryParse((b['sort'] ?? '0').toString()) ?? 0),
      );
    final chosen = lineMaps.firstWhere(
      (l) => _lcMainRe.hasMatch((l['name'] ?? l['title'] ?? '').toString()),
      orElse: () => lineMaps.first,
    );
    final rawVideo = chosen['video'];
    List<dynamic> epItems = const [];
    if (rawVideo is List) {
      epItems = rawVideo;
    } else if (rawVideo is String && rawVideo.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawVideo);
        if (decoded is List) {
          epItems = decoded;
        } else {
          epItems = rawVideo.split('#');
        }
      } catch (_) {
        epItems = rawVideo.split('#');
      }
    }

    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < epItems.length; i++) {
      final raw = epItems[i];
      String title;
      if (raw is Map) {
        title = (raw['title'] ?? raw['name'] ?? '第${i + 1}集').toString().trim();
      } else {
        final s = raw.toString().trim();
        if (s.isEmpty) continue;
        title = s.split(r'$').first.trim();
        if (title.isEmpty) title = '第${i + 1}集';
      }
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: vodId,
          index: i,
          title: '【lanerc】 $title',
          url: 'lanerc:$vodId:$i',
          platform: key,
          sort: '${i + 1}',
        ),
      );
    }
    return links;
  }

  Future<List<BuiltInEpisodeLink>> _fetchEpisodesForId(
    String vodId,
    BuiltInDanmakuContext ctx,
  ) async {
    dynamic detail = await _requestJson('app/v2/vod/${Uri.encodeComponent(vodId)}', ctx);
    if (detail is! Map || detail['video_play_list'] is! List) {
      detail = await _requestJson('app/getvod/${Uri.encodeComponent(vodId)}', ctx);
    }
    return _extractEpisodes(vodId, detail);
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword);
    if (cleanKw.isEmpty) return const [];

    final data = await _requestJson(
      'app/vod/search?keyword=${Uri.encodeQueryComponent(cleanKw)}',
      ctx,
    );
    final rawItems = (data is Map && data['search_vods'] is List)
        ? data['search_vods'] as List
        : (data is List ? data : const []);
    if (rawItems.isEmpty) return const [];

    final matched = rawItems.whereType<Map>().where((item) {
      final name = (item['vod_name'] ?? item['name'] ?? '').toString();
      return DanmakuSourceHelpers.titleMatches(
        name,
        cleanKw,
        targetSeason: targetSeason,
      );
    }).take(6).toList();

    final entries = await DanmakuSourceHelpers.runBatched<Map, BuiltInAnimeEntry?>(
      matched,
      (item) async {
        final id = (item['id'] ?? item['vod_id'] ?? '').toString().trim();
        final name = (item['vod_name'] ?? item['name'] ?? '').toString().trim();
        if (id.isEmpty || name.isEmpty) return null;
        final links = await _fetchEpisodesForId(id, ctx);
        if (links.isEmpty) return null;

        final year = (item['vod_year'] ?? '').toString().trim();
        final rawType =
            (item['vod_class'] ?? item['type_name'] ?? '').toString();
        final type = _domesticAnimeRe.hasMatch(rawType)
            ? '国漫'
            : (_movieAnimeRe.hasMatch(rawType) ? '动画电影' : '日漫');
        final animeId = int.tryParse(id) ?? DanmakuCodec.stableNumericId('lanerc:$id');
        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle: '$name(${year.isNotEmpty ? year : 'N/A'})【$type】from lanerc',
            type: type,
            typeDescription: type,
            imageUrl: (item['vod_pic'] ?? item['pic'] ?? '').toString(),
            startDate: DanmakuCodec.generateValidStartDate(year),
            episodeCount: links.length,
            source: key,
            bangumiId: id,
          ),
          episodes: links,
        );
      },
      maxConcurrent: 3,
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
  }) =>
      _fetchEpisodesForId(bangumiId, ctx);

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    var raw = episodeUrlOrId.trim();
    if (raw.startsWith('lanerc:')) raw = raw.substring('lanerc:'.length);
    final sep = raw.lastIndexOf(':');
    final contentId = sep >= 0 ? raw.substring(0, sep) : raw;
    final epIdx = sep >= 0 ? (int.tryParse(raw.substring(sep + 1)) ?? 0) : 0;
    if (contentId.isEmpty) return const [];

    final data = await _requestJson(
      'app/chat/barragev2?vid=${Uri.encodeQueryComponent(contentId)}&vod=${epIdx + 1}',
      ctx,
    );
    if (data is! Map) return const [];
    final merged = [
      if (data['old_barrages'] is List) ...(data['old_barrages'] as List),
      if (data['new_barrages'] is List) ...(data['new_barrages'] as List),
    ];
    if (merged.isEmpty) return const [];

    const modeMap = {0: 1, 1: 5, 2: 4};
    final comments = <DanmakuComment>[];
    for (final item in merged) {
      if (item is! Map) continue;
      final text = (item['content'] ?? '').toString().trim();
      final sec = (item['second'] is num)
          ? (item['second'] as num).toDouble()
          : double.tryParse((item['second'] ?? '').toString());
      if (text.isEmpty || sec == null || sec < 0) continue;
      final pos = int.tryParse((item['position'] ?? '0').toString()) ?? 0;
      final color = DanmakuCodec.hexColorToInt(item['bcolor']?.toString());
      final cid = int.tryParse((item['id'] ?? '0').toString()) ?? 0;
      comments.add(
        DanmakuSourceHelpers.buildComment(
          timeSec: sec,
          text: text,
          mode: modeMap[pos] ?? 1,
          colorRgb: color,
          sourceTag: 'lanerc',
          cid: cid,
        ),
      );
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(comments);
  }
}

// =============================================================================
// 5. 5dm (5dm.dev HTML search + moe-player-config + WP REST danmu)
// =============================================================================

class FiveDmDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => '5dm';

  @override
  String get displayName => '5dm';

  static const String _baseUrl = 'https://www.5dm.dev';
  static const String _placeholder = '文明追番，请勿剧透！';

  static const Map<String, String> _headers = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9',
  };

  static final RegExp _playerConfigRe = RegExp(
    r'''<script[^>]*id=["']moe-player-config["'][^>]*>([\s\S]*?)</script>''',
    caseSensitive: false,
  );
  static final RegExp _sourceRowRe = RegExp(
    r'''<tr[^>]*data-source-row=["'](\d+)["'][^>]*>([\s\S]*?)</tr>''',
    caseSensitive: false,
  );
  static final RegExp _anchorTagRe =
      RegExp(r'<a\b([^>]*)>([\s\S]*?)</a>', caseSensitive: false);
  static final RegExp _multilinkBtnRe =
      RegExp(r'''class=["'][^"']*multilink-btn''', caseSensitive: false);
  static final RegExp _hrefAttrRe =
      RegExp(r'''\bhref=["']([^"']+)["']''', caseSensitive: false);
  static final RegExp _titleAttrRe =
      RegExp(r'''\btitle=["']([^"']*)["']''', caseSensitive: false);
  static final RegExp _anyTagRe = RegExp(r'<[^>]*>');
  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _cfBlockedRe = RegExp(
    r'Attention Required|cf-error-details|Sorry, you have been blocked',
    caseSensitive: false,
  );
  static final RegExp _animeCardRe = RegExp(
    r'''<article[^>]*class=["'][^"']*anime-card[^"']*["'][^>]*>([\s\S]*?)</article>''',
    caseSensitive: false,
  );
  static final RegExp _cardHrefRe =
      RegExp(r'''<a[^>]*href=["']([^"']+)["']''', caseSensitive: false);
  static final RegExp _dvIdRe = RegExp(r'/dv(\d+)', caseSensitive: false);
  static final RegExp _h3TitleAttrRe =
      RegExp(r'''<h3[^>]*title=["']([^"']+)["']''', caseSensitive: false);
  static final RegExp _h3InnerRe =
      RegExp(r'<h3[^>]*>([\s\S]*?)</h3>', caseSensitive: false);
  static final RegExp _cardImgRe = RegExp(
    r'''<img[^>]*(?:src|data-src)=["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final RegExp _yearCnRe = RegExp(r'((?:19|20)\d{2})年');
  static final RegExp _timeDateTimeRe = RegExp(
    r'''<time[^>]*datetime=["']((?:19|20)\d{2})-''',
    caseSensitive: false,
  );
  static final RegExp _fiveDmUrlRe =
      RegExp(r'5dm\.dev/[^?#]*/dv(\d+)', caseSensitive: false);
  static final RegExp _fiveDmPrefixRe =
      RegExp(r'^5dm:', caseSensitive: false);
  static final RegExp _dvPrefixRe = RegExp(r'^dv', caseSensitive: false);
  static final RegExp _digitsOnlyRe = RegExp(r'^\d+$');

  Map<String, dynamic>? _parsePlayerConfig(String html) {
    final m = _playerConfigRe.firstMatch(html);
    if (m == null) return null;
    try {
      final cfg = jsonDecode(m.group(1)!);
      if (cfg is! Map) return null;
      final id = int.tryParse((cfg['id'] ?? '').toString());
      final line = int.tryParse((cfg['line'] ?? '').toString());
      final ep = int.tryParse((cfg['episode'] ?? '').toString());
      final rest = DanmakuCodec.decodeHtmlEntities((cfg['rest'] ?? '').toString());
      if (id == null || line == null || ep == null || rest.isEmpty) return null;
      return {
        ...Map<String, dynamic>.from(cfg),
        'id': '$id',
        'line': line,
        'episode': ep,
        'rest': rest,
      };
    } catch (_) {
      return null;
    }
  }

  List<BuiltInEpisodeLink> _parseEpisodesFromHtml(
    String html,
    Map<String, dynamic> config,
  ) {
    final dv = config['id'].toString();
    final line = config['line'] as int;
    final lineStr = '$line';
    var row = '';
    for (final m in _sourceRowRe.allMatches(html)) {
      if (m.group(1) == lineStr) {
        row = m.group(2) ?? '';
        break;
      }
    }
    final eps = <({int line, int link, String title})>[];
    final seen = <String>{};

    for (final m in _anchorTagRe.allMatches(row)) {
      final attrs = m.group(1) ?? '';
      if (!_multilinkBtnRe.hasMatch(attrs)) {
        continue;
      }
      final href = DanmakuCodec.decodeHtmlEntities(
        _hrefAttrRe.firstMatch(attrs)?.group(1) ?? '',
      );
      if (href.isEmpty) continue;
      final uri =
          Uri.tryParse(href.startsWith('http') ? href : '$_baseUrl$href');
      if (uri == null) continue;
      final epLine = int.tryParse(uri.queryParameters['line'] ?? '') ?? line;
      final linkNo = int.tryParse(uri.queryParameters['link'] ?? '');
      if (linkNo == null || !seen.add('$epLine:$linkNo')) continue;
      final rawTitle =
          _titleAttrRe.firstMatch(attrs)?.group(1) ?? (m.group(2) ?? '');
      final cleanTitle = DanmakuCodec.decodeHtmlEntities(
        rawTitle.replaceAll(_anyTagRe, ' '),
      ).replaceAll(_wsRe, ' ').trim();
      eps.add((
        line: epLine,
        link: linkNo,
        title: cleanTitle.isNotEmpty ? cleanTitle : '第$linkNo集',
      ));
    }

    if (eps.isEmpty && config['episodeTitle'] != null) {
      eps.add((
        line: line,
        link: config['episode'] as int,
        title: config['episodeTitle'].toString(),
      ));
    }
    eps.sort((a, b) => a.link.compareTo(b.link));
    return [
      for (var i = 0; i < eps.length; i++)
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: dv,
          index: i,
          title: '【5dm】 ${eps[i].title}',
          url: '5dm:$dv:${eps[i].line}:${eps[i].link}',
          platform: key,
          sort: '${eps[i].link}',
        ),
    ];
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword);
    if (cleanKw.isEmpty) return const [];

    try {
      final html = await ctx.getText(
        '$_baseUrl/?cat=-1,4,3,11&s=${Uri.encodeQueryComponent(cleanKw)}&sort=date',
        headers: _headers,
        timeout: const Duration(seconds: 10),
      );
      if (_cfBlockedRe.hasMatch(html)) {
        return const [];
      }

      final cards = <({String dv, String name, String imageUrl})>[];
      final seen = <String>{};
      for (final cm in _animeCardRe.allMatches(html)) {
        final card = cm.group(1) ?? '';
        final href = _cardHrefRe.firstMatch(card)?.group(1) ?? '';
        final dv = _dvIdRe.firstMatch(href)?.group(1);
        if (dv == null || !seen.add(dv)) continue;
        final rawName = _h3TitleAttrRe.firstMatch(card)?.group(1) ??
            _h3InnerRe.firstMatch(card)?.group(1) ??
            '';
        final name = DanmakuCodec.decodeHtmlEntities(
          rawName.replaceAll(_anyTagRe, ' '),
        ).replaceAll(_wsRe, ' ').trim();
        if (name.isEmpty) continue;
        if (!DanmakuSourceHelpers.titleMatches(
          name,
          cleanKw,
          targetSeason: targetSeason,
        )) {
          continue;
        }
        final img = DanmakuCodec.decodeHtmlEntities(
          _cardImgRe.firstMatch(card)?.group(1) ?? '',
        );
        cards.add((dv: dv, name: name, imageUrl: img));
      }
      if (cards.isEmpty) return const [];

      final entries = await DanmakuSourceHelpers.runBatched(
        cards.take(6).toList(),
        (card) async {
          final pageHtml = await ctx.getText(
            '$_baseUrl/end/dv${card.dv}?line=1&link=1',
            headers: _headers,
            timeout: const Duration(seconds: 10),
          );
          final cfg = _parsePlayerConfig(pageHtml);
          if (cfg == null) return null;
          final links = _parseEpisodesFromHtml(pageHtml, cfg);
          if (links.isEmpty) return null;
          final yearMatch = _yearCnRe.firstMatch(pageHtml) ??
              _timeDateTimeRe.firstMatch(pageHtml);
          final year = yearMatch?.group(1) ?? '';
          final animeId = int.tryParse(card.dv) ?? DanmakuCodec.stableNumericId('5dm:${card.dv}');
          return BuiltInAnimeEntry(
            anime: DanmakuAnime(
              animeId: animeId,
              animeTitle: '${card.name}(${year.isNotEmpty ? year : 'N/A'})【日漫】from 5dm',
              type: '日漫',
              typeDescription: '日漫',
              imageUrl: card.imageUrl,
              startDate: DanmakuCodec.generateValidStartDate(year),
              episodeCount: links.length,
              source: key,
              bangumiId: card.dv,
            ),
            episodes: links,
          );
        },
        maxConcurrent: 3,
      );

      return DanmakuSourceHelpers.sortByYearDescending(
        entries.whereType<BuiltInAnimeEntry>().toList(),
      );
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    try {
      final html = await ctx.getText(
        '$_baseUrl/end/dv$bangumiId?line=1&link=1',
        headers: _headers,
        timeout: const Duration(seconds: 10),
      );
      final cfg = _parsePlayerConfig(html);
      if (cfg == null) return const [];
      return _parseEpisodesFromHtml(html, cfg);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final raw = episodeUrlOrId.trim();
    String? dv;
    var line = 1;
    var link = 1;
    final urlMatch = _fiveDmUrlRe.firstMatch(raw);
    if (urlMatch != null) {
      dv = urlMatch.group(1);
      final uri = Uri.tryParse(raw);
      line = int.tryParse(uri?.queryParameters['line'] ?? '') ?? 1;
      link = int.tryParse(uri?.queryParameters['link'] ?? '') ?? 1;
    } else {
      final parts = raw.replaceFirst(_fiveDmPrefixRe, '').split(':');
      dv = parts.first.replaceFirst(_dvPrefixRe, '');
      if (parts.length > 1) line = int.tryParse(parts[1]) ?? 1;
      if (parts.length > 2) link = int.tryParse(parts[2]) ?? 1;
    }
    if (dv == null || !_digitsOnlyRe.hasMatch(dv)) return const [];

    try {
      final pageUrl = '$_baseUrl/end/dv$dv?line=$line&link=$link';
      final html = await ctx.getText(pageUrl, headers: _headers, timeout: const Duration(seconds: 10));
      final cfg = _parsePlayerConfig(html);
      if (cfg == null) return const [];
      final restUrl = '${cfg['rest']}?line=${cfg['line']}&episode=${cfg['episode']}';
      final headers = <String, String>{
        ..._headers,
        'Accept': 'application/json',
        'Referer': pageUrl,
        if (cfg['nonce'] != null) 'X-WP-Nonce': cfg['nonce'].toString(),
      };
      final payload = await ctx.getJson(restUrl, headers: headers, timeout: const Duration(seconds: 10));
      if (payload is! Map) return const [];
      final list = payload['data'] is List
          ? payload['data'] as List
          : (payload['records'] is List ? payload['records'] as List : const []);
      final comments = <DanmakuComment>[];
      for (final item in list) {
        double? sec;
        dynamic type;
        dynamic color;
        String text = '';
        if (item is List && item.length >= 5) {
          sec = double.tryParse(item[0].toString());
          type = item[1];
          color = item[2];
          text = item[4].toString().trim();
        } else if (item is Map) {
          sec = double.tryParse((item['time'] ?? item['progress'] ?? '').toString());
          type = item['type'] ?? item['position'];
          color = item['color'] ?? item['bcolor'];
          text = (item['text'] ?? item['content'] ?? '').toString().trim();
        }
        if (sec == null || sec < 0 || text.isEmpty || text == _placeholder) continue;
        final tKey = type?.toString().toLowerCase() ?? '0';
        final mode = (tKey == '1' || tKey == 'top')
            ? 5
            : ((tKey == '2' || tKey == 'bottom') ? 4 : 1);
        final rgb = DanmakuCodec.hexColorToInt(color?.toString());
        comments.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: sec,
            text: text,
            mode: mode,
            colorRgb: rgb,
            sourceTag: '5dm',
          ),
        );
      }
      return await DanmakuSourceHelpers.dedupAndSortAsync(comments);
    } catch (_) {
      return const [];
    }
  }
}
