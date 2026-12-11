import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

// =============================================================================
// 1. Maiduidui (埋堆堆 TVB 港剧)
// =============================================================================

class MaiduiduiDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'maiduidui';

  @override
  String get displayName => '埋堆堆';

  static const String _domain = 'https://mob.mddcloud.com.cn';
  static const String _webSearchKey =
      '8a4af424bd714be5b2baacbe3cf5bbbe0131effeb92e99356ef1662884558f28';
  static const String _appPrivateKey =
      'e1be6b4cf4021b3d181170d1879a530a9e4130b69032144d5568abfd6cd6c1c2';

  static const Map<String, String> _appHeaders = {
    'user-agent': 'Mdd/5.8.00 (Android+32+)',
    'Content-Type': 'application/json',
    'version': '5.8.00',
    'Referer': 'mdd',
  };

  static const Map<int, String> _vodTypeMap = {0: '剧集', 1: '电影', 2: '综艺'};
  static final RegExp _mddVodHtmlRe =
      RegExp(r'/video/([a-f0-9]+)\.html', caseSensitive: false);
  static final RegExp _mddUuidQueryRe =
      RegExp(r'[?&]uuid=([a-f0-9]+)', caseSensitive: false);

  Map<String, dynamic> _appPayload(String urlSuffix, Map<String, dynamic> dataBody) {
    final time = DateTime.now().millisecondsSinceEpoch;
    final queryStr = DanmakuCodec.buildQueryString(dataBody, encode: false);
    final rawInput =
        'os:Android|version:5.8.00|action:$urlSuffix|time:$time|appToken:|privateKey:$_appPrivateKey|data:$queryStr&';
    return {
      'channel': '1000',
      'data': dataBody,
      'deviceNum': '853BDD7A1DC011F1C341455071C03AEB',
      'deviceType': 0,
      'jsonSign': 0,
      'os': 'Android',
      'sign': DanmakuCodec.md5Hex(rawInput),
      'sourceVersion': 0,
      'terminalType': 'APP',
      'thirdStatus': 0,
      'time': time,
      'version': '5.8.00',
      'visitorStatus': 0,
    };
  }

  Future<List<Map<String, dynamic>>> _fetchSections(
    String vodUuid,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      const suffix = '/api/vod/listVodSactions.action';
      final data = await ctx.postJson(
        '$_domain$suffix',
        _appPayload(suffix, {'hasIntroduction': 0, 'vodUuid': vodUuid}),
        headers: _appHeaders,
        timeout: const Duration(seconds: 10),
      );
      final list = data is Map ? data['data'] : null;
      if (list is! List) return const [];
      return list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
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
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword);
    if (cleanKw.isEmpty) return const [];

    try {
      final time = DateTime.now().millisecondsSinceEpoch;
      final payload = {
        'time': time,
        'sign': DanmakuCodec.md5Hex(
          'time:$time|privateKey:$_webSearchKey|data:keyWord=$cleanKw&',
        ),
        'data': {'keyWord': cleanKw},
        'reqEncrypt': 0,
        'respEncrypt': 0,
      };
      final data = await ctx.postJson(
        'https://www.mddcloud.com.cn/oweApi/search/searchAllResultNew',
        payload,
        timeout: const Duration(seconds: 10),
      );
      if (data is! Map || data['msgType'] != 0) return const [];
      final groups = data['data']?['searchResultList'];
      if (groups is! List) return const [];

      final rawItems = <Map<String, dynamic>>[];
      for (final g in groups) {
        if (g is! Map || g['resultData'] is! List) continue;
        for (final item in g['resultData'] as List) {
          if (item is! Map) continue;
          final name = (item['name'] ?? '').toString().trim();
          final uuid = (item['uuid'] ?? '').toString().trim();
          final vodType = int.tryParse((item['vodType'] ?? '').toString());
          if (name.isEmpty || uuid.isEmpty || vodType == null) continue;
          if (!_vodTypeMap.containsKey(vodType)) continue;
          if (!DanmakuSourceHelpers.titleMatches(
            name,
            cleanKw,
            targetSeason: targetSeason,
          )) {
            continue;
          }
          rawItems.add({
            'name': name,
            'uuid': uuid,
            'type': _vodTypeMap[vodType]!,
            'year': (item['yearName'] ?? '').toString().trim(),
            'img': (item['downImage'] ?? '').toString(),
          });
        }
      }
      if (rawItems.isEmpty) return const [];

      final entries = await DanmakuSourceHelpers.runBatched<Map<String, dynamic>, BuiltInAnimeEntry?>(
        rawItems.take(6).toList(),
        (item) async {
          final vodUuid = item['uuid'].toString();
          final sections = await _fetchSections(vodUuid, ctx);
          if (sections.isEmpty) return null;
          final links = <BuiltInEpisodeLink>[];
          for (var i = 0; i < sections.length; i++) {
            final ep = sections[i];
            final epUuid = (ep['uuid'] ?? '').toString().trim();
            if (epUuid.isEmpty) continue;
            final epTitle = (ep['name'] ?? '第${i + 1}集').toString().trim();
            links.add(
              DanmakuSourceHelpers.makeEpisodeLink(
                sourceKey: key,
                animeKey: vodUuid,
                index: i,
                title: '【maiduidui】 $epTitle',
                url: 'https://www.mddcloud.com.cn/video/$vodUuid.html?uuid=$epUuid',
                platform: key,
                sort: '${i + 1}',
              ),
            );
          }
          if (links.isEmpty) return null;
          final year = item['year'].toString();
          final yearPart = year.isNotEmpty ? '($year)' : '';
          final animeId = DanmakuCodec.stableNumericId('maiduidui:$vodUuid');
          return BuiltInAnimeEntry(
            anime: DanmakuAnime(
              animeId: animeId,
              animeTitle: '${item['name']}$yearPart【${item['type']}】from maiduidui',
              type: item['type'].toString(),
              typeDescription: item['type'].toString(),
              imageUrl: item['img'].toString(),
              startDate: DanmakuCodec.generateValidStartDate(year),
              episodeCount: links.length,
              source: key,
              bangumiId: vodUuid,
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
    final sections = await _fetchSections(bangumiId, ctx);
    return [
      for (var i = 0; i < sections.length; i++)
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: bangumiId,
          index: i,
          title: '【maiduidui】 ${(sections[i]['name'] ?? '第${i + 1}集').toString().trim()}',
          url: 'https://www.mddcloud.com.cn/video/$bangumiId.html?uuid=${sections[i]['uuid']}',
          platform: key,
          sort: '${i + 1}',
        ),
    ];
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final vodMatch = _mddVodHtmlRe.firstMatch(episodeUrlOrId);
    final uuidMatch = _mddUuidQueryRe.firstMatch(episodeUrlOrId);
    final vodUuid = vodMatch?.group(1);
    final epUuid = uuidMatch?.group(1);
    if (vodUuid == null || epUuid == null) return const [];

    final sections = await _fetchSections(vodUuid, ctx);
    var duration = 2700;
    for (final s in sections) {
      if (s['uuid']?.toString() == epUuid) {
        final d = int.tryParse((s['duration'] ?? '').toString());
        if (d != null && d > 0) duration = d;
        break;
      }
    }

    final starts = <int>[];
    for (var t = 0; t < duration; t += 60) {
      starts.add(t);
    }
    const suffix = '/api/barrage/vodBarrage396.action';

    final batches = await DanmakuSourceHelpers.runBatched<int, List<DanmakuComment>>(
      starts,
      (startSec) async {
        final data = await ctx.postJson(
          '$_domain$suffix',
          _appPayload(suffix, {
            'sactionUuid': epUuid,
            'times': startSec,
            'vodUuid': vodUuid,
          }),
          headers: _appHeaders,
          timeout: const Duration(seconds: 8),
        );
        final list = data is Map ? data['data'] : null;
        if (list is! List) return const [];
        final out = <DanmakuComment>[];
        for (final group in list) {
          if (group is! Map || group['barrageList'] is! List) continue;
          for (final item in group['barrageList'] as List) {
            if (item is! Map) continue;
            final text = (item['content'] ?? '').toString().trim();
            if (text.isEmpty) continue;
            final ts = (item['times'] is num)
                ? (item['times'] as num).toDouble()
                : (double.tryParse((item['times'] ?? '').toString()) ?? 0.0);
            final color = DanmakuCodec.hexColorToInt(item['color']?.toString());
            out.add(
              DanmakuSourceHelpers.buildComment(
                timeSec: ts,
                text: text,
                mode: 1,
                colorRgb: color,
                sourceTag: 'maiduidui',
              ),
            );
          }
        }
        return out;
      },
      maxConcurrent: 12,
      isCancelled: () => ctx.cancelled,
    );

    return DanmakuSourceHelpers.dedupAndSortAsync([
      for (final b in batches) ...b,
    ]);
  }
}

// =============================================================================
// 2. Aiyifan (爱壹帆 App 链路动态签名)
// =============================================================================

class AiyifanDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'aiyifan';

  @override
  String get displayName => '爱壹帆';

  static const String _appBase = 'https://api.tripdata.app/';
  static const String _defaultPrivateKey = '57688*1-331@';
  static const String _playBase = 'https://www.yfsp.tv/play';

  String? _publicKey;
  String? _privateKey;
  int _configFetchedAt = 0;

  Map<String, String> get _commonHeaders => const {
        'User-Agent': 'okhttp-okgo/jeasonlzy',
        'Accept-Language': 'zh-CN,zh;q=0.8',
        'Lat': '0.0',
        'Lng': '0.0',
        'BundleId': 'com.cqcsy.ifvod',
        'AppVersion': '1.7.8',
        'System': 'Android',
        'SystemVersion': '17',
        'DeviceInfo': 'Xiaomi 23127PN0CC',
        'DeviceId': '2da4a414036a4332782795a031dcab6b4',
        'Version': 'V3',
        'Lang': '0',
      };

  Future<bool> _ensureSigningConfig(
    BuiltInDanmakuContext ctx, {
    bool forceRefresh = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!forceRefresh &&
        _publicKey != null &&
        _privateKey != null &&
        now - _configFetchedAt < 1800000) {
      return true;
    }
    try {
      final ts = now ~/ 1000;
      final query = '_t=$ts';
      final headers = {
        ..._commonHeaders,
        'x-timestamp': '$ts',
        'x-pub': '',
        'x-sign': DanmakuCodec.md5Hex('$query$ts$_defaultPrivateKey'),
      };
      final data = await ctx.getJson(
        '${_appBase}api/home/config?$query',
        headers: headers,
        timeout: const Duration(seconds: 8),
      );
      final d1 = data is Map ? data['data'] : null;
      final d2 = d1 is Map ? d1['list'] : null;
      final pConfig = d2 is Map ? d2['pConfig'] : null;
      if (pConfig is Map) {
        final pub = (pConfig['publicKey'] ?? '').toString();
        final privRaw = pConfig['privateKey'];
        final priv = (privRaw is List && privRaw.isNotEmpty)
            ? privRaw.first.toString()
            : (privRaw ?? '').toString();
        if (pub.isNotEmpty && priv.isNotEmpty) {
          _publicKey = pub;
          _privateKey = priv;
          _configFetchedAt = now;
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<dynamic> _signedRequest(
    String method,
    String path,
    BuiltInDanmakuContext ctx, {
    Map<String, dynamic>? params,
    Map<String, dynamic>? body,
    bool retried = false,
  }) async {
    if (!await _ensureSigningConfig(ctx, forceRefresh: retried)) return null;
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    String query;
    if (method == 'POST' || params == null || params.isEmpty) {
      query = '_t=$ts';
    } else {
      query = DanmakuCodec.buildQueryString(params, encode: false);
    }
    final headers = {
      ..._commonHeaders,
      'x-timestamp': '$ts',
      'x-pub': _publicKey!,
      'x-sign': DanmakuCodec.md5Hex('$query$ts${_privateKey!}'),
    };
    try {
      final url = '$_appBase$path?$query';
      final resp = method == 'POST'
          ? await ctx.postJson(url, body ?? const {}, headers: headers, timeout: const Duration(seconds: 10))
          : await ctx.getJson(url, headers: headers, timeout: const Duration(seconds: 10));
      if (resp is Map && resp['ret'] == 200) return resp;
      if (!retried) {
        return await _signedRequest(method, path, ctx, params: params, body: body, retried: true);
      }
      return null;
    } catch (_) {
      if (!retried) {
        return await _signedRequest(method, path, ctx, params: params, body: body, retried: true);
      }
      return null;
    }
  }

  Future<List<BuiltInEpisodeLink>> _fetchEpisodesForMediaKey(
    String mediaKey,
    BuiltInDanmakuContext ctx,
  ) async {
    final resp = await _signedRequest(
      'POST',
      'api/Video/VideoChooseGather',
      ctx,
      body: {'mediaKey': mediaKey},
    );
    final respData = resp is Map ? resp['data'] : null;
    final list = respData is Map ? respData['list'] : null;
    if (list is! List) return const [];
    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < list.length; i++) {
      final ep = list[i];
      if (ep is! Map || ep['episodeKey'] == null) continue;
      final epKey = ep['episodeKey'].toString();
      final videoId = (ep['uniqueID'] ?? ep['episodeId'] ?? '').toString();
      final videoType = (ep['videoType'] ?? 1).toString();
      final title = (ep['episodeTitle'] ?? ep['title'] ?? '第${i + 1}集').toString().trim();
      final url =
          '$_playBase/$mediaKey?id=${Uri.encodeQueryComponent(epKey)}&videoId=$videoId&videoType=$videoType';
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: mediaKey,
          index: i,
          title: '【aiyifan】 $title',
          url: url,
          platform: key,
          sort: '${i + 1}',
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

    final resp = await _signedRequest(
      'POST',
      'api/List/GetTitleGetData',
      ctx,
      body: {'SearchCriteria': cleanKw},
    );
    final respData = resp is Map ? resp['data'] : null;
    final list = respData is Map ? respData['list'] : null;
    if (list is! List || list.isEmpty) return const [];

    final matched = list.whereType<Map>().where((item) {
      final title = (item['title'] ?? '').toString();
      return title.isNotEmpty &&
          DanmakuSourceHelpers.titleMatches(
            title,
            cleanKw,
            targetSeason: targetSeason,
          );
    }).take(6).toList();

    final entries = await DanmakuSourceHelpers.runBatched<Map, BuiltInAnimeEntry?>(
      matched,
      (item) async {
        final mediaKey = (item['mediaKey'] ?? item['mediaId'] ?? '').toString().trim();
        if (mediaKey.isEmpty) return null;
        final links = await _fetchEpisodesForMediaKey(mediaKey, ctx);
        if (links.isEmpty) return null;
        final title = item['title'].toString().trim();
        final type = (item['mediaType'] ?? item['contentType'] ?? '影视').toString();
        final animeId = DanmakuCodec.stableNumericId('aiyifan:$mediaKey');
        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle: '$title(N/A)【$type】from aiyifan',
            type: type,
            typeDescription: type,
            imageUrl: (item['coverImgUrl'] ?? '').toString(),
            episodeCount: links.length,
            source: key,
            bangumiId: mediaKey,
          ),
          episodes: links,
        );
      },
      maxConcurrent: 3,
    );

    return entries.whereType<BuiltInAnimeEntry>().toList();
  }

  @override
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) =>
      _fetchEpisodesForMediaKey(bangumiId, ctx);

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final uri = Uri.tryParse(episodeUrlOrId.trim());
    if (uri == null) return const [];
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return const [];
    final mediaKey = segs.last;
    final episodeKey = uri.queryParameters['id'] ?? '';
    var videoId = uri.queryParameters['videoId'] ?? '';
    var videoType = uri.queryParameters['videoType'] ?? '1';

    if (videoId.isEmpty && episodeKey.isNotEmpty) {
      final detail = await _signedRequest(
        'GET',
        'api/Video/VideoDetails',
        ctx,
        params: {
          'mediaKey': mediaKey,
          'videoType': videoType,
          'episodeKey': episodeKey,
        },
      );
      final detailData = detail is Map ? detail['data'] : null;
      final info = detailData is Map ? detailData['detailInfo'] : null;
      if (info is Map) {
        videoId = (info['uniqueID'] ?? info['episodeId'] ?? '').toString();
        if (info['videoType'] != null) videoType = info['videoType'].toString();
      }
    }
    if (videoId.isEmpty) return const [];

    final resp = await _signedRequest(
      'GET',
      'api/Video/GetBarrages',
      ctx,
      params: {
        'mediaKey': mediaKey,
        'videoId': videoId,
        'videoType': videoType,
      },
    );
    final respData = resp is Map ? resp['data'] : null;
    final list = respData is Map ? respData['list'] : null;
    if (list is! List) return const [];

    final comments = <DanmakuComment>[];
    for (final item in list) {
      if (item is! Map) continue;
      final text = (item['contxt'] ?? item['content'] ?? '').toString().trim();
      if (text.isEmpty) continue;
      final sec = (item['second'] is num)
          ? (item['second'] as num).toDouble()
          : (double.tryParse((item['second'] ?? '').toString()) ?? 0.0);
      final mode = item['position'] == 1 ? 5 : 1;
      final color = DanmakuCodec.hexColorToInt(item['color']?.toString());
      comments.add(
        DanmakuSourceHelpers.buildComment(
          timeSec: sec,
          text: text,
          mode: mode,
          colorRgb: color,
          sourceTag: 'aiyifan',
        ),
      );
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(comments);
  }
}

// =============================================================================
// 3. Hongguo (红果短剧 — Web + ByteDance Argus/Ladon/Gorgon App API)
// =============================================================================

class _Word64 {
  const _Word64(this.lo, this.hi);
  final int lo;
  final int hi;

  _Word64 xor(_Word64 other) =>
      _Word64((lo ^ other.lo) & 0xFFFFFFFF, (hi ^ other.hi) & 0xFFFFFFFF);
  _Word64 and(_Word64 other) =>
      _Word64((lo & other.lo) & 0xFFFFFFFF, (hi & other.hi) & 0xFFFFFFFF);
  _Word64 not() => _Word64((~lo) & 0xFFFFFFFF, (~hi) & 0xFFFFFFFF);

  _Word64 add(_Word64 other) {
    final sumLo = (lo + other.lo) & 0xFFFFFFFF;
    final carry = (lo + other.lo) > 0xFFFFFFFF ? 1 : 0;
    final sumHi = (hi + other.hi + carry) & 0xFFFFFFFF;
    return _Word64(sumLo, sumHi);
  }

  _Word64 rol(int count) {
    final shift = ((count % 64) + 64) % 64;
    if (shift == 0) return this;
    if (shift < 32) {
      return _Word64(
        ((lo << shift) | (hi >>> (32 - shift))) & 0xFFFFFFFF,
        ((hi << shift) | (lo >>> (32 - shift))) & 0xFFFFFFFF,
      );
    }
    if (shift == 32) return _Word64(hi, lo);
    final r = shift - 32;
    return _Word64(
      ((hi << r) | (lo >>> (32 - r))) & 0xFFFFFFFF,
      ((lo << r) | (hi >>> (32 - r))) & 0xFFFFFFFF,
    );
  }

  _Word64 ror(int count) => rol(64 - (count % 64));
}

class HongguoDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'hongguo';

  @override
  String get displayName => '红果短剧';

  static const String _webOrigin = 'https://hongguoduanju.com';
  static const List<String> _apiHosts = [
    'api5-normal-sinfonlinea.fqnovel.com',
    'api5-normal-sinfonlinec.fqnovel.com',
    'api5-normal-lf.fqnovel.com',
    'api5-normal-lq.fqnovel.com',
  ];

  static const Map<String, String> _webHeaders = {
    'user-agent':
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36',
    'referer': '$_webOrigin/',
    'accept-language': 'zh-CN,zh;q=0.9',
  };

  static const Map<String, String> _baseQuery = {
    'iid': '4439167111854618',
    'device_id': '4439167111850522',
    'channel': 'huawei_8662_64',
    'device_type': 'V2284A',
    'cdid': '6100e9f9-a1a0-4f65-ab47-94f5b41b8efb',
    'aid': '8662',
    'app_name': 'novelread',
    'version_code': '72932',
    'version_name': '7.2.9.32',
    'device_platform': 'android',
    'ac': 'wifi',
    'os': 'android',
    'ssmix': 'a',
    'device_brand': 'vivo',
    'language': 'zh',
    'os_api': '32',
    'os_version': '12',
    'manifest_version_code': '72932',
    'resolution': '1080*1920',
    'dpi': '280',
    'update_version_code': '72932',
    'host_abi': 'arm64-v8a',
    'dragon_device_type': 'phone',
    'pv_player': '72932',
    'compliance_status': '0',
    'need_personal_recommend': '1',
    'player_so_load': '1',
    'is_android_pad_screen': '1',
    'rom_version': 'V417IR+release-keys',
  };

  static final Uint8List _signKey = DanmakuCodec.hexToBytes(
    'ac1adaae95a7af94a5114ab3b3a97dd80050aa0a39314c40528caec95256c28c',
  );
  static final Uint8List _argusHeader = DanmakuCodec.hexToBytes('3ccc');
  static final Uint8List _argusPrefix = DanmakuCodec.hexToBytes('a6e783ee7001100918');
  static final Uint8List _argusSuffix = DanmakuCodec.hexToBytes('567b');
  static final Uint8List _argusXorWord = DanmakuCodec.hexToBytes('d04ffdff');
  static const int _licenseId = 1611921764;
  static const int _metasecAppId = 3019;
  static const int _sdkVersion = 135135744;
  static const int _counterValue = 1388734;
  static const _Word64 _simonZ = _Word64(0x046d678b, 0x3dc94c3a);

  static final RegExp _hex32Re = RegExp(r'^[0-9a-fA-F]{32}$');
  static final RegExp _hongguoV1Re =
      RegExp(r'^hongguo:v1:([^:]+):([^:]+):(\d+)$');
  static final RegExp _hongguoPlayerUrlRe =
      RegExp(r'hongguoduanju\.com/player/(\d+)/(\d+)', caseSensitive: false);
  static final RegExp _v1TokenRe = RegExp(r'^v1_[A-Za-z0-9_-]+$');

  static final List<_Word64> _cachedArgusSimonRks = _simonRoundKeys(
    DanmakuCodec.sm3Bytes(
      _concat([_signKey, _argusHeader, _argusSuffix, _signKey]),
    ),
  );
  static final Uint8List _cachedArgusAesKey = DanmakuCodec.hexToBytes(
    DanmakuCodec.md5BytesHex(_signKey.sublist(0, 16)),
  );
  static final Uint8List _cachedArgusAesIv = DanmakuCodec.hexToBytes(
    DanmakuCodec.md5BytesHex(_signKey.sublist(16)),
  );

  static final math.Random _rng = math.Random();
  String _preferredHost = _apiHosts.first;

  // --- ByteDance Argus / Ladon / Gorgon pure-Dart signing ---

  static Uint8List _concat(List<List<int>> parts) {
    final total = parts.fold<int>(0, (s, p) => s + p.length);
    final out = Uint8List(total);
    var offset = 0;
    for (final p in parts) {
      out.setRange(offset, offset + p.length, p);
      offset += p.length;
    }
    return out;
  }

  static Uint8List _randomBytes(int len) =>
      Uint8List.fromList(List.generate(len, (_) => _rng.nextInt(256)));

  static Uint8List _encodeVarint(int value) {
    final out = <int>[];
    var rem = value;
    while (rem >= 0x80) {
      out.add((rem & 0x7f) | 0x80);
      rem = rem ~/ 0x80;
    }
    out.add(rem & 0x7f);
    return Uint8List.fromList(out);
  }

  static Uint8List _pbVarint(int field, int value) =>
      _concat([_encodeVarint(field * 8), _encodeVarint(value)]);

  static Uint8List _pbBytes(int field, List<int> bytes) =>
      _concat([_encodeVarint(field * 8 + 2), _encodeVarint(bytes.length), bytes]);

  static _Word64 _readW64LE(Uint8List b, int off) {
    final lo = (b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24)) & 0xFFFFFFFF;
    final hi =
        (b[off + 4] | (b[off + 5] << 8) | (b[off + 6] << 16) | (b[off + 7] << 24)) & 0xFFFFFFFF;
    return _Word64(lo, hi);
  }

  static void _writeW64LE(Uint8List out, int off, _Word64 w) {
    for (var i = 0; i < 4; i++) {
      out[off + i] = (w.lo >>> (i * 8)) & 0xFF;
      out[off + 4 + i] = (w.hi >>> (i * 8)) & 0xFF;
    }
  }

  static List<_Word64> _simonRoundKeys(Uint8List key) {
    final words = List<_Word64>.generate(4, (i) => _readW64LE(key, i * 8));
    for (var i = 4; i < 72; i++) {
      var mixed = words[i - 1].ror(3).xor(words[i - 3]);
      mixed = mixed.xor(mixed.ror(1));
      final bitIdx = (i - 4) % 62;
      final zBit = bitIdx < 32
          ? ((_simonZ.lo >>> bitIdx) & 1)
          : ((_simonZ.hi >>> (bitIdx - 32)) & 1);
      words.add(
        words[i - 4].not().xor(mixed).xor(_Word64(zBit, 0)).xor(const _Word64(3, 0)),
      );
    }
    return words;
  }

  static Uint8List _simonEncrypt(Uint8List block, List<_Word64> rks) {
    var left = _readW64LE(block, 0);
    var right = _readW64LE(block, 8);
    for (final k in rks) {
      final oldR = right;
      final nl = right.rol(1).and(right.rol(8));
      right = left.xor(nl).xor(right.rol(2)).xor(k);
      left = oldR;
    }
    final out = Uint8List(16);
    _writeW64LE(out, 0, left);
    _writeW64LE(out, 8, right);
    return out;
  }

  static String createArgus(String query, String stub, int timestamp) {
    final bodyInput = _hex32Re.hasMatch(stub)
        ? DanmakuCodec.hexToBytes(stub)
        : Uint8List(16);
    final rb = _randomBytes(4);
    final randVal =
        (rb[0] | (rb[1] << 8) | (rb[2] << 16) | (rb[3] << 24)) & 0xFFFFFFFF;
    final signCount = 2 + (_rng.nextInt(49) * 2);
    final nested = _concat([
      _pbVarint(1, signCount),
      _pbVarint(2, _counterValue),
      _pbVarint(3, _counterValue),
      _pbVarint(4, _counterValue),
    ]);
    final pb = _concat([
      _pbVarint(1, 0x20200929 * 2),
      _pbVarint(2, 2),
      _pbVarint(3, randVal),
      _pbBytes(4, utf8.encode('$_metasecAppId')),
      _pbBytes(6, utf8.encode('$_licenseId')),
      _pbBytes(7, utf8.encode('6.8.1.32')),
      _pbBytes(8, utf8.encode('v04.07.01-ml-android')),
      _pbVarint(9, _sdkVersion),
      _pbBytes(10, Uint8List(8)),
      _pbVarint(12, timestamp * 2),
      _pbBytes(13, DanmakuCodec.sm3Bytes(bodyInput).sublist(0, 6)),
      _pbBytes(14, DanmakuCodec.sm3Bytes(utf8.encode(query)).sublist(0, 6)),
      _pbBytes(15, nested),
      _pbBytes(20, utf8.encode('none')),
      _pbVarint(21, 738),
    ]);
    final padded = DanmakuCodec.pkcs7Pad(pb);
    final rks = _cachedArgusSimonRks;
    final encParts = <Uint8List>[];
    for (var off = 0; off < padded.length; off += 16) {
      encParts.add(
        _simonEncrypt(Uint8List.sublistView(padded, off, off + 16), rks),
      );
    }
    final encoded = _concat([_argusXorWord, _argusXorWord, ...encParts]);
    for (var i = 8; i < encoded.length; i++) {
      encoded[i] ^= encoded[i % 8];
    }
    final rev = Uint8List(encoded.length);
    for (var i = 0; i < encoded.length; i++) {
      rev[i] = encoded[encoded.length - 1 - i];
    }
    final container = _concat([_argusPrefix, rev, _argusSuffix]);
    final aesOut = DanmakuCodec.aesCbcEncrypt(
      container,
      _cachedArgusAesKey,
      _cachedArgusAesIv,
    );
    return base64Encode(_concat([_argusHeader, aesOut]));
  }

  static String createLadon(int timestamp, int aid) {
    final prefix = _randomBytes(4);
    final data = utf8.encode('$timestamp-$_licenseId-$_metasecAppId');
    final paddedSize = ((data.length + 15) ~/ 16) * 16;
    final padded = Uint8List(paddedSize)..setRange(0, data.length, data);
    final padVal = 16 - (data.length % 16);
    if (data.length + padVal <= paddedSize) {
      padded.fillRange(data.length, paddedSize, padVal);
    }

    final asciiDigest = utf8.encode(
      DanmakuCodec.md5BytesHex(_concat([prefix, utf8.encode('$aid')])),
    );
    final table = Uint8List(288)..setRange(0, asciiDigest.length, asciiDigest);
    final queue = List<_Word64>.generate(4, (i) => _readW64LE(table, i * 8));
    var left = queue.removeAt(0);
    var right = queue.removeAt(0);
    for (var i = 0; i < 0x22; i++) {
      final mixed = right.ror(8).add(left).xor(_Word64(i, 0));
      queue.add(mixed);
      left = mixed.xor(left.rol(3)); // ror(61) == rol(3)
      _writeW64LE(table, (i + 1) * 8, left);
      right = queue.removeAt(0);
    }
    final rks = List<_Word64>.generate(0x22, (i) => _readW64LE(table, i * 8));

    final blocks = <Uint8List>[prefix];
    for (var off = 0; off < padded.length; off += 16) {
      var l = _readW64LE(padded, off);
      var r = _readW64LE(padded, off + 8);
      for (final k in rks) {
        r = k.xor(l.add(r.ror(8)));
        l = r.xor(l.rol(3));
      }
      final b = Uint8List(16);
      _writeW64LE(b, 0, l);
      _writeW64LE(b, 8, r);
      blocks.add(b);
    }
    return base64Encode(_concat(blocks));
  }

  static String createGorgon(String query, String stub, int khronos) {
    final qPrefix =
        DanmakuCodec.hexToBytes(DanmakuCodec.md5Hex(query)).sublist(0, 4);
    final bPrefix = _hex32Re.hasMatch(stub)
        ? DanmakuCodec.hexToBytes(stub.substring(0, 8))
        : Uint8List(4);
    final tsBytes = Uint8List.fromList([
      (khronos >>> 24) & 0xFF,
      (khronos >>> 16) & 0xFF,
      (khronos >>> 8) & 0xFF,
      khronos & 0xFF,
    ]);
    final seed = _concat([
      qPrefix,
      bPrefix,
      Uint8List(4),
      const [0x00, 0x01, 0x07, 0x04],
      tsBytes,
    ]);
    final hb2 = (_rng.nextInt(7) + 1) << 5;
    final hb3 = 0xe0 | _rng.nextInt(16);
    final key = Uint8List.fromList([0x4a, 0, 0x16, hb3, 0x47, 0x6c, 0, hb2]);
    final sbox = Uint8List.fromList(List.generate(256, (i) => i));
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (j + sbox[i] + key[i & 7]) & 0xFF;
      sbox[i] = sbox[j];
    }
    final payload = Uint8List.fromList(seed);
    var i = 0;
    j = 0;
    for (var off = 0; off < payload.length; off++) {
      i = (i + 1) & 0xFF;
      j = (j + sbox[i]) & 0xFF;
      sbox[i] = sbox[j];
      payload[off] ^= sbox[(sbox[i] + sbox[j]) & 0xFF];
    }
    final mask = (~payload.length) & 0xFF;
    int revBits(int v) {
      var r = ((v << 1) & 0xaa) | ((v >>> 1) & 0x55);
      r = ((r << 2) & 0xcc) | ((r >>> 2) & 0x33);
      return ((r << 4) | (r >>> 4)) & 0xFF;
    }

    for (var off = 0; off < payload.length; off++) {
      final swapped = ((payload[off] << 4) | (payload[off] >>> 4)) & 0xFF;
      payload[off] = revBits(swapped ^ payload[(off + 1) % payload.length]) ^ mask;
    }
    return DanmakuCodec.bytesToHex(
      _concat([
        [0x84, 0x04, hb2, hb3, 0, 0],
        payload,
      ]),
    );
  }

  /// Signs a Hongguo ByteDance API request with X-Argus, X-Gorgon, X-Khronos, X-Ladon.
  static Map<String, String> signRequest(String query, String stub, {int? timestamp}) {
    final ts = timestamp ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    return {
      'X-Argus': createArgus(query, stub, ts),
      'X-Gorgon': createGorgon(query, stub, ts),
      'X-Khronos': '$ts',
      'X-Ladon': createLadon(ts, 8662),
    };
  }

  Future<Map<String, dynamic>?> _apiRequest(
    String method,
    String path,
    BuiltInDanmakuContext ctx, {
    Map<String, dynamic>? extraQuery,
    Map<String, dynamic>? body,
    bool comment = false,
  }) async {
    final hosts = [_preferredHost, ..._apiHosts.where((h) => h != _preferredHost)];
    final payloadStr = body == null ? null : jsonEncode(body);

    for (final host in hosts) {
      try {
        final queryMap = <String, dynamic>{
          ..._baseQuery,
          ...?extraQuery,
          '_rticket': '${DateTime.now().millisecondsSinceEpoch}',
        };
        final qs = DanmakuCodec.buildQueryString(queryMap);
        final url = 'https://$host$path?$qs';
        final stub = comment
            ? ''
            : (payloadStr != null ? DanmakuCodec.md5Hex(payloadStr).toUpperCase() : '');
        final headers = <String, String>{
          'user-agent':
              'com.phoenix.read/72932 (Linux; U; Android 12; zh_CN; V2284A; Build/V417IR;tt-ok/3.12.13.20)',
          'x-tt-store-region': 'cn-zj',
          'x-tt-store-region-src': 'did',
          'passport-sdk-version': '5051452',
          'sdk-version': '2',
          'content-type': 'application/json; charset=utf-8',
          if (comment) 'comment-source': '601',
          if (comment) 'server-channel': '1000',
          if (comment || stub.isNotEmpty) 'x-ss-stub': stub,
          ...signRequest(qs, stub),
        };
        final data = method == 'POST'
            ? await ctx.postJson(url, payloadStr ?? '{}', headers: headers, timeout: const Duration(seconds: 12))
            : await ctx.getJson(url, headers: headers, timeout: const Duration(seconds: 12));
        if (data is Map) {
          final code = data['code'];
          if (code == null || code == 0) {
            _preferredHost = host;
            return Map<String, dynamic>.from(data);
          }
        }
      } catch (_) {}
    }
    return null;
  }

  Map<String, dynamic>? _extractJsonObjectAfterMarker(String html, String marker) {
    final idx = html.indexOf(marker);
    if (idx < 0) return null;
    var i = idx + marker.length;
    while (i < html.length && html[i].trim().isEmpty) {
      i++;
    }
    if (i >= html.length || html[i] != '{') return null;
    var depth = 0;
    var quoted = false;
    var escaped = false;
    for (var end = i; end < html.length; end++) {
      final ch = html[end];
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          quoted = false;
        }
        continue;
      }
      if (ch == '"') {
        quoted = true;
      } else if (ch == '{') {
        depth++;
      } else if (ch == '}' && --depth == 0) {
        try {
          final decoded = jsonDecode(html.substring(i, end + 1));
          if (decoded is Map) return Map<String, dynamic>.from(decoded);
        } catch (_) {}
        return null;
      }
    }
    return null;
  }

  Future<List<BuiltInEpisodeLink>> _fetchEpisodesForSeries(
    String seriesId,
    BuiltInDanmakuContext ctx,
  ) async {
    final epsByIdx = <int, ({String vid, String title, int duration})>{};

    // 1. Web SSR detail
    try {
      final html = await ctx.getText(
        '$_webOrigin/detail?series_id=${Uri.encodeQueryComponent(seriesId)}',
        headers: {..._webHeaders, 'accept': 'text/html'},
        timeout: const Duration(seconds: 10),
      );
      final detail = _extractJsonObjectAfterMarker(html, '"seriesDetail":');
      final vidList = detail?['vid_list'];
      if (vidList is List) {
        for (var i = 0; i < vidList.length; i++) {
          final item = vidList[i];
          if (item is Map) {
            final vid = (item['vid'] ?? item['video_id'] ?? item['id'] ?? '').toString();
            if (vid.isEmpty) continue;
            final idx = int.tryParse((item['vid_index'] ?? item['index'] ?? '').toString()) ?? (i + 1);
            final dur = int.tryParse((item['duration'] ?? item['video_duration'] ?? '0').toString()) ?? 0;
            final title = (item['episode_title'] ?? item['title'] ?? '').toString().trim();
            epsByIdx[idx] = (vid: vid, title: title, duration: dur);
          } else if (item != null && item.toString().isNotEmpty) {
            epsByIdx[i + 1] = (vid: item.toString(), title: '', duration: 0);
          }
        }
      }
    } catch (_) {}

    // 2. Signed App detail API (gives numeric vid + duration)
    if (epsByIdx.isEmpty) {
      final apiResp = await _apiRequest(
        'POST',
        '/novel/player/multi_video_detail/v1/',
        ctx,
        body: {
          'biz_param': {
            'detail_page_version': 0,
            'disable_digg_stat': false,
            'disable_video_relate_book': false,
            'need_all_video_definition': false,
            'need_mp4_align': false,
            'screen_width_px': '900',
            'source': 7,
            'use_os_player': false,
            'use_server_dns': false,
          },
          'series_id': seriesId,
        },
      );
      final data = apiResp?['data'];
      final entry = (data is Map ? (data[seriesId] ?? data) : null);
      final vd = entry is Map ? entry['video_data'] : null;
      final vList = vd is Map ? vd['video_list'] : null;
      if (vList is List) {
        for (var i = 0; i < vList.length; i++) {
          final item = vList[i];
          if (item is! Map) continue;
          final vid = (item['vid'] ?? '').toString();
          if (vid.isEmpty) continue;
          final idx = int.tryParse((item['vid_index'] ?? '').toString()) ?? (i + 1);
          final dur = int.tryParse((item['duration'] ?? '0').toString()) ?? 0;
          final title = (item['episode_title'] ?? '').toString().trim();
          epsByIdx[idx] = (vid: vid, title: title, duration: dur);
        }
      }
    }

    final indices = epsByIdx.keys.toList()..sort();
    return [
      for (var i = 0; i < indices.length; i++)
        () {
          final idx = indices[i];
          final ep = epsByIdx[idx]!;
          final epTitle = '第$idx集${ep.title.isNotEmpty ? ' ${ep.title}' : ''}';
          return DanmakuSourceHelpers.makeEpisodeLink(
            sourceKey: key,
            animeKey: seriesId,
            index: i,
            title: '【hongguo】 $epTitle',
            url: 'hongguo:v1:${Uri.encodeComponent(seriesId)}:${Uri.encodeComponent(ep.vid)}:${ep.duration}',
            platform: key,
            sort: '$idx',
          );
        }(),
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

    final rawList = <Map<String, dynamic>>[];
    try {
      final data = await ctx.getJson(
        '$_webOrigin/api/search/result/?query=${Uri.encodeQueryComponent(cleanKw)}&page=1',
        headers: {..._webHeaders, 'accept': 'application/json, text/plain, */*'},
        timeout: const Duration(seconds: 10),
      );
      final list = (data is Map && data['searchList'] is List)
          ? data['searchList'] as List
          : (data is List ? data : const []);
      for (final item in list) {
        if (item is! Map) continue;
        final vd = item['video_data'] is Map ? item['video_data'] as Map : const {};
        final seriesId = (vd['series_id'] ?? item['keyword'] ?? '').toString().trim();
        final name = (vd['series_name'] ?? vd['series_title'] ?? item['name'] ?? '').toString().trim();
        if (seriesId.isEmpty || name.isEmpty) continue;
        if (!DanmakuSourceHelpers.titleMatches(name, cleanKw, targetSeason: targetSeason)) {
          continue;
        }
        rawList.add({
          'seriesId': seriesId,
          'name': name,
          'cover': (vd['series_cover'] ?? '').toString(),
          'createTime': vd['create_time'],
        });
      }
    } catch (_) {}

    if (rawList.isEmpty) return const [];

    final entries = await DanmakuSourceHelpers.runBatched<Map<String, dynamic>, BuiltInAnimeEntry?>(
      rawList.take(5).toList(),
      (item) async {
        final seriesId = item['seriesId'].toString();
        final links = await _fetchEpisodesForSeries(seriesId, ctx);
        if (links.isEmpty) return null;
        var yearStr = '';
        final ct = int.tryParse((item['createTime'] ?? '').toString());
        if (ct != null && ct > 0) {
          final ms = ct >= 1000000000000 ? ct : ct * 1000;
          final y = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).year;
          if (y >= 1900 && y <= 2100) yearStr = '$y';
        }
        final animeId = DanmakuCodec.stableNumericId('hongguo:$seriesId');
        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle:
                '${item['name']}${yearStr.isNotEmpty ? '($yearStr)' : ''}【短剧】from hongguo',
            type: '短剧',
            typeDescription: '短剧',
            imageUrl: item['cover'].toString(),
            startDate: DanmakuCodec.generateValidStartDate(yearStr),
            episodeCount: links.length,
            source: key,
            bangumiId: seriesId,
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
      _fetchEpisodesForSeries(bangumiId, ctx);

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final raw = episodeUrlOrId.trim().split('#').first;
    String seriesId = '';
    String vid = '';
    var duration = 0;

    final m = _hongguoV1Re.firstMatch(raw);
    if (m != null) {
      seriesId = Uri.decodeComponent(m.group(1)!);
      vid = Uri.decodeComponent(m.group(2)!);
      duration = int.tryParse(m.group(3)!) ?? 0;
    } else {
      final pm = _hongguoPlayerUrlRe.firstMatch(raw);
      if (pm != null) {
        seriesId = pm.group(1)!;
        vid = pm.group(2)!;
      }
    }
    if (seriesId.isEmpty || vid.isEmpty) return const [];

    final comments = <DanmakuComment>[];

    // Web v1_ token path
    if (_v1TokenRe.hasMatch(vid)) {
      final totalSec = duration > 0 ? duration : 300;
      for (var start = 0; start < totalSec; start += 60) {
        final end = math.min(start + 60, totalSec);
        try {
          final data = await ctx.getJson(
            '$_webOrigin/api/pc/danmaku?series_id=${Uri.encodeQueryComponent(seriesId)}&item_id=${Uri.encodeQueryComponent(vid)}&start_time=$start&end_time=$end&video_duration=$totalSec&count=50&offset=0',
            headers: {..._webHeaders, 'accept': 'application/json, text/plain, */*'},
            timeout: const Duration(seconds: 8),
          );
          final dataObj = data is Map ? data['data'] : null;
          final items = dataObj is Map ? dataObj['items'] : null;
          if (items is List) {
            for (final item in items) {
              if (item is! Map) continue;
              final text = (item['content'] ?? '').toString().trim();
              if (text.isEmpty) continue;
              final offsetMs = double.tryParse((item['offset_time_ms'] ?? '').toString()) ??
                  ((double.tryParse((item['offset_time'] ?? '0').toString()) ?? 0.0) * 1000.0);
              comments.add(
                DanmakuSourceHelpers.buildComment(
                  timeSec: offsetMs / 1000.0,
                  text: text,
                  mode: 1,
                  colorRgb: 0xFFFFFF,
                  sourceTag: 'hongguo',
                ),
              );
            }
          }
          if (data is Map && data['data']?['has_more'] == false && duration == 0) {
            break;
          }
        } catch (_) {
          break;
        }
      }
      return DanmakuSourceHelpers.dedupAndSortAsync(comments);
    }

    // Signed App API path
    final durationMs = duration > 0 ? duration * 1000 : 180000;
    var startMs = 0;
    var cursor = '';
    for (var req = 0; req < 20 && startMs < durationMs; req++) {
      final payload = await _apiRequest(
        'POST',
        '/novel/commentapi/comment/list/${Uri.encodeComponent(vid)}/v1/',
        ctx,
        comment: true,
        body: {
          'comment_source': 601,
          'server_channel': 1000,
          'group_id': vid,
          'group_type': 30,
          'comment_type': 20,
          'sort': 1,
          'business_param': {
            'book_id': seriesId,
            'start_offset_time': startMs,
            'playlet_item_duration': durationMs,
            'need_danmaku_guide_type': [1, 3, 4, 2],
          },
          'count': 90,
          'cursor': cursor,
          'aid': 8662,
          'compliance_status': 0,
        },
      );
      if (payload == null) break;
      final data = payload['data'];
      final list = data is Map ? data['data_list'] : null;
      if (list is List) {
        for (final item in list) {
          if (item is! Map) continue;
          final c = item['comment'];
          if (c is! Map) continue;
          final text = (c['common']?['content']?['text'] ?? '').toString().trim();
          final offsetMs = double.tryParse((c['expand']?['offset_time'] ?? '').toString());
          if (text.isEmpty || offsetMs == null) continue;
          comments.add(
            DanmakuSourceHelpers.buildComment(
              timeSec: offsetMs / 1000.0,
              text: text,
              mode: 1,
              colorRgb: 0xFFFFFF,
              sourceTag: 'hongguo',
            ),
          );
        }
      }
      final extra = data is Map ? data['extra'] : null;
      final listInfo = data is Map ? data['common_list_info'] : null;
      final nextStart = int.tryParse((extra?['next_query_danmaku_list_time'] ?? '').toString());
      final hasMore = listInfo is Map && listInfo['has_more'] == true;
      cursor = (listInfo is Map ? (listInfo['cursor'] ?? '').toString() : '');
      if (nextStart != null && nextStart > startMs) {
        startMs = nextStart;
      } else if (hasMore) {
        startMs += 30000;
      } else {
        break;
      }
    }

    return DanmakuSourceHelpers.dedupAndSortAsync(comments);
  }
}
