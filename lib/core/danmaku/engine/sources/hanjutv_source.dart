import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

/// Built-in Hanjutv (韩剧TV / 韩小圈 + 极速版 TV) Danmaku source.
///
/// Implements both mobile (`hxqapi.hiyun.tv`) and TV (`api.xiawen.tv`) AES-CBC
/// encrypted header signing, encrypted response payload decryption, dual-endpoint
/// candidate merging, and paginated bullet-comment retrieval.
class HanjutvDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'hanjutv';

  @override
  String get displayName => '韩剧 TV';

  static const String _appHost = 'https://hxqapi.hiyun.tv';
  static const String _tvHost = 'https://api.xiawen.tv';
  static const List<String> _danmuHosts = [
    'https://hxqapi.hiyun.tv',
    'https://hxqapi.zmdcq.com',
  ];
  static const String _defaultRefer =
      '2JGztvGjRVpkxcr0T4ZWG2k+tOlnHmDGUNMwAGSeq548YV2FMbs0h0bXNi6DJ00L';

  static const String _ukKey = 'f349wghhe784tqwh';
  static const String _ukIv = 'd3w8hf94fidk38lk';
  static const String _responseSecret = '34F9Q53w/HJW8E6Q';
  static const String _tvSaid = 'fb3597b87601d5a7';

  static const int _maxAxis = 100000000;
  static const int _danmuWindowMs = 60000;
  static const int _identityTtlMs = 12 * 60 * 60 * 1000;
  static const int _installAgeMs = 14 * 24 * 60 * 60 * 1000;

  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _ctrlCharsRe =
      RegExp(r'[\u0000-\u001f\u007f-\u009f]');
  static final RegExp _yearPrefixRe = RegExp(r'^((?:19|20)\d{2})');

  static const Map<int, String> _cateMap = {
    1: '韩剧',
    2: '综艺',
    3: '电影',
    4: '日剧',
    5: '美剧',
    6: '泰剧',
    7: '国产剧',
  };

  final math.Random _rng = math.Random();
  String? _mobileUid;
  String? _mobileSaid;
  String? _mobileOa;
  int _mobileInitTs = 0;
  bool _mobileWarmed = false;

  String? _tvUid;
  String? _tvOa;
  int _tvInitTs = 0;

  String _randomFrom(String chars, int len) {
    final buf = StringBuffer();
    for (var i = 0; i < len; i++) {
      buf.write(chars[_rng.nextInt(chars.length)]);
    }
    return buf.toString();
  }

  static String _aesCbcEncryptBase64(String plain, String key, String iv) {
    final cipher = DanmakuCodec.aesCbcEncrypt(
      Uint8List.fromList(utf8.encode(plain)),
      Uint8List.fromList(utf8.encode(key)),
      Uint8List.fromList(utf8.encode(iv)),
    );
    return base64Encode(cipher);
  }

  static dynamic _decodeEncryptedPayload(dynamic payload, String uid) {
    if (payload is! Map) return payload;
    final dataStr = payload['data'];
    if (dataStr is! String || dataStr.isEmpty) return payload;

    final ts = payload['ts']?.toString() ?? '';
    var key = (payload['key'] is String && (payload['key'] as String).isNotEmpty)
        ? payload['key'] as String
        : '';
    if (key.isEmpty && uid.isNotEmpty && ts.isNotEmpty) {
      key = DanmakuCodec.md5Hex('$uid$ts');
    }
    if (key.isEmpty) return null;

    final mix = DanmakuCodec.md5Hex('$key$_responseSecret');
    final aesKey = Uint8List.fromList(utf8.encode(mix.substring(0, 16)));
    final iv = Uint8List.fromList(utf8.encode(mix.substring(16, 32)));
    var cleanB64 =
        dataStr.contains(_wsRe) ? dataStr.replaceAll(_wsRe, '') : dataStr;
    while (cleanB64.length % 4 != 0) {
      cleanB64 += '=';
    }
    final cipherBytes = base64Decode(cleanB64);
    final plainBytes =
        DanmakuCodec.aesCbcDecryptNoUnpad(cipherBytes, aesKey, iv);
    final plain = utf8
        .decode(plainBytes, allowMalformed: true)
        .replaceAll(_ctrlCharsRe, '')
        .trim();
    return jsonDecode(plain);
  }

  ({String uid, Map<String, String> headers}) _buildMobileHeaders() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_mobileUid == null || now - _mobileInitTs >= _identityTtlMs) {
      const uidChars =
          '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';
      _mobileUid = _randomFrom(uidChars, 20);
      _mobileSaid = _randomFrom('0123456789abcdef', 16);
      _mobileOa = _randomFrom('0123456789abcdef', 16);
      _mobileInitTs = now;
      _mobileWarmed = false;
    }
    final uid = _mobileUid!;
    final installTs = math.max(0, _mobileInitTs - _installAgeMs);
    final uidMd5 = DanmakuCodec.md5Hex(uid);
    final uk = _aesCbcEncryptBase64(uid, _ukKey, _ukIv);
    final signPayload = jsonEncode({
      'emu': 0,
      'ou': 0,
      'it': installTs,
      'iit': installTs,
      'bs': 0,
      'uid': uid,
      'pc': 0,
      'tm': 81,
      'd8m': '0,0,0,0,0,0,0,4',
      'md': 'Redmi Note 12',
      'maker': 'Xiaomi',
      'osv': '14',
      'br': 95,
      'rpc': 0,
      'scc': 2,
      'plc': 6,
      'toc': 19,
      'tsc': 10,
      'ts': now,
      'pa': 1,
      'crec': 0,
      'nw': 2,
      'px': '0',
      'isp': '',
      'ai': _mobileSaid,
      'oa': _mobileOa,
      'dpc': 0,
      'dsc': 0,
      'qpc': 0,
      'apad': 0,
      'pk': 'com.babycloud.hanju',
    });
    final sign = _aesCbcEncryptBase64(
      signPayload,
      uidMd5.substring(0, 16),
      uidMd5.substring(16, 32),
    );
    return (
      uid: uid,
      headers: {
        'app': 'hj',
        'ch': 'xiaomi',
        'said': _mobileSaid!,
        'uk': uk,
        'vn': '6.8.2',
        'sign': sign,
        'User-Agent': 'HanjuTV/6.8.2 (Redmi Note 12; Android 14; Scale/2.00)',
        'vc': 'a_8280',
      },
    );
  }

  ({String uid, Map<String, String> headers}) _buildTvHeaders() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_tvUid == null || now - _tvInitTs >= _identityTtlMs) {
      const uidChars =
          '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';
      _tvUid = _randomFrom(uidChars, 20);
      _tvOa = _randomFrom('0123456789abcdef', 16);
      _tvInitTs = now;
    }
    final uid = _tvUid!;
    final uidMd5 = DanmakuCodec.md5Hex(uid);
    final di = _aesCbcEncryptBase64(uid, _ukKey, _ukIv);
    final rpPayload = jsonEncode({
      'emu': 0,
      'ou': 0,
      'it': _tvInitTs,
      'iit': _tvInitTs,
      'bs': 0,
      'uid': uid,
      'isp': '',
      'pc': 0,
      'tm': 50,
      'd8m': '0,0,0,0,0,0,14,7',
      'md': '23127PN0CC',
      'dn': '',
      'osv': '16',
      'br': 50,
      'rpc': 0,
      'scc': 1,
      'plc': 1,
      'toc': 5,
      'tsc': 7,
      'ts': now,
      'nw': 2,
      'px': '0',
      'ai': _tvSaid,
      'oa': _tvOa,
      'dpc': 0,
      'dsc': 0,
      'qpc': 0,
      'apad': 0,
    });
    final rp = _aesCbcEncryptBase64(
      rpPayload,
      uidMd5.substring(0, 16),
      uidMd5.substring(16, 32),
    );
    return (
      uid: uid,
      headers: {
        'version': 'a_22570',
        'version-name': '1.7.2',
        'channel': 'xiaomi',
        'app-type': 'ztv',
        'User-Agent': 'ZTV/1.7.2 (23127PN0CC; Android 16; Scale/2.00)',
        'said': _tvSaid,
        'di': di,
        'token': '',
        'uid': '',
        'rp': rp,
      },
    );
  }

  Map<String, String> get _appHeaders => const {
        'vc': 'a_8280',
        'vn': '6.8.2',
        'ch': 'xiaomi',
        'app': 'hj',
        'User-Agent': 'HanjuTV/6.8.2 (Redmi Note 12; Android 14; Scale/2.00)',
      };

  Future<dynamic> _tvGet(String path, BuiltInDanmakuContext ctx) async {
    final info = _buildTvHeaders();
    final resp = await ctx.getJson(
      '$_tvHost$path',
      headers: info.headers,
      timeout: const Duration(seconds: 8),
    );
    return _decodeEncryptedPayload(resp, info.uid);
  }

  Future<void> _ensureMobileWarmed(BuiltInDanmakuContext ctx) async {
    if (_mobileWarmed) return;
    try {
      final info = _buildMobileHeaders();
      final data = await ctx.getJson(
        '$_appHost/api/common/configs',
        headers: info.headers,
        timeout: const Duration(seconds: 4),
      );
      if (data is Map && data['rescode'] == 0) {
        _mobileWarmed = true;
      }
    } catch (_) {}
  }

  List<Map<String, dynamic>> _extractSearchList(dynamic payload, String uid) {
    if (payload is! Map) return const [];
    final code = payload['rescode'] ?? payload['code'];
    if (code != null && int.tryParse(code.toString()) != 0) return const [];
    dynamic data = payload;
    if (payload['data'] is String && (payload['data'] as String).isNotEmpty) {
      data = _decodeEncryptedPayload(payload, uid);
    }
    if (data is! Map) return const [];
    final rawList = data['seriesData']?['seriesList'] ??
        data['seriesList'] ??
        data['seriesData']?['series'];
    if (rawList is! List) return const [];

    final out = <Map<String, dynamic>>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final sid = (item['sid'] ?? item['seriesId'] ?? item['id'] ?? '').toString().trim();
      final name = (item['name'] ?? item['title'] ?? item['seriesName'] ?? '').toString().trim();
      if (sid.isEmpty || name.isEmpty) continue;
      final imgObj = item['image'] is Map ? item['image'] as Map : const {};
      final thumb = (imgObj['thumb'] ?? imgObj['poster'] ?? imgObj['url'] ?? item['thumb'] ?? '')
          .toString();
      out.add({
        'sid': sid,
        'name': name,
        'category': item['category'],
        'publishTime': item['publishTime'] ?? item['releaseTime'] ?? item['year'],
        'updateTime': item['updateTime'],
        'thumb': thumb,
      });
    }
    return out;
  }

  Future<List<Map<String, dynamic>>> _searchS5(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      await _ensureMobileWarmed(ctx);
      final info = _buildMobileHeaders();
      final data = await ctx.getJson(
        '$_appHost/api/search/s5?k=${Uri.encodeQueryComponent(keyword)}&srefer=search_input&type=0&page=1',
        headers: info.headers,
        timeout: const Duration(seconds: 8),
      );
      return _extractSearchList(data, info.uid);
    } catch (_) {
      _mobileWarmed = false;
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> _searchTv(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final info = _buildTvHeaders();
      final data = await ctx.getJson(
        '$_tvHost/api/v1/aggregate/search?key=${Uri.encodeQueryComponent(keyword)}&scope=101&page=1',
        headers: info.headers,
        timeout: const Duration(seconds: 8),
      );
      return _extractSearchList(data, info.uid);
    } catch (_) {
      return const [];
    }
  }

  List<Map<String, dynamic>> _normalizeEpisodes(dynamic rawList) {
    if (rawList is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is! Map) continue;
      final pid = (item['pid'] ?? item['programId'] ?? item['episodeId'] ?? item['id'] ?? '')
          .toString()
          .trim();
      final eid = (item['eid'] ?? item['id'] ?? item['episodeId'] ?? '').toString().trim();
      if (pid.isEmpty && eid.isEmpty) continue;
      final serial = int.tryParse(
            (item['serialNo'] ?? item['serial_no'] ?? item['sort'] ?? item['episodeNo'] ?? '')
                .toString(),
          ) ??
          (i + 1);
      out.add({
        'pid': pid,
        'eid': eid,
        'serialNo': serial > 0 ? serial : (i + 1),
        'title': (item['title'] ?? item['name'] ?? item['programName'] ?? '').toString().trim(),
      });
    }
    out.sort((a, b) => (a['serialNo'] as int).compareTo(b['serialNo'] as int));
    return out;
  }

  Future<List<Map<String, dynamic>>> _getHxqEpisodes(
    String sid,
    BuiltInDanmakuContext ctx,
  ) async {
    final endpoints = [
      '$_appHost/api/series/detail?sid=$sid',
      '$_appHost/api/series2/episodes?sid=$sid&refer=${Uri.encodeQueryComponent(_defaultRefer)}',
      '$_appHost/api/series/programs_v2?sid=$sid',
    ];
    for (var idx = 0; idx < endpoints.length; idx++) {
      try {
        final data = await ctx.getJson(
          endpoints[idx],
          headers: _appHeaders,
          timeout: const Duration(seconds: 7),
        );
        if (data is! Map) continue;
        final list = <dynamic>[];
        if (idx == 0 && data['playItems'] is List) {
          list.addAll(data['playItems'] as List);
        } else {
          if (data['programs'] is List) list.addAll(data['programs'] as List);
          if (data['episodes'] is List) list.addAll(data['episodes'] as List);
          if (data['qxkPrograms'] is List) list.addAll(data['qxkPrograms'] as List);
        }
        final eps = _normalizeEpisodes(list).where((e) => (e['pid'] as String).isNotEmpty).toList();
        if (eps.isNotEmpty) return eps;
      } catch (_) {}
    }
    return const [];
  }

  Future<List<Map<String, dynamic>>> _getTvEpisodes(
    String sid,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final decoded = await _tvGet('/api/v1/series/detail/query?sid=$sid', ctx);
      if (decoded is! Map) return const [];
      return _normalizeEpisodes(decoded['episodes'])
          .where((e) => (e['eid'] as String).isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static String _encodeMergedId(String hxqPid, String tvEid) {
    final json = jsonEncode({'hxq': hxqPid, 'tv': tvEid});
    final b64 = base64UrlEncode(utf8.encode(json)).replaceAll('=', '');
    return 'hanjutv:merge:$b64';
  }

  int? _extractYear(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    final y4 = _yearPrefixRe.firstMatch(s);
    if (y4 != null) return int.tryParse(y4.group(1)!);
    final numVal = int.tryParse(s);
    if (numVal != null && numVal > 100000000) {
      final ms = numVal > 10000000000 ? numVal : numVal * 1000;
      final y = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).year;
      if (y >= 1900 && y <= 2100) return y;
    }
    return null;
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword);
    if (cleanKw.isEmpty) return const [];

    final pair = await Future.wait([
      _searchS5(cleanKw, ctx),
      _searchTv(cleanKw, ctx),
    ]);
    final s5List = pair[0];
    final tvList = pair[1];

    // Filter to keyword matches and pair matching titles between S5 & TV
    final s5Matched = s5List
        .where(
          (e) => DanmakuSourceHelpers.titleMatches(
            e['name']?.toString(),
            cleanKw,
            targetSeason: targetSeason,
          ),
        )
        .toList();
    final tvMatched = tvList
        .where(
          (e) => DanmakuSourceHelpers.titleMatches(
            e['name']?.toString(),
            cleanKw,
            targetSeason: targetSeason,
          ),
        )
        .toList();

    if (s5Matched.isEmpty && tvMatched.isEmpty) return const [];

    final tvByName = <String, Map<String, dynamic>>{};
    for (final t in tvMatched) {
      final norm = t['name'].toString().trim();
      tvByName.putIfAbsent(norm, () => t);
    }

    final candidates = <({Map<String, dynamic> primary, String? tvSid, String variant})>[];
    final usedTvSids = <String>{};

    for (final s in s5Matched) {
      final norm = s['name'].toString().trim();
      final matchedTv = tvByName[norm];
      if (matchedTv != null && !usedTvSids.contains(matchedTv['sid'])) {
        final tvSid = matchedTv['sid'].toString();
        usedTvSids.add(tvSid);
        candidates.add((primary: s, tvSid: tvSid, variant: 'merged'));
      } else {
        candidates.add((primary: s, tvSid: null, variant: 'hxq'));
      }
    }
    for (final t in tvMatched) {
      if (!usedTvSids.contains(t['sid'])) {
        candidates.add((primary: t, tvSid: t['sid'].toString(), variant: 'tv'));
      }
    }

    final entries = await DanmakuSourceHelpers.runBatched(
      candidates.take(8).toList(),
      (cand) async {
        final primarySid = cand.primary['sid'].toString();
        final hxqEps = (cand.variant == 'hxq' || cand.variant == 'merged')
            ? await _getHxqEpisodes(primarySid, ctx)
            : const <Map<String, dynamic>>[];
        final tvEps = (cand.variant == 'tv' || cand.variant == 'merged') && cand.tvSid != null
            ? await _getTvEpisodes(cand.tvSid!, ctx)
            : const <Map<String, dynamic>>[];

        final hxqByNo = {for (final e in hxqEps) e['serialNo'] as int: e};
        final tvByNo = {for (final e in tvEps) e['serialNo'] as int: e};
        final allNos = {...hxqByNo.keys, ...tvByNo.keys}.toList()..sort();
        if (allNos.isEmpty) return null;

        final animeKey = cand.variant == 'merged'
            ? 'hxq:$primarySid|tv:${cand.tvSid}'
            : '${cand.variant}:$primarySid';

        final links = <BuiltInEpisodeLink>[];
        for (var i = 0; i < allNos.length; i++) {
          final no = allNos[i];
          final h = hxqByNo[no];
          final t = tvByNo[no];
          final rawTitle = (h?['title'] ?? t?['title'] ?? '').toString().trim();
          final epTitle = rawTitle.isNotEmpty ? '第$no集：$rawTitle' : '第$no集';
          late final String url;
          if (h != null && t != null) {
            url = _encodeMergedId(h['pid'].toString(), t['eid'].toString());
          } else if (h != null) {
            url = 'hanjutv:hxq:${h['pid']}';
          } else if (t != null) {
            url = 'hanjutv:tv:${t['eid']}';
          } else {
            continue;
          }
          links.add(
            DanmakuSourceHelpers.makeEpisodeLink(
              sourceKey: key,
              animeKey: animeKey,
              index: i,
              title: '【hanjutv】 $epTitle',
              url: url,
              platform: key,
              sort: '$no',
            ),
          );
        }
        if (links.isEmpty) return null;

        final cateCode = int.tryParse((cand.primary['category'] ?? '').toString()) ?? 0;
        final cate = _cateMap[cateCode] ?? '韩剧';
        final year = _extractYear(cand.primary['publishTime']) ??
            _extractYear(cand.primary['updateTime']) ??
            DateTime.now().year;
        final animeId = DanmakuCodec.stableNumericId('hanjutv:$animeKey');

        return BuiltInAnimeEntry(
          anime: DanmakuAnime(
            animeId: animeId,
            animeTitle: '${cand.primary['name']}($year)【$cate】from hanjutv',
            type: cate,
            typeDescription: cate,
            imageUrl: (cand.primary['thumb'] ?? '').toString(),
            startDate: DanmakuCodec.generateValidStartDate(year),
            episodeCount: links.length,
            source: key,
            bangumiId: animeKey,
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
  }

  @override
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    if (bangumiId.contains('|tv:')) {
      final parts = bangumiId.split('|');
      final hxqSid = parts[0].replaceFirst('hxq:', '');
      final tvSid = parts[1].replaceFirst('tv:', '');
      final hxqEps = await _getHxqEpisodes(hxqSid, ctx);
      final tvEps = await _getTvEpisodes(tvSid, ctx);
      final hxqByNo = {for (final e in hxqEps) e['serialNo'] as int: e};
      final tvByNo = {for (final e in tvEps) e['serialNo'] as int: e};
      final allNos = {...hxqByNo.keys, ...tvByNo.keys}.toList()..sort();
      return [
        for (var i = 0; i < allNos.length; i++)
          DanmakuSourceHelpers.makeEpisodeLink(
            sourceKey: key,
            animeKey: bangumiId,
            index: i,
            title: '【hanjutv】 第${allNos[i]}集',
            url: (hxqByNo[allNos[i]] != null && tvByNo[allNos[i]] != null)
                ? _encodeMergedId(
                    hxqByNo[allNos[i]]!['pid'].toString(),
                    tvByNo[allNos[i]]!['eid'].toString(),
                  )
                : (hxqByNo[allNos[i]] != null
                    ? 'hanjutv:hxq:${hxqByNo[allNos[i]]!['pid']}'
                    : 'hanjutv:tv:${tvByNo[allNos[i]]!['eid']}'),
            platform: key,
            sort: '${allNos[i]}',
          ),
      ];
    }
    if (bangumiId.startsWith('tv:')) {
      final eps = await _getTvEpisodes(bangumiId.substring(3), ctx);
      return [
        for (var i = 0; i < eps.length; i++)
          DanmakuSourceHelpers.makeEpisodeLink(
            sourceKey: key,
            animeKey: bangumiId,
            index: i,
            title: '【hanjutv】 第${eps[i]['serialNo']}集',
            url: 'hanjutv:tv:${eps[i]['eid']}',
            platform: key,
            sort: '${eps[i]['serialNo']}',
          ),
      ];
    }
    final hxqSid = bangumiId.replaceFirst('hxq:', '');
    final eps = await _getHxqEpisodes(hxqSid, ctx);
    return [
      for (var i = 0; i < eps.length; i++)
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: bangumiId,
          index: i,
          title: '【hanjutv】 第${eps[i]['serialNo']}集',
          url: 'hanjutv:hxq:${eps[i]['pid']}',
          platform: key,
          sort: '${eps[i]['serialNo']}',
        ),
    ];
  }

  Future<List<Map<String, dynamic>>> _fetchHxqDanmu(
    String pid,
    BuiltInDanmakuContext ctx,
  ) async {
    const headers = {
      'Content-Type': 'application/json',
      'User-Agent':
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.124 Safari/537.36',
    };
    for (final host in _danmuHosts) {
      final list = <Map<String, dynamic>>[];
      try {
        var prevId = 0;
        var fromAxis = 0;
        var toAxis = _danmuWindowMs;
        var page = 0;
        while (fromAxis < _maxAxis && page < 120) {
          final data = await ctx.getJson(
            '$host/api/danmu/playItem/list?pid=$pid&prevId=$prevId&fromAxis=$fromAxis&toAxis=$toAxis&offset=0',
            headers: headers,
            timeout: const Duration(seconds: 7),
          );
          page++;
          if (data is! Map) break;
          final pageItems = data['danmus'];
          if (pageItems is List) {
            for (final item in pageItems) {
              if (item is Map) list.add(Map<String, dynamic>.from(item));
            }
          }
          final more = data['more'] == 1 || data['more'] == true || data['more'] == '1';
          final nextAxis = int.tryParse((data['nextAxis'] ?? '').toString()) ?? _maxAxis;
          final lastId = int.tryParse((data['lastId'] ?? '').toString()) ?? prevId;
          if (nextAxis <= fromAxis || nextAxis >= _maxAxis) break;
          if (lastId > prevId) prevId = lastId;
          fromAxis = nextAxis;
          if (more) continue;
          if (pageItems is! List || pageItems.isEmpty) break;
          toAxis = fromAxis + _danmuWindowMs;
        }
        if (list.isNotEmpty) return list;
      } catch (_) {
        if (list.isNotEmpty) return list;
      }
    }
    return const [];
  }

  Future<List<Map<String, dynamic>>> _fetchTvDanmu(
    String eid,
    BuiltInDanmakuContext ctx,
  ) async {
    final list = <Map<String, dynamic>>[];
    var prevId = 0;
    var fromAxis = 0;
    var page = 0;
    while (fromAxis < _maxAxis && page < 80) {
      try {
        final data = await _tvGet(
          '/api/v1/bulletchat/episode/get?eid=$eid&prevId=$prevId&fromAxis=$fromAxis&toAxis=$_maxAxis&offset=0',
          ctx,
        );
        page++;
        if (data is! Map) break;
        final pageItems = data['bulletchats'];
        if (pageItems is List) {
          for (final item in pageItems) {
            if (item is Map) list.add(Map<String, dynamic>.from(item));
          }
        }
        final more = data['more'] == 1 || data['more'] == true || data['more'] == '1';
        final nextAxis = int.tryParse((data['nextAxis'] ?? '').toString()) ?? _maxAxis;
        final lastId = int.tryParse((data['lastId'] ?? '').toString()) ?? prevId;
        if (nextAxis <= fromAxis || nextAxis >= _maxAxis) break;
        if (lastId > prevId) prevId = lastId;
        fromAxis = nextAxis;
        if (!more) prevId = 0;
        if ((pageItems is! List || pageItems.isEmpty) && !more) break;
      } catch (_) {
        break;
      }
    }
    return list;
  }

  List<DanmakuComment> _convertComments(
    List<Map<String, dynamic>> items,
    String sourceLabel,
  ) {
    final out = <DanmakuComment>[];
    for (final c in items) {
      final text = (c['con'] ?? '').toString().trim();
      if (text.isEmpty) continue;
      final tMs = (c['t'] is num)
          ? (c['t'] as num).toDouble()
          : (double.tryParse((c['t'] ?? '').toString()) ?? 0.0);
      final tp = int.tryParse((c['tp'] ?? '').toString()) ?? 1;
      final mode = tp == 2 ? 5 : tp;
      final color = int.tryParse((c['sc'] ?? '').toString()) ?? 0xFFFFFF;
      final cid = int.tryParse((c['did'] ?? '').toString()) ?? 0;
      out.add(
        DanmakuSourceHelpers.buildComment(
          timeSec: tMs / 1000.0,
          text: text,
          mode: mode,
          colorRgb: color,
          sourceTag: sourceLabel,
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
    var raw = episodeUrlOrId.trim();
    if (raw.startsWith('hanjutv:')) raw = raw.substring('hanjutv:'.length);
    if (raw.isEmpty) return const [];

    if (raw.startsWith('merge:')) {
      try {
        var b64 = raw.substring('merge:'.length);
        while (b64.length % 4 != 0) {
          b64 += '=';
        }
        final decoded = jsonDecode(utf8.decode(base64Url.decode(b64)));
        if (decoded is Map) {
          final hxqId = (decoded['hxq'] ?? '').toString().trim();
          final tvId = (decoded['tv'] ?? '').toString().trim();
          final pair = await Future.wait([
            if (hxqId.isNotEmpty) _fetchHxqDanmu(hxqId, ctx) else Future.value(const <Map<String, dynamic>>[]),
            if (tvId.isNotEmpty) _fetchTvDanmu(tvId, ctx) else Future.value(const <Map<String, dynamic>>[]),
          ]);
          return await DanmakuSourceHelpers.dedupAndSortAsync([
            ..._convertComments(pair[0], '韩小圈'),
            ..._convertComments(pair[1], '极速版'),
          ]);
        }
      } catch (_) {}
    }

    if (raw.startsWith('tv:')) {
      final tvId = raw.substring(3).trim();
      final items = await _fetchTvDanmu(tvId, ctx);
      return DanmakuSourceHelpers.dedupAndSortAsync(
        _convertComments(items, '极速版'),
      );
    }

    final hxqId = raw.startsWith('hxq:') ? raw.substring(4).trim() : raw;
    var items = await _fetchHxqDanmu(hxqId, ctx);
    if (items.isNotEmpty) {
      return DanmakuSourceHelpers.dedupAndSortAsync(
        _convertComments(items, '韩小圈'),
      );
    }
    items = await _fetchTvDanmu(hxqId, ctx);
    return DanmakuSourceHelpers.dedupAndSortAsync(
      _convertComments(items, '极速版'),
    );
  }
}
