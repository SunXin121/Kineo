import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

// =============================================================================
// 1. Migu Video (咪咕视频)
// =============================================================================

class MiguDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'migu';

  @override
  String get displayName => '咪咕视频';

  static const String _defaultGatewayKey =
      'vwwLu7e6ug4HAQMAug8CsA8HD7oHDwuxAg4HAQG6DLA=';
  static const List<int> _nibbleSub = [
    3, 5, 7, 0, 15, 10, 13, 1, 11, 14, 4, 6, 9, 12, 8, 2,
  ];
  static final RegExp _wsRe = RegExp(r'\s+');

  static final Uint8List _derivedGatewayKey = () {
    final sourceKey = base64Decode(_defaultGatewayKey);
    final derived = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      final v = sourceKey[i];
      derived[i] = (_nibbleSub[v >>> 4] << 4) | _nibbleSub[v & 0x0f];
    }
    return derived;
  }();

  static String? decryptGatewayPayload(String encryptedB64) {
    try {
      final compact = encryptedB64.contains(_wsRe)
          ? encryptedB64.replaceAll(_wsRe, '')
          : encryptedB64;
      final cipherBytes = base64Decode(compact);
      if (cipherBytes.isEmpty || cipherBytes.length % 16 != 0) return null;

      final decrypted =
          DanmakuCodec.aesEcbDecrypt(cipherBytes, _derivedGatewayKey);
      final unpadded = DanmakuCodec.pkcs7Unpad(decrypted);
      return utf8.decode(unpadded);
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> fetchProgramEpisodes(
    String infoUrl,
    BuiltInDanmakuContext ctx,
  ) async {
    try {
      final data = await ctx.getJson(infoUrl);
      final inner = (data is Map ? (data['body'] as Map?) : null)?['data'];
      if (inner is! Map) return const [];
      if (inner['datas'] is List && (inner['datas'] as List).isNotEmpty) {
        return (inner['datas'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      final playing = inner['playing'];
      if (playing is Map && playing['pID'] != null) {
        return [
          {'name': inner['name'] ?? '正片', 'pID': playing['pID']},
        ];
      }
    } catch (_) {}
    return const [];
  }

  Future<BuiltInAnimeEntry?> buildEntryFromContentInfo({
    required String contentInfoUrl,
    required String title,
    required String type,
    required String year,
    String imageUrl = '',
    String? epsId,
    required BuiltInDanmakuContext ctx,
  }) async {
    final eps = await fetchProgramEpisodes(contentInfoUrl, ctx);
    if (eps.isEmpty) return null;

    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < eps.length; i++) {
      final ep = eps[i];
      final pId = (ep['pID'] ?? '').toString().trim();
      if (pId.isEmpty) continue;
      final name = (ep['name'] ?? '第${i + 1}集').toString().trim();
      final groupId = (epsId != null && epsId.isNotEmpty) ? epsId : pId;
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: groupId,
          index: i,
          title: '【migu】 $name',
          url:
              'https://webapi.miguvideo.com/gateway/live_barrage/videox/barrage/v2/list/$groupId/$pId',
          platform: 'migu',
          sort: '${i + 1}',
        ),
      );
    }
    if (links.isEmpty) return null;

    final idKey = (epsId != null && epsId.isNotEmpty)
        ? epsId
        : (eps.first['pID'] ?? contentInfoUrl).toString();
    return BuiltInAnimeEntry(
      anime: DanmakuAnime(
        animeId: DanmakuCodec.stableNumericId('migu:$idKey'),
        bangumiId: contentInfoUrl,
        animeTitle: '$title(${year.isEmpty ? 'N/A' : year})【$type】from migu',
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
    const searchUrl = 'https://jadeite.migu.cn/search/v3/open-search';
    final payload = {
      'appVersion': '6.1.1.00',
      'ct': 101,
      'isCorrectWord': 1,
      'k': keyword,
      'mediaSource': 9000000,
      'packId':
          '1002581,1002601,1003861,1003862,1003863,1003864,1003865,1003866,1004041,1004121,1004261,1004262,1004281,1004321,1004421,1004422,1002781,1004301,1004641,1004761,1005061,1005261,1005301,1005321,1005361,1005362,1005341,1005342,1005521,1005722,1005721,1015749,1015761,1015760,1015762,1015763,1015768,1015786,1015790,1015812,1015813,1015814,1015815,1015816,1015817,1015820,1015819,1015821',
      'pageIdx': 1,
      'pageSize': 20,
      'sid': '1X4A395AL3XS3UV5MT8PQ1L5JUYK6KFM8VKDSDD48S5Y7YX5WY1MOUHRT6512988',
      'copyrightTerminal': 3,
      'searchScene': 2,
      'uiVersion': 'A3.26.0',
    };
    try {
      final data = await ctx.postJson(
        searchUrl,
        payload,
        headers: const {
          'Origin': 'https://www.miguvideo.com',
          'Referer': 'https://www.miguvideo.com/',
          'appId': 'miguvideo',
          'terminalId': 'www',
        },
      );
      final list = (data is Map ? (data['body'] as Map?) : null)?['contentInfoList'];
      if (list is! List) return const [];

      final candidates = <Map<String, dynamic>>[];
      for (final item in list) {
        if (item is! Map) continue;
        final asset = item['shortMediaAsset'];
        if (asset is! Map || asset['isLong'] != true) continue;
        final name = (asset['name'] ?? '').toString().trim();
        if (!DanmakuSourceHelpers.titleMatches(
          name,
          keyword,
          targetSeason: targetSeason,
        )) {
          continue;
        }
        String? epId;
        final extra = asset['extraData'];
        if (extra is Map &&
            extra['episodes'] is List &&
            (extra['episodes'] as List).isNotEmpty) {
          epId = (extra['episodes'] as List).first.toString();
        }
        epId ??= asset['pID']?.toString();
        if (epId == null || epId.isEmpty) continue;
        candidates.add({
          'name': name,
          'type': (asset['contDisplayName'] ?? '剧集').toString(),
          'year': (asset['year'] ?? '').toString().trim(),
          'img': ((asset['h5pics'] as Map?)?['highResolutionV'] ?? '').toString(),
          'url': 'https://v3-sc.miguvideo.com/program/v4/cont/content-info/$epId/1',
          'epsId': epId,
        });
      }

      final entries = await DanmakuSourceHelpers.runBatched(
        candidates.take(6).toList(),
        (c) => buildEntryFromContentInfo(
          contentInfoUrl: c['url'].toString(),
          title: c['name'].toString(),
          type: c['type'].toString(),
          year: c['year'].toString(),
          imageUrl: c['img'].toString(),
          epsId: c['epsId'].toString(),
          ctx: ctx,
        ),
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
    final entry = await buildEntryFromContentInfo(
      contentInfoUrl: bangumiId,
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
    final baseUrl = episodeUrlOrId.split('?').first;
    final segs = baseUrl.split('/').where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return const [];
    final itemId = segs.last;

    double durationSec = 0;
    String epsId = itemId;
    try {
      final detail = await ctx.getJson(
        'https://v3-sc.miguvideo.com/program/v4/cont/content-info/$itemId/1',
      );
      final d = (detail is Map ? (detail['body'] as Map?) : null)?['data'];
      if (d is Map) {
        durationSec = DanmakuCodec.parseTimeToSeconds(
          (d['playing'] as Map?)?['duration'],
        );
        if ((d['epsID'] ?? '').toString().isNotEmpty) {
          epsId = d['epsID'].toString();
        }
      }
    } catch (_) {}
    if (durationSec <= 0) return const [];

    final urls = <String>[];
    for (var start = 0; start < durationSec; start += 30) {
      final end = math.min(start + 30, durationSec.ceil());
      urls.add(
        'https://webapi.miguvideo.com/gateway/live_barrage/videox/barrage/v2/list/$epsId/$itemId/$start/$end/020',
      );
    }

    final batches = await DanmakuSourceHelpers.runBatched(
      urls,
      (url) async {
        final rawText = await ctx.getText(
          url,
          headers: const {'appCode': 'miguvideo_default_h5'},
        );
        if (rawText.trim().isEmpty) return const <Map<String, dynamic>>[];
        final decodedStr = decryptGatewayPayload(rawText) ?? rawText;
        final parsed = jsonDecode(decodedStr);
        final list =
            (parsed is Map ? (parsed['body'] as Map?) : null)?['result'];
        if (list is List) {
          return list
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
      for (final c in batch) {
        final msg = (c['msg'] ?? '').toString().trim();
        if (msg.isEmpty) continue;
        final playtime =
            double.tryParse((c['playtime'] ?? '0').toString()) ?? 0.0;
        final color = DanmakuCodec.hexColorToInt(c['textcolor']?.toString());
        final cid = int.tryParse((c['cid'] ?? '0').toString()) ?? 0;
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: playtime,
            text: msg,
            colorRgb: color,
            sourceTag: 'migu',
            cid: cid,
          ),
        );
      }
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(out);
  }
}

// =============================================================================
// 2. Sohu Video (搜狐视频)
// =============================================================================

class SohuDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'sohu';

  @override
  String get displayName => '搜狐视频';

  static const String _searchSecret = 'vxWaXm3C5SA9&fpc';
  static final RegExp _angleMarksRe = RegExp(r'<<<|>>>');
  static final RegExp _sohuPairRe = RegExp(r'(?:^|[/:])(\d{4,}):(\d+)$');
  static final RegExp _sohuVid1Re = RegExp(
    r'''(?:vid|videoId)\s*["']?\s*[:=]\s*["']?(\d+)''',
    caseSensitive: false,
  );
  static final RegExp _sohuVid2Re =
      RegExp(r'vid="(\d+)"', caseSensitive: false);
  static final RegExp _sohuAid1Re = RegExp(
    r'''id="aid"[^>]*value=['"](\d+)['"]''',
    caseSensitive: false,
  );
  static final RegExp _sohuAid2Re = RegExp(
    r'''playlistId\s*=\s*["'](\d+)["']''',
    caseSensitive: false,
  );

  Future<Map<String, dynamic>?> _fetchPlaylist(
    String aid,
    BuiltInDanmakuContext ctx,
  ) async {
    final url =
        'https://pl.hd.sohu.com/videolist?playlistid=$aid&api_key=f351515304020cad28c92f70f002261c';
    try {
      final raw = await ctx.getText(
        url,
        headers: const {'Referer': 'https://tv.sohu.com/'},
      );
      var s = raw.trim();
      if (s.startsWith('jsonp')) {
        final start = s.indexOf('(');
        final end = s.lastIndexOf(')');
        if (start >= 0 && end > start) s = s.substring(start + 1, end);
      }
      final decoded = jsonDecode(s);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    final fpc = DanmakuCodec.md5Hex('sohu-${math.Random().nextDouble()}$ts');
    final params = <String, String>{
      'key': keyword,
      'type': '1',
      'page': '1',
      'page_size': '20',
      'user_id': '',
      'tabsChosen': '0',
      'poster': '4',
      'tuple': '6',
      'extSource': '1',
      'show_star_detail': '3',
      'pay': '1',
      'hl': '3',
      'uid': '${DateTime.now().millisecondsSinceEpoch}000',
      'passport': '',
      'plat': '-1',
      'ssl': '0',
      'fpc': fpc,
      'timeStamp': ts,
      'code': DanmakuCodec.md5Hex('$ts$fpc$_searchSecret'),
    };
    try {
      final data = await ctx.getJson(
        'https://m.so.tv.sohu.com/search/pc/keyword?${DanmakuCodec.buildQueryString(params)}',
        headers: const {
          'Referer': 'https://tv.sohu.com/',
          'Origin': 'https://tv.sohu.com',
        },
      );
      final items = (data is Map ? (data['data'] as Map?) : null)?['items'];
      if (items is! List) return const [];

      final candidates = <Map<String, dynamic>>[];
      for (final it in items) {
        if (it is! Map) continue;
        if (it['is_trailer'] == 1) continue;
        if (it['corner_mark'] is Map &&
            (it['corner_mark'] as Map)['text'] == '预告') {
          continue;
        }
        final mediaId = (it['aid'] ?? it['vid'] ?? '').toString().trim();
        final albumName =
            (it['album_name'] ?? it['video_name'] ?? '').toString();
        final title = albumName.replaceAll(_angleMarksRe, '').trim();
        if (mediaId.isEmpty ||
            !DanmakuSourceHelpers.titleMatches(
              title,
              keyword,
              targetSeason: targetSeason,
            )) {
          continue;
        }
        candidates.add({
          'mediaId': mediaId,
          'title': title,
          'type': (it['type_name'] ?? it['type'] ?? '剧集').toString(),
          'year': (it['year'] ?? it['year_name'] ?? '').toString(),
          'imageUrl': (it['ver_big_pic'] ?? it['album_pic'] ?? '').toString(),
        });
      }

      final entries = await DanmakuSourceHelpers.runBatched(
        candidates.take(6).toList(),
        (c) async {
          final aid = c['mediaId'].toString();
          final pl = await _fetchPlaylist(aid, ctx);
          final videos = pl?['videos'];
          if (videos is! List || videos.isEmpty) return null;
          final links = <BuiltInEpisodeLink>[];
          for (var i = 0; i < videos.length; i++) {
            final v = videos[i];
            if (v is! Map) continue;
            final vid = (v['vid'] ?? '').toString().trim();
            if (vid.isEmpty) continue;
            final epTitle =
                (v['video_name'] ?? v['name'] ?? '第${i + 1}集').toString().trim();
            var url = (v['url_html5'] ?? v['pageUrl'] ?? '').toString().trim();
            if (url.isEmpty) {
              url = 'https://tv.sohu.com/v/$vid.html?vid=$vid&aid=$aid';
            } else {
              if (url.startsWith('http://')) {
                url = url.replaceFirst('http://', 'https://');
              }
              if (!url.contains('vid=')) {
                url = '$url${url.contains('?') ? '&' : '?'}vid=$vid&aid=$aid';
              }
            }
            links.add(
              DanmakuSourceHelpers.makeEpisodeLink(
                sourceKey: key,
                animeKey: aid,
                index: i,
                title: '【sohu】 $epTitle',
                url: url,
                platform: 'sohu',
                sort: '${i + 1}',
              ),
            );
          }
          if (links.isEmpty) return null;
          final year = c['year'].toString();
          final type = c['type'].toString();
          return BuiltInAnimeEntry(
            anime: DanmakuAnime(
              animeId: DanmakuCodec.stableNumericId('sohu:$aid'),
              bangumiId: aid,
              animeTitle:
                  '${c['title']}(${year.isEmpty ? 'N/A' : year})【$type】from sohu',
              type: type,
              typeDescription: type,
              imageUrl: c['imageUrl'].toString(),
              startDate: DanmakuCodec.generateValidStartDate(year),
              episodeCount: links.length,
              source: key,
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
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    String? vid;
    String aid = '0';

    final pair = _sohuPairRe.firstMatch(episodeUrlOrId);
    if (pair != null) {
      vid = pair.group(1);
      aid = pair.group(2)!;
    } else {
      final uri = Uri.tryParse(episodeUrlOrId);
      if (uri != null) {
        vid = uri.queryParameters['vid'] ?? uri.queryParameters['videoId'];
        aid = uri.queryParameters['aid'] ??
            uri.queryParameters['albumId'] ??
            '0';
      }
      if (vid == null || vid.isEmpty) {
        try {
          final html = await ctx.getText(episodeUrlOrId);
          vid = _sohuVid1Re.firstMatch(html)?.group(1) ??
              _sohuVid2Re.firstMatch(html)?.group(1);
          aid = _sohuAid1Re.firstMatch(html)?.group(1) ??
              _sohuAid2Re.firstMatch(html)?.group(1) ??
              aid;
        } catch (_) {}
      }
    }
    if (vid == null || vid.isEmpty) return const [];

    var duration = 0;
    if (aid != '0') {
      final pl = await _fetchPlaylist(aid, ctx);
      if (pl?['videos'] is List) {
        for (final v in pl!['videos'] as List) {
          if (v is Map && v['vid']?.toString() == vid) {
            duration = int.tryParse((v['playLength'] ?? '0').toString()) ?? 0;
            break;
          }
        }
      }
    }
    final maxTime = duration > 0 ? duration : 7200;
    final segUrls = <String>[];
    for (var start = 0; start < maxTime; start += 300) {
      final end = math.min(start + 300, maxTime);
      segUrls.add(
        'https://api.danmu.tv.sohu.com/dmh5/dmListAll?act=dmlist_v2&vid=$vid&aid=$aid&pct=2&time_begin=$start&time_end=$end&dct=1&request_from=h5_js',
      );
    }

    final batches = await DanmakuSourceHelpers.runBatched(
      segUrls,
      (url) async {
        final data = await ctx.getJson(
          url,
          headers: const {'Referer': 'https://tv.sohu.com/'},
        );
        final list = (data is Map ? (data['info'] as Map?) : null)?['comments'];
        if (list is List) {
          return list
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        return const <Map<String, dynamic>>[];
      },
      maxConcurrent: 10,
      isCancelled: () => ctx.cancelled,
    );

    final out = <DanmakuComment>[];
    for (final batch in batches) {
      for (final c in batch) {
        final content = (c['c'] ?? '').toString().trim();
        if (content.isEmpty) continue;
        final timeSec = double.tryParse((c['v'] ?? '0').toString()) ?? 0.0;
        var color = 0xFFFFFF;
        var mode = 1;
        if (c['t'] is Map) {
          final tm = c['t'] as Map;
          if (tm['c'] != null) color = DanmakuCodec.hexColorToInt(tm['c'].toString());
          if (tm['p'] == 4) {
            mode = 5;
          } else if (tm['p'] == 5) {
            mode = 4;
          }
        }
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: timeSec,
            text: content,
            mode: mode,
            colorRgb: color,
            sourceTag: 'sohu',
          ),
        );
      }
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(out);
  }
}

// =============================================================================
// 3. Leshi Video (乐视视频)
// =============================================================================

class LeshiDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'leshi';

  @override
  String get displayName => '乐视视频';

  static const Map<String, String> _typeMap = {
    'tv': '电视剧',
    'movie': '电影',
    'cartoon': '动漫',
    'comic': '动漫',
  };

  static final RegExp _soDetailRe = RegExp(
    r'<div class="So-detail[^"]*"[^>]*data-info="(\{.*?\})"[^>]*>',
  );
  static final RegExp _jsKeyRe = RegExp(r'([{,])(\w+):');
  static final RegExp _h1TitleRe =
      RegExp(r'<h1>[\s\S]*?<a[^>]*title="([^"]*)"');
  static final RegExp _year1Re =
      RegExp(r'(?:年份|上映时间)：</b>.*?>(\d{4})</a>');
  static final RegExp _year2Re = RegExp(r'_y(\d{4})_');
  static final RegExp _imgSrcRe =
      RegExp(r'<img[^>]*(?:src|data-src)="([^"]+)"');
  static final RegExp _vplayLinkRe = RegExp(
    r'''href=["']((?:https?:)?//www\.le\.com/ptv/vplay/(\d+)\.html)[^"']*["'][^>]*>([^<]*)</a>''',
  );
  static final RegExp _previewRe =
      RegExp(r'预告|preview', caseSensitive: false);
  static final RegExp _vplayIdRe = RegExp(r'/vplay/(\d+)\.html');
  static final RegExp _durationRe = RegExp(
    r'''duration['"]?\s*:\s*['"]?(\d{2}):(\d{2}):(\d{2})['"]?|duration['"]?\s*:\s*['"]?(\d{2}):(\d{2})['"]?|duration['"]?\s*:\s*(\d+)''',
  );
  static final RegExp _vjsJsonpRe = RegExp(r'vjs_\d+\((.*)\)');

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final qs = DanmakuCodec.buildQueryString({
      'wd': keyword,
      'from': 'pc',
      'ref': 'click',
      'click_area': 'search_button',
      'query': keyword,
      'is_default_query': '0',
      'module': 'search_rst_page',
    });
    try {
      final html = await ctx.getText(
        'https://so.le.com/s?$qs',
        headers: const {'Referer': 'https://so.le.com/'},
      );
      final candidates = <Map<String, dynamic>>[];
      for (final m in _soDetailRe.allMatches(html)) {
        try {
          var raw = m.group(1)!.replaceAll("'", '"');
          raw = raw.replaceAllMapped(
            _jsKeyRe,
            (km) => '${km.group(1)}"${km.group(2)}":',
          );
          final info = jsonDecode(raw);
          if (info is! Map) continue;
          final pid = (info['pid'] ?? '').toString().trim();
          if (pid.isEmpty) continue;

          final endPos = math.min(m.start + 3000, html.length);
          final block = html.substring(m.start, endPos);
          final title = _h1TitleRe.firstMatch(block)?.group(1)?.trim() ??
              (info['keyWord'] ?? '').toString().trim();
          if (!DanmakuSourceHelpers.titleMatches(
            title,
            keyword,
            targetSeason: targetSeason,
          )) {
            continue;
          }
          final year = _year1Re.firstMatch(block)?.group(1) ??
              _year2Re.firstMatch(block)?.group(1) ??
              '';
          final img = _imgSrcRe.firstMatch(block)?.group(1) ?? '';
          candidates.add({
            'pid': pid,
            'title': title,
            'type': _typeMap[info['type']?.toString()] ?? '电视剧',
            'year': year,
            'imageUrl': img.startsWith('//') ? 'https:$img' : img,
          });
        } catch (_) {}
      }

      final entries = await DanmakuSourceHelpers.runBatched(
        candidates.take(5).toList(),
        (c) async {
          final pid = c['pid'].toString();
          String? pageHtml;
          for (final u in [
            'https://www.le.com/tv/$pid.html',
            'https://www.le.com/comic/$pid.html',
            'https://www.le.com/movie/$pid.html',
          ]) {
            try {
              final text = await ctx.getText(u, timeout: const Duration(seconds: 8));
              if (text.contains('/vplay/')) {
                pageHtml = text;
                break;
              }
            } catch (_) {}
          }
          if (pageHtml == null) return null;

          final seenVid = <String>{};
          final links = <BuiltInEpisodeLink>[];
          for (final vm in _vplayLinkRe.allMatches(pageHtml)) {
            final vid = vm.group(2)!;
            if (!seenVid.add(vid)) continue;
            var epTitle = vm.group(3)?.trim() ?? '';
            if (_previewRe.hasMatch(epTitle)) {
              continue;
            }
            if (epTitle.isEmpty) epTitle = '第${links.length + 1}集';
            var u = vm.group(1)!;
            if (u.startsWith('//')) u = 'https:$u';
            links.add(
              DanmakuSourceHelpers.makeEpisodeLink(
                sourceKey: key,
                animeKey: pid,
                index: links.length,
                title: '【leshi】 $epTitle',
                url: u,
                platform: 'leshi',
                sort: '${links.length + 1}',
              ),
            );
          }
          if (links.isEmpty) return null;
          final year = c['year'].toString();
          final type = c['type'].toString();
          return BuiltInAnimeEntry(
            anime: DanmakuAnime(
              animeId: DanmakuCodec.stableNumericId('leshi:$pid'),
              bangumiId: pid,
              animeTitle:
                  '${c['title']}(${year.isEmpty ? 'N/A' : year})【$type】from leshi',
              type: type,
              typeDescription: type,
              imageUrl: c['imageUrl'].toString(),
              startDate: DanmakuCodec.generateValidStartDate(year),
              episodeCount: links.length,
              source: key,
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
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final vid = _vplayIdRe.firstMatch(episodeUrlOrId)?.group(1) ??
        episodeUrlOrId.trim();
    if (vid.isEmpty) return const [];

    var duration = 2400;
    try {
      final html = await ctx.getText('https://www.le.com/ptv/vplay/$vid.html');
      final dm = _durationRe.firstMatch(html);
      if (dm != null) {
        if (dm.group(1) != null) {
          duration = int.parse(dm.group(1)!) * 3600 +
              int.parse(dm.group(2)!) * 60 +
              int.parse(dm.group(3)!);
        } else if (dm.group(4) != null) {
          duration = int.parse(dm.group(4)!) * 60 + int.parse(dm.group(5)!);
        } else if (dm.group(6) != null) {
          duration = int.parse(dm.group(6)!);
        }
      }
    } catch (_) {}

    final segCount = ((duration + 299) ~/ 300).clamp(1, 30);
    final urls = List<String>.generate(segCount, (i) {
      final start = i * 300;
      final end = math.min((i + 1) * 300, duration);
      return 'https://hd-my.le.com/danmu/list?vid=$vid&start=$start&end=$end&callback=vjs_${DateTime.now().millisecondsSinceEpoch}';
    });

    final batches = await DanmakuSourceHelpers.runBatched(
      urls,
      (url) async {
        final raw = await ctx.getText(url);
        final jm = _vjsJsonpRe.firstMatch(raw);
        if (jm == null) return const <Map<String, dynamic>>[];
        final parsed = jsonDecode(jm.group(1)!);
        final list =
            (parsed is Map && parsed['code'] == 200 && parsed['data'] is Map)
                ? (parsed['data'] as Map)['list']
                : null;
        if (list is List) {
          return list
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        return const <Map<String, dynamic>>[];
      },
      maxConcurrent: 10,
      isCancelled: () => ctx.cancelled,
    );

    const posMap = {4: 1, 3: 4, 1: 5, 2: 1};
    final out = <DanmakuComment>[];
    for (final batch in batches) {
      for (final c in batch) {
        final text = (c['txt'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        final t = double.tryParse((c['start'] ?? '0').toString()) ?? 0.0;
        final pos = int.tryParse((c['position'] ?? '4').toString()) ?? 4;
        final color = DanmakuCodec.hexColorToInt(c['color']?.toString());
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: t,
            text: text,
            mode: posMap[pos] ?? 1,
            colorRgb: color,
            sourceTag: 'leshi',
          ),
        );
      }
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(out);
  }
}

// =============================================================================
// 4. Xigua Video (西瓜视频)
// =============================================================================

class XiguaDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'xigua';

  @override
  String get displayName => '西瓜视频';

  static const String _mobileUa =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 15_0 like Mac OS X) AppleWebKit/603.1.30 (KHTML, like Gecko) Version/17.5 Mobile/15A5370a Safari/602.1';

  static final RegExp _searchSectionRe = RegExp(
    r'<section class="search-section">[\s\S]*?<h2 class="search-section-title">[\s\S]*?相关视频[\s\S]*?</h2>[\s\S]*?<div class="s-long-video-card">([\s\S]*?)</div></div></div>',
  );
  static final RegExp _longVideoCardRe = RegExp(
    r'<div class="s-long-video">[\s\S]*?(?=<div class="s-long-video">|$)',
  );
  static final RegExp _videoHrefRe = RegExp(r'href="(/video/\d+)"');
  static final RegExp _videoTitleRe = RegExp(
    r'<h3 class="s-long-video-info-title">[\s\S]*?title="([^"]+)"',
  );
  static final RegExp _imgSrcRe = RegExp(r'<img src="([^"]+)"');
  static final RegExp _metaParagraphRe =
      RegExp(r'<p>([^<]+/[^<]+/\d{4})</p>');
  static final RegExp _episodesListRe =
      RegExp(r'"episodes_list"\s*:\s*(\[[\s\S]*?\})\s*\]');
  static final RegExp _episodesListKeyRe = RegExp(r'"episodes_list"\s*:\s*');
  static final RegExp _durationFieldRe = RegExp(r'"duration"\s*:\s*([\d.]+)');

  @override
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    try {
      final html = await ctx.getText(
        'https://m.ixigua.com/s/${Uri.encodeComponent(keyword)}',
        headers: const {'User-Agent': _mobileUa},
      );
      final section = _searchSectionRe.firstMatch(html)?.group(1);
      if (section == null) return const [];

      final cards = _longVideoCardRe.allMatches(section);

      final candidates = <Map<String, String>>[];
      for (final cm in cards) {
        final card = cm.group(0)!;
        final href = _videoHrefRe.firstMatch(card)?.group(1);
        final title = _videoTitleRe.firstMatch(card)?.group(1);
        if (href == null || title == null) continue;
        if (!DanmakuSourceHelpers.titleMatches(
          title,
          keyword,
          targetSeason: targetSeason,
        )) {
          continue;
        }
        var img = _imgSrcRe.firstMatch(card)?.group(1) ?? '';
        if (img.startsWith('//')) img = 'https:$img';
        img = img.replaceAll('&amp;', '&');
        final meta = _metaParagraphRe.firstMatch(card)?.group(1);
        final parts = meta?.split('/') ?? const [];
        candidates.add({
          'albumId': href.split('/').last,
          'title': title,
          'type': parts.isNotEmpty ? parts[0] : '剧集',
          'year': parts.length >= 3 ? parts[2] : '',
          'img': img,
        });
      }

      final entries = await DanmakuSourceHelpers.runBatched(
        candidates.take(5).toList(),
        (c) async {
          final albumId = c['albumId']!;
          final detailHtml = await ctx.getText(
            'https://m.ixigua.com/video/$albumId',
            headers: const {'User-Agent': _mobileUa},
          );
          final epMatch = _episodesListRe.firstMatch(detailHtml);
          if (epMatch == null) return null;
          final rawJson =
              epMatch.group(0)!.replaceFirst(_episodesListKeyRe, '');
          final decoded = jsonDecode(rawJson);
          if (decoded is! List || decoded.isEmpty) return null;

          final links = <BuiltInEpisodeLink>[];
          for (var i = 0; i < decoded.length; i++) {
            final ep = decoded[i];
            if (ep is! Map || ep['gid'] == null) continue;
            final epTitle =
                (ep['title'] ?? '第${ep['seq_num'] ?? (i + 1)}集').toString();
            links.add(
              DanmakuSourceHelpers.makeEpisodeLink(
                sourceKey: key,
                animeKey: albumId,
                index: i,
                title: '【xigua】 $epTitle',
                url: 'https://m.ixigua.com/video/${ep['gid']}',
                platform: 'xigua',
                sort: '${i + 1}',
              ),
            );
          }
          if (links.isEmpty) return null;
          final year = c['year']!;
          final type = c['type']!;
          return BuiltInAnimeEntry(
            anime: DanmakuAnime(
              animeId: DanmakuCodec.stableNumericId('xigua:$albumId'),
              bangumiId: albumId,
              animeTitle:
                  '${c['title']}(${year.isEmpty ? 'N/A' : year})【$type】from xigua',
              type: type,
              typeDescription: type,
              imageUrl: c['img']!,
              startDate: DanmakuCodec.generateValidStartDate(year),
              episodeCount: links.length,
              source: key,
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
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final itemId = episodeUrlOrId.split('?').first.split('/').last.trim();
    if (itemId.isEmpty) return const [];

    double durationSec = 0;
    try {
      final html = await ctx.getText(
        'https://m.ixigua.com/video/$itemId',
        headers: const {'User-Agent': _mobileUa},
      );
      final dm = _durationFieldRe.firstMatch(html);
      if (dm != null) durationSec = double.tryParse(dm.group(1)!) ?? 0;
    } catch (_) {}
    if (durationSec <= 0) durationSec = 3600;

    final durMs = (durationSec * 1000).round();
    final urls = <String>[];
    for (var start = 0; start < durMs; start += 300000) {
      final end = math.min(start + 300000, durMs);
      urls.add(
        'https://api.ixigua.com/vapp/danmaku/list/v1/?item_id=$itemId&start_time=$start&end_time=$end&format=json',
      );
    }

    final batches = await DanmakuSourceHelpers.runBatched(
      urls,
      (url) async {
        final data = await ctx.getJson(
          url,
          headers: const {'User-Agent': _mobileUa},
        );
        if (data is Map && data['data'] is List) {
          return (data['data'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        return const <Map<String, dynamic>>[];
      },
      maxConcurrent: 16,
      isCancelled: () => ctx.cancelled,
    );

    final out = <DanmakuComment>[];
    for (final batch in batches) {
      for (final c in batch) {
        final text = (c['text'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        final offsetMs =
            double.tryParse((c['offset_time'] ?? '0').toString()) ?? 0.0;
        final cid = int.tryParse((c['danmaku_id'] ?? '0').toString()) ?? 0;
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: offsetMs / 1000.0,
            text: text,
            sourceTag: 'xigua',
            cid: cid,
          ),
        );
      }
    }
    return DanmakuSourceHelpers.dedupAndSortAsync(out);
  }
}
