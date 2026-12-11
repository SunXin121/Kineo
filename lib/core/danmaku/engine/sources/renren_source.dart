import 'dart:math' as math;

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

/// Built-in Renren Video (人人视频) Danmaku source.
///
/// Implements the 4-tier failover chain (WIN -> TV -> MAC -> WEB for search,
/// WEB -> TV -> MAC -> WIN for detail, TV -> MAC -> WIN -> WEB for danmu),
/// including TV cross-gateway MD5 signing, WEB HMAC-SHA256 signing,
/// AES-128-ECB auto-decoding, and pre-roll ad duration time-offset compensation.
class RenrenDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'renren';

  @override
  String get displayName => '人人视频';

  static const String _tvSecretKey = 'cf65GPholnICgyw1xbrpA79XVkizOdMq';
  static const String _webSignSecret = 'ES513W0B1CsdUrR13Qk5EgDAKPeeKZY';

  static const String _tvHost = 'api.gorafie.com';
  static const String _tvDanmuHost = 'static-dm.qwdjapp.com';
  static const String _tvVersion = '1.2.2';
  static const String _tvUa = 'okhttp/3.12.13';
  static const String _tvClientType = 'android_qwtv_RRSP';
  static const String _tvPkt = 'rrmj';

  static const String _macHost = 'api.cluuid.cn';
  static const String _macDanmuHost = 'static-dm.lequkeji.com';
  static const String _macVersion = '1.2.3';
  static const String _macUa =
      '%E4%BA%BA%E4%BA%BA%E8%A7%86%E9%A2%91%20for%20Mac/1.0 CFNetwork/3860.600.21 Darwin/25.5.0';
  static const String _macClientType = 'mac_rrsp';

  static const String _winHost = 'api.pleasfun.com';
  static const String _winDanmuHost = 'static-dm.lequkeji.com';
  static const String _winVersion = '1.24.2';
  static const String _winUa = 'Boost.Beast/351';
  static const String _winClientType = 'win_rrsp_gw';

  static const String _webHost = 'api.rrmj.plus';
  static const String _webDanmuHost = 'static-dm.rrmj.plus';

  static final RegExp _htmlTagRe = RegExp(r'<[^>]+>');

  final math.Random _rng = math.Random();
  String? _cachedAliId;
  int _requestCount = 0;
  int _rotationThreshold = 45;

  String _searchTier = 'WIN';
  String _detailTier = 'WEB';
  String _danmuTier = 'TV';

  String _randomFrom(String chars, int len) {
    final buf = StringBuffer();
    for (var i = 0; i < len; i++) {
      buf.write(chars[_rng.nextInt(chars.length)]);
    }
    return buf.toString();
  }

  String _getAliId({bool batchMode = false}) {
    if (_cachedAliId == null || (!batchMode && _requestCount >= _rotationThreshold)) {
      const b64Chars =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      _cachedAliId = 'aY${_randomFrom(b64Chars, 22)}';
      _requestCount = 0;
      _rotationThreshold = 30 + _rng.nextInt(31);
    }
    if (!batchMode) _requestCount++;
    return _cachedAliId!;
  }

  String _generateMacAliId() {
    const hex = '0123456789ABCDEF';
    String seg(int n) => _randomFrom(hex, n);
    final y = ['8', '9', 'A', 'B'][_rng.nextInt(4)];
    return '${seg(8)}-${seg(4)}-4${seg(3)}-$y${seg(3)}-${seg(12)}';
  }

  String _generateWinAliId() => _randomFrom('0123456789ABCDEF', 32);

  String _generateWebDeviceId() =>
      _randomFrom('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ', 12);

  String _normalizeCoverUrl(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return '';
    final uri = Uri.tryParse(s);
    if (uri != null && uri.host == 'img.bwcgee.cn') {
      return uri.replace(host: 'img.duoduoshipin.vip').toString();
    }
    return s;
  }

  Map<String, String> _tvHeaders(int timestamp, String sign, {bool batch = false}) {
    return {
      'clientVersion': _tvVersion,
      'p': 'Android',
      'deviceid': 'tWEtIN7JG2DTDkBBigvj6A%3D%3D',
      'token': '',
      'aliid': _getAliId(batchMode: batch),
      'umid': '',
      'clienttype': _tvClientType,
      'pkt': _tvPkt,
      't': '$timestamp',
      'sign': sign,
      'isAgree': '1',
      'et': '2',
      'User-Agent': _tvUa,
    };
  }

  Map<String, String> _macHeaders() => {
        'aliId': _generateMacAliId(),
        'ct': _macClientType,
        'cv': _macVersion,
        'token': '',
        'Accept': '*/*',
        'Accept-Language': 'zh-CN,zh-Hans;q=0.9',
        'User-Agent': _macUa,
      };

  Map<String, String> _winHeaders() => {
        'aliId': _generateWinAliId(),
        'ct': _winClientType,
        'cv': _winVersion,
        'token': '',
        'Content-Type': 'application/json',
        'User-Agent': _winUa,
      };

  Map<String, String> _webSignedHeaders(
    String method,
    String url,
    Map<String, dynamic> params,
  ) {
    final deviceId = _generateWebDeviceId();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final pathname = Uri.parse(url).path;
    final qs = DanmakuCodec.sortedQueryString(params);
    final signStr =
        '${method.toUpperCase()}\naliId:$deviceId\nct:web_pc\ncv:1.0.0\nt:$nowMs\n$pathname?$qs';
    final xCaSign = DanmakuCodec.hmacSha256Base64(_webSignSecret, signStr);
    return {
      'clientVersion': '1.0.0',
      'deviceId': deviceId,
      'clientType': 'web_pc',
      't': '$nowMs',
      'aliId': deviceId,
      'umid': deviceId,
      'token': '',
      'cv': '1.0.0',
      'ct': 'web_pc',
      'uet': '9',
      'x-ca-sign': xCaSign,
      'Accept': 'application/json',
      'User-Agent': 'Mozilla/5.0',
      'Origin': 'https://rrsp.com.cn',
      'Referer': 'https://rrsp.com.cn/',
    };
  }

  Map<String, dynamic> _parseSearchItem(Map<String, dynamic> item) {
    final aliases = <String>[];
    final seenAliases = <String>{};
    final highlights = item['highlights'];
    if (highlights is Map) {
      final rawAlias = (highlights['alias'] ?? '').toString();
      if (rawAlias.isNotEmpty) {
        for (final part in rawAlias.split(',')) {
          final clean = part.replaceAll(_htmlTagRe, '').trim();
          if (clean.isNotEmpty && seenAliases.add(clean)) aliases.add(clean);
        }
      }
      final orig = (highlights['original_name'] ?? '')
          .toString()
          .replaceAll(_htmlTagRe, '')
          .trim();
      if (orig.isNotEmpty && seenAliases.add(orig)) aliases.add(orig);
    }
    final rawTitle = (item['title'] ?? item['alias'] ?? item['name'] ?? '')
        .toString()
        .replaceAll(_htmlTagRe, '')
        .replaceAll(':', '：')
        .trim();
    return {
      'mediaId': (item['id'] ?? '').toString(),
      'title': rawTitle,
      'aliases': aliases,
      'type': (item['classify'] ?? item['cat'] ?? 'Renren').toString(),
      'year': item['year']?.toString() ?? '',
      'imageUrl': _normalizeCoverUrl(
        item['cover'] ?? item['coverUrl'] ?? item['cover3'] ?? '',
      ),
    };
  }

  Future<List<Map<String, dynamic>>?> _searchWin(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final params = {'keywords': keyword, 'searchAfter': '', 'size': 30};
      final qs = DanmakuCodec.sortedQueryString(params);
      final data = await ctx.getJson(
        'https://$_winHost/search/comprehensive/precise-mixed?$qs',
        headers: _winHeaders(),
        timeout: const Duration(seconds: 5),
      );
      if (data is! Map || data['code']?.toString() != '0000') return null;
      final d = data['data'];
      if (d is! Map) return const [];
      final out = <Map<String, dynamic>>[];
      void addList(dynamic list) {
        if (list is! List) return;
        for (final item in list) {
          if (item is Map) {
            final parsed = _parseSearchItem(Map<String, dynamic>.from(item));
            if ((parsed['mediaId'] as String).isNotEmpty &&
                (parsed['title'] as String).isNotEmpty) {
              out.add(parsed);
            }
          }
        }
      }

      addList(d['seasonList']);
      addList(d['fuzzySeasonList']);
      final seriesList = d['seriesList'];
      if (seriesList is List) {
        for (final s in seriesList) {
          if (s is Map) addList(s['seasonList']);
        }
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>?> _searchTv(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      const path = '/qwtv/search';
      final params = <String, dynamic>{
        'searchWord': keyword,
        'num': 30,
        'searchNext': '',
        'well': 'match',
      };
      final sign = DanmakuCodec.renrenGenerateSign(path, ts, params, _tvSecretKey);
      final qs = DanmakuCodec.buildQueryString(params);
      final data = await ctx.getJson(
        'https://$_tvHost$path?$qs',
        headers: _tvHeaders(ts, sign),
        timeout: const Duration(seconds: 5),
      );
      if (data is! Map || data['code']?.toString() != '0000') return null;
      final list = data['data'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((e) => _parseSearchItem(Map<String, dynamic>.from(e)))
          .where((e) =>
              (e['mediaId'] as String).isNotEmpty &&
              (e['title'] as String).isNotEmpty)
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>?> _searchMac(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final params = {
        'keywords': keyword,
        'order': 'match',
        'search_after': '',
        'size': 20,
      };
      final qs = DanmakuCodec.sortedQueryString(params);
      final data = await ctx.getJson(
        'https://$_macHost/search/v5/season?$qs',
        headers: _macHeaders(),
        timeout: const Duration(seconds: 5),
      );
      if (data is! Map || data['code']?.toString() != '0000') return null;
      final list = data['data'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((e) => _parseSearchItem(Map<String, dynamic>.from(e)))
          .where((e) =>
              (e['mediaId'] as String).isNotEmpty &&
              (e['title'] as String).isNotEmpty)
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>?> _searchWeb(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      const baseUrl = 'https://$_webHost/m-station/search/drama';
      final params = <String, dynamic>{
        'keywords': keyword,
        'size': 20,
        'order': 'match',
        'search_after': '',
        'isExecuteVipActivity': true,
      };
      final headers = _webSignedHeaders('GET', baseUrl, params);
      final qs = DanmakuCodec.sortedQueryString(params);
      final text = await ctx.getText(
        '$baseUrl?$qs',
        headers: headers,
        timeout: const Duration(seconds: 5),
      );
      if (text.trim().isEmpty) return null;
      final decoded = DanmakuCodec.renrenAutoDecode(text);
      final dataMap = decoded is Map ? decoded['data'] : null;
      final list = dataMap is Map ? dataMap['searchDramaList'] : null;
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((e) => _parseSearchItem(Map<String, dynamic>.from(e)))
          .where((e) =>
              (e['mediaId'] as String).isNotEmpty &&
              (e['title'] as String).isNotEmpty)
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> _searchAllTiers(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    const tiers = ['WIN', 'TV', 'MAC', 'WEB'];
    var startIdx = tiers.indexOf(_searchTier);
    if (startIdx < 0) startIdx = 0;

    for (var offset = 0; offset < tiers.length; offset++) {
      final tier = tiers[(startIdx + offset) % tiers.length];
      final res = switch (tier) {
        'WIN' => await _searchWin(keyword, ctx),
        'TV' => await _searchTv(keyword, ctx),
        'MAC' => await _searchMac(keyword, ctx),
        _ => await _searchWeb(keyword, ctx),
      };
      if (res != null) {
        _searchTier = tier;
        return res;
      }
    }
    _searchTier = 'WIN';
    return const [];
  }

  Future<Map<String, dynamic>?> _fetchGatewayDetail(
    String host,
    String dramaId,
    String episodeSid,
    BuiltInDanmakuContext ctx, {
    bool batch = false,
  }) async {
    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      const path = '/qwtv/drama/details';
      final params = <String, dynamic>{
        'isAgeLimit': 'false',
        'seriesId': dramaId,
        'episodeId': episodeSid,
        'clarity': 'HD',
        'caption': '0',
        'hevcOpen': '1',
      };
      final sign = DanmakuCodec.renrenGenerateSign(path, ts, params, _tvSecretKey);
      final qs = DanmakuCodec.buildQueryString(params);
      final data = await ctx.getJson(
        'https://$host$path?$qs',
        headers: _tvHeaders(ts, sign, batch: batch),
        timeout: const Duration(seconds: 5),
      );
      if (data is! Map) return null;
      final msg = (data['msg'] ?? data['message'] ?? '').toString();
      if (msg.contains('该剧暂不可播')) return null;
      if (data['code']?.toString() != '0000') return null;
      final inner = data['data'];
      if (inner is! Map) return null;
      final epList = inner['episodeList'];
      if (epList is! List || epList.isEmpty) {
        final status = (inner['dramaInfo']?['playStatus'] ?? '').toString();
        if (status.contains('即将开播')) {
          return Map<String, dynamic>.from(inner)..['episodeList'] = const [];
        }
        return null;
      }
      return Map<String, dynamic>.from(inner);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _fetchWebDetail(
    String dramaId,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      const baseUrl = 'https://$_webHost/m-station/drama/page';
      final params = <String, dynamic>{
        'hsdrOpen': 0,
        'isAgeLimit': 0,
        'dramaId': dramaId,
        'hevcOpen': 1,
      };
      final headers = _webSignedHeaders('GET', baseUrl, params);
      final qs = DanmakuCodec.sortedQueryString(params);
      final text = await ctx.getText(
        '$baseUrl?$qs',
        headers: headers,
        timeout: const Duration(seconds: 5),
      );
      if (text.trim().isEmpty) return null;
      final decoded = DanmakuCodec.renrenAutoDecode(text);
      if (decoded is Map && decoded['data'] is Map) {
        final inner = Map<String, dynamic>.from(decoded['data'] as Map);
        final epList = inner['episodeList'];
        if (epList is List && epList.isNotEmpty) return inner;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _getDetail(
    String dramaId,
    BuiltInDanmakuContext ctx, {
    String episodeSid = '',
    bool batch = false,
  }) async {
    const tiers = ['WEB', 'TV', 'MAC', 'WIN'];
    var startIdx = tiers.indexOf(_detailTier);
    if (startIdx < 0) startIdx = 0;

    for (var offset = 0; offset < tiers.length; offset++) {
      final tier = tiers[(startIdx + offset) % tiers.length];
      final detail = switch (tier) {
        'WEB' => await _fetchWebDetail(dramaId, ctx),
        'TV' => await _fetchGatewayDetail(_tvHost, dramaId, episodeSid, ctx, batch: batch),
        'MAC' => await _fetchGatewayDetail(_macHost, dramaId, episodeSid, ctx, batch: batch),
        _ => await _fetchGatewayDetail(_winHost, dramaId, episodeSid, ctx, batch: batch),
      };
      if (detail != null) {
        _detailTier = tier;
        return detail;
      }
    }
    _detailTier = 'WEB';
    return null;
  }

  String _resolveDramaType(Map<String, dynamic>? dramaInfo, String fallback) {
    final dType = (dramaInfo?['dramaType'] ?? '').toString();
    final pType = (dramaInfo?['plotType'] ?? '').toString();
    return switch (dType) {
      'TV' => '电视剧',
      'MOVIE' => pType.contains('动画') ? '剧场版' : '电影',
      'COMIC' => '动画',
      'VARIETY' => '综艺',
      'DOCUMENTARY' => '纪录片',
      _ => fallback.isNotEmpty ? fallback : '影视',
    };
  }

  List<BuiltInEpisodeLink> _buildLinksFromDetail(
    String dramaId,
    Map<String, dynamic> detail,
  ) {
    final rawList = detail['episodeList'];
    if (rawList is! List) return const [];
    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < rawList.length; i++) {
      final ep = rawList[i];
      if (ep is! Map) continue;
      final epSid = (ep['sid'] ?? '').toString().trim();
      if (epSid.isEmpty) continue;
      final epNo = int.tryParse((ep['episodeNo'] ?? '').toString()) ?? (i + 1);
      final epTitle = (ep['title'] ?? '').toString().trim().isNotEmpty
          ? ep['title'].toString().trim()
          : '第${epNo.toString().padLeft(2, '0')}集';
      final compositeId = 'renren:$dramaId-$epSid';
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: dramaId,
          index: i,
          title: '【renren】 $epTitle',
          url: compositeId,
          platform: key,
          sort: '$epNo',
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

    final rawList = await _searchAllTiers(cleanKw, ctx);
    if (rawList.isEmpty) return const [];

    final seen = <String>{};
    final matched = <Map<String, dynamic>>[];
    for (final item in rawList) {
      final id = (item['mediaId'] ?? '').toString();
      if (id.isEmpty || !seen.add(id)) continue;
      final title = (item['title'] ?? '').toString();
      final aliases = (item['aliases'] as List?)?.cast<String>() ?? const <String>[];
      final ok = DanmakuSourceHelpers.titleMatches(
            title,
            cleanKw,
            targetSeason: targetSeason,
            threshold: 0.78,
          ) ||
          aliases.any(
            (a) => DanmakuSourceHelpers.titleMatches(
              a,
              cleanKw,
              targetSeason: targetSeason,
              threshold: 0.78,
            ),
          );
      if (ok) matched.add(item);
    }

    if (matched.isEmpty) return const [];

    final limited = matched.take(10).toList();
    final entries = await DanmakuSourceHelpers.runBatched<Map<String, dynamic>, BuiltInAnimeEntry?>(
      limited,
      (item) async {
        final dramaId = item['mediaId'].toString();
        final detail = await _getDetail(dramaId, ctx, batch: true);
        if (detail == null) return null;
        final links = _buildLinksFromDetail(dramaId, detail);
        if (links.isEmpty) return null;

        final dramaInfo = detail['dramaInfo'] is Map
            ? Map<String, dynamic>.from(detail['dramaInfo'] as Map)
            : null;
        final finalYear = (dramaInfo?['year'] ?? item['year'] ?? '').toString().trim();
        final finalType = _resolveDramaType(
          dramaInfo,
          (item['type'] ?? '').toString(),
        );
        final aliasSet = <String>{
          ...((item['aliases'] as List?)?.cast<String>() ?? const []),
        };
        final enName = (dramaInfo?['enName'] ?? '').toString().trim();
        if (enName.isNotEmpty) {
          aliasSet.add(enName);
        }
        final aliases = aliasSet.toList();

        final title = item['title'].toString();
        final animeId = int.tryParse(dramaId) ?? DanmakuCodec.stableNumericId('renren:$dramaId');
        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle: '$title(${finalYear.isNotEmpty ? finalYear : 'N/A'})【$finalType】from renren',
            type: finalType,
            typeDescription: finalType,
            imageUrl: (item['imageUrl'] ?? '').toString(),
            startDate: DanmakuCodec.generateValidStartDate(finalYear),
            episodeCount: links.length,
            source: key,
            bangumiId: dramaId,
          ),
          episodes: links,
          aliases: aliases,
        );
      },
      maxConcurrent: 5,
      isCancelled: () => ctx.cancelled,
    );

    final nonNull = entries.whereType<BuiltInAnimeEntry>().toList();
    return DanmakuSourceHelpers.sortByYearDescending(nonNull);
  }

  @override
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final detail = await _getDetail(bangumiId, ctx);
    if (detail == null) return const [];
    return _buildLinksFromDetail(bangumiId, detail);
  }

  Future<List<dynamic>?> _fetchTierDanmu(
    String tier,
    String realEpisodeId,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      late final String url;
      late final Map<String, String> headers;
      if (tier == 'TV') {
        final ts = DateTime.now().millisecondsSinceEpoch;
        final path = '/v1/produce/danmu/EPISODE/$realEpisodeId';
        final sign = DanmakuCodec.renrenGenerateSign(path, ts, const {}, _tvSecretKey);
        url = 'https://$_tvDanmuHost$path';
        headers = _tvHeaders(ts, sign);
      } else if (tier == 'MAC') {
        url = 'https://$_macDanmuHost/v1/produce/danmu/EPISODE/$realEpisodeId';
        headers = {'User-Agent': _macUa, 'Accept': '*/*'};
      } else if (tier == 'WIN') {
        url = 'https://$_winDanmuHost/v1/produce/danmu/EPISODE/$realEpisodeId';
        headers = {'User-Agent': _winUa};
      } else {
        url = 'https://$_webDanmuHost/v1/produce/danmu/EPISODE/$realEpisodeId';
        headers = {
          'Accept': 'application/json',
          'User-Agent': 'Mozilla/5.0',
          'Origin': 'https://rrsp.com.cn',
          'Referer': 'https://rrsp.com.cn/',
        };
      }

      final resp = await ctx.getRaw(
        url,
        headers: headers,
        timeout: const Duration(seconds: 7),
        validateStatus: (s) => s != null && ((s >= 200 && s < 400) || s == 404),
      );

      if (resp.statusCode == 404) {
        final text = resp.data ?? '';
        if (text.contains('Document not found')) return const [];
        return null;
      }

      final raw = resp.data ?? '';
      if (raw.trim().isEmpty) return null;
      final decoded = DanmakuCodec.renrenAutoDecode(raw);
      if (decoded is List) return decoded;
      if (decoded is Map && decoded['data'] is List) {
        return decoded['data'] as List;
      }
      return const [];
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    var cleanId = episodeUrlOrId.trim();
    if (cleanId.startsWith('renren:')) {
      cleanId = cleanId.substring('renren:'.length);
    }
    var seriesId = '';
    var realEpId = cleanId;
    if (cleanId.contains('-')) {
      final parts = cleanId.split('-');
      seriesId = parts.first;
      realEpId = parts.sublist(1).join('-');
    }
    if (realEpId.isEmpty) return const [];

    // Fetch ad / opening length offset when seriesId is known
    var adDurationMs = 0;
    if (seriesId.isNotEmpty) {
      final detail = await _getDetail(seriesId, ctx, episodeSid: realEpId);
      final watchInfo = detail?['watchInfo'];
      if (watchInfo is Map) {
        final playInfo = watchInfo['m3u8'] ?? watchInfo['tria4kPlayInfo'];
        if (playInfo is Map) {
          final startLen = int.tryParse((playInfo['startingLength'] ?? '').toString()) ?? 0;
          final openLen = int.tryParse((playInfo['openingLength'] ?? '').toString()) ?? 0;
          adDurationMs = startLen > 0 ? startLen : (openLen > 0 ? openLen : 0);
        }
      }
    }

    const tiers = ['TV', 'MAC', 'WIN', 'WEB'];
    var startIdx = tiers.indexOf(_danmuTier);
    if (startIdx < 0) startIdx = 0;

    List<dynamic>? rawList;
    for (var offset = 0; offset < tiers.length; offset++) {
      final tier = tiers[(startIdx + offset) % tiers.length];
      final res = await _fetchTierDanmu(tier, realEpId, ctx);
      if (res != null) {
        _danmuTier = tier;
        rawList = res;
        break;
      }
    }
    if (rawList == null || rawList.isEmpty) return const [];

    final offsetSec = adDurationMs / 1000.0;
    final comments = <DanmakuComment>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final text = (item['d'] ?? item['content'] ?? '').toString().trim();
      final pField = (item['p'] ?? '').toString();
      if (text.isEmpty || pField.isEmpty) continue;
      final parts = pField.split(',');
      final ts = parts.isNotEmpty ? (double.tryParse(parts[0]) ?? 0.0) : 0.0;
      final adjusted = ts - offsetSec;
      if (adjusted < 0) continue;
      final mode = parts.length > 1 ? (int.tryParse(parts[1]) ?? 1) : 1;
      final color = parts.length > 3 ? (int.tryParse(parts[3]) ?? 0xFFFFFF) : 0xFFFFFF;
      final cid = parts.length > 7 ? (int.tryParse(parts[7]) ?? 0) : 0;
      comments.add(
        DanmakuSourceHelpers.buildComment(
          timeSec: adjusted,
          text: text,
          mode: mode,
          colorRgb: color,
          sourceTag: 'renren',
          cid: cid,
        ),
      );
    }

    return DanmakuSourceHelpers.dedupAndSortAsync(comments);
  }
}
