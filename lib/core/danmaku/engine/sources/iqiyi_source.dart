import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

/// Native Dart implementation of iQIYI (`iqiyi.com`) danmaku search, signed
/// `base_info` episode resolution, and `.br` Brotli XML/Protobuf bullet parser.
class IqiyiDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'iqiyi';

  @override
  String get displayName => '爱奇艺';

  static const int _isolateSegBytesThreshold = 16384; // 16 KB

  static final BigInt _xorKey = BigInt.parse('75706971676c', radix: 16);
  static const String _secretKey = 'howcuteitis';

  static final RegExp _digitsOnlyRe = RegExp(r'^\d+$');
  static final RegExp _year4ExactRe = RegExp(r'^\d{4}$');
  static final RegExp _htmlTagRe = RegExp(r'<[^>]+>');
  static final RegExp _vHtmlLazyRe = RegExp(r'v_(\w+?)\.html');
  static final RegExp _vHtmlRe = RegExp(r'v_(\w+)\.html');
  static final RegExp _vIdRe = RegExp(r'v_(\w+)');
  static final RegExp _tvidRe = RegExp(r'tvid=(\d+)');
  static final RegExp _epLabelRe = RegExp(r'第\d+[集话回]');
  static final RegExp _xmlContentRe =
      RegExp(r'<content>(.*?)</content>', dotAll: true);
  static final RegExp _xmlShowTimeRe =
      RegExp(r'<showTime>(.*?)</showTime>', dotAll: true);
  static final RegExp _xmlColorRe =
      RegExp(r'<color>(.*?)</color>', dotAll: true);

  String _createSign(Map<String, String> params) {
    final keys = params.keys.where((k) => k != 'sign').toList()..sort();
    final paramStr = keys.map((k) => '$k=${params[k]}').join('&');
    return DanmakuCodec.md5Hex('$paramStr&secret_key=$_secretKey')
        .toUpperCase();
  }

  String? _videoIdToEntityId(String videoId) {
    if (_digitsOnlyRe.hasMatch(videoId)) return videoId;
    try {
      final decoded = BigInt.parse(videoId, radix: 36);
      final xored = decoded ^ _xorKey;
      final threshold = BigInt.from(900000);
      final res =
          xored < threshold ? (xored + threshold) * BigInt.from(100) : xored;
      return res.toString();
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _fetchBaseInfo(
    String entityId,
    BuiltInDanmakuContext ctx, {
    bool isMovie = false,
  }) async {
    final params = <String, String>{
      'entity_id': entityId,
      'device_id': 'qd5fwuaj4hunxxdgzwkcqmefeb3ww5hx',
      'auth_cookie': '',
      'user_id': '0',
      'vip_type': '-1',
      'vip_status': '0',
      'conduit_id': '',
      'pcv': isMovie ? '13.103.23529' : '13.082.22866',
      'app_version': isMovie ? '13.103.23529' : '13.082.22866',
      'ext': '',
      'app_mode': 'standard',
      'scale': isMovie ? '125' : '100',
      'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      'src': 'pca_tvg',
      'os': '',
      'ad_ext': isMovie ? '{"r":"2.5.0-ares6-pure"}' : '{"r":"2.2.0-ares6-pure"}',
    };
    params['sign'] = _createSign(params);
    final qs = DanmakuCodec.buildQueryString(params);
    final url = isMovie
        ? 'https://mesh.if.iqiyi.com/tvg/v2/lw/base_info?$qs'
        : 'https://www.iqiyi.com/prelw/tvg/v2/lw/base_info?$qs';

    try {
      final data = await ctx.getJson(
        url,
        headers: const {
          'Origin': 'https://www.iqiyi.com',
          'Referer': 'https://www.iqiyi.com/',
        },
      );
      if (data is Map) return Map<String, dynamic>.from(data);
    } catch (_) {}
    return null;
  }

  Future<List<Map<String, dynamic>>> _rawSearch(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    final params = <String, String>{
      'key': keyword,
      'current_page': '1',
      'mode': '1',
      'source': 'input',
      'suggest': '',
      'pcv': '13.074.22699',
      'version': '13.074.22699',
      'pageNum': '1',
      'pageSize': '25',
      'pu': '',
      'u': 'f6440fc5d919dca1aea12b6aff56e1c7',
      'scale': '200',
      'token': '',
      'userVip': '0',
      'conduit': '',
      'vipType': '-1',
      'os': '',
      'osShortName': 'win10',
      'dataType': '',
      'appMode': '',
      'ad': jsonEncode(
        {'lm': 3, 'azd': 1000000000951, 'azt': 733, 'position': 'feed'},
      ),
      'adExt': jsonEncode({'r': '2.1.5-ares6-pure'}),
    };
    final url =
        'https://mesh.if.iqiyi.com/portal/lw/search/homePageV3?${DanmakuCodec.buildQueryString(params)}';

    try {
      final data = await ctx.getJson(
        url,
        headers: const {
          'Origin': 'https://www.iqiyi.com',
          'Referer': 'https://www.iqiyi.com/',
        },
      );
      if (data is! Map || data['code']?.toString() == '-1') return const [];
      final templates = (data['data'] as Map?)?['templates'];
      if (templates is! List) return const [];

      final results = <Map<String, dynamic>>[];
      for (final tpl in templates) {
        if (tpl is! Map) continue;
        final code = tpl['template'];
        final albums = <Map>[];
        if (code == 112 && tpl['intentAlbumInfos'] is List) {
          albums.addAll((tpl['intentAlbumInfos'] as List).whereType<Map>());
        } else if ((code == 101 || code == 102 || code == 103) &&
            tpl['albumInfo'] is Map) {
          albums.add(tpl['albumInfo'] as Map);
        }
        for (final album in albums) {
          final parsed = _filterAlbum(Map<String, dynamic>.from(album));
          if (parsed != null) results.add(parsed);
        }
      }
      return results;
    } catch (_) {
      return const [];
    }
  }

  Map<String, dynamic>? _filterAlbum(Map<String, dynamic> album) {
    final rawTitle = (album['title'] ?? '').toString().trim();
    if (rawTitle.isEmpty || album['btnText'] == '外站付费播放') return null;
    final channel = (album['channel'] ?? '').toString();
    String? mediaType;
    if (channel.contains('电影')) {
      mediaType = '电影';
    } else if (channel.contains('动漫')) {
      mediaType = '动漫';
    } else if (channel.contains('综艺')) {
      mediaType = '综艺';
    } else if (channel.contains('纪录片')) {
      mediaType = '纪录片';
    } else if (channel.contains('电视剧')) {
      mediaType = '电视剧';
    } else {
      return null;
    }

    String year = '';
    final yearObj = album['year'];
    final yearCandidate =
        (yearObj is Map ? (yearObj['value'] ?? yearObj['name']) : yearObj) ??
            album['superscript'];
    if (yearCandidate != null &&
        _year4ExactRe.hasMatch(yearCandidate.toString().trim())) {
      year = yearCandidate.toString().trim();
    }

    final cleanTitle =
        rawTitle.replaceAll(_htmlTagRe, '').replaceAll(':', '：').trim();
    final img = (album['img'] ?? album['imgH'] ?? '').toString();

    if (mediaType == '电影') {
      final qipuId = (album['qipuId'] ?? album['playQipuId'] ?? '').toString();
      if (qipuId.isEmpty) return null;
      return {
        'mediaId': 'movie_$qipuId',
        'title': cleanTitle,
        'type': mediaType,
        'year': year,
        'imageUrl': img,
      };
    }

    final pageUrl = (album['pageUrl'] ?? '').toString();
    final linkMatch = _vHtmlLazyRe.firstMatch(pageUrl);
    if (linkMatch == null) return null;
    return {
      'mediaId': linkMatch.group(1)!,
      'title': cleanTitle,
      'type': mediaType,
      'year': year,
      'imageUrl': img,
    };
  }

  List<Map<String, dynamic>> _collectSeasonEpisodes(dynamic videosData) {
    if (videosData is! Map) return const [];
    final out = <Map<String, dynamic>>[];
    if (videosData['feature_paged'] is Map) {
      for (final val in (videosData['feature_paged'] as Map).values) {
        if (val is List) {
          out.addAll(val.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
        }
      }
      return out;
    }
    final innerVideos = (videosData['data'] as Map?)?['videos'];
    if (innerVideos is List) {
      for (final seg in innerVideos) {
        if (seg is List) {
          out.addAll(seg.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
        } else if (seg is Map && seg['data'] is List) {
          out.addAll(
            (seg['data'] as List)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e)),
          );
        }
      }
      return out;
    }
    for (final val in videosData.values) {
      if (val is Map && val['data'] is List) {
        out.addAll(
          (val['data'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e)),
        );
      }
    }
    return out;
  }

  Future<List<({String id, String title, int? order, String link})>>
      fetchMediaEpisodes(
    String mediaId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    if (mediaId.startsWith('movie_')) {
      final qipuId = mediaId.substring(6);
      final data = await _fetchBaseInfo(qipuId, ctx, isMovie: true);
      var videoId = qipuId;
      final baseData = (data?['data'] as Map?)?['base_data'];
      if (baseData is Map) {
        for (final key in const ['share_url', 'page_url']) {
          final u = (baseData[key] ?? '').toString();
          final m = _vHtmlRe.firstMatch(u);
          if (m != null) {
            videoId = m.group(1)!;
            break;
          }
        }
      }
      return [
        (
          id: videoId,
          title: '正片',
          order: 1,
          link: 'https://www.iqiyi.com/v_$videoId.html',
        ),
      ];
    }

    final entityId = _videoIdToEntityId(mediaId);
    if (entityId == null) return const [];
    final data = await _fetchBaseInfo(entityId, ctx);
    if (data == null || data['status_code'] != 0) return const [];
    final tabs = ((data['data'] as Map?)?['template'] as Map?)?['tabs'];
    if (tabs is! List || tabs.isEmpty || tabs.first is! Map) return const [];
    final blocks = (tabs.first as Map)['blocks'];
    if (blocks is! List) return const [];

    final allEps = <({String id, String title, int? order, String link})>[];

    void addEp(Map<String, dynamic> epData) {
      if (epData['content_type'] != 1) return;
      final playUrl = (epData['play_url'] ?? '').toString();
      final tvidMatch = _tvidRe.firstMatch(playUrl);
      final link = (epData['page_url'] ?? '').toString();
      if (tvidMatch == null || link.isEmpty) return;
      var title =
          (epData['short_display_name'] ?? epData['title'] ?? '未知分集').toString();
      final sub = (epData['subtitle'] ?? '').toString().trim();
      if (sub.isNotEmpty && !title.contains(sub)) title = '$title $sub';
      final rawOrder = int.tryParse((epData['album_order'] ?? '').toString());
      final order = (rawOrder != null && rawOrder > 0) ? rawOrder : null;
      allEps.add((id: tvidMatch.group(1)!, title: title, order: order, link: link));
    }

    for (final block in blocks) {
      if (block is! Map) continue;
      final bkType = (block['bk_type'] ?? '').toString();
      final blockData = (block['data'] as Map?)?['data'];
      if (bkType == 'video_list' && blockData is List) {
        final tag = (block['tag'] ?? '').toString();
        if (!tag.contains('episodes')) continue;
        for (final group in blockData) {
          if (group is! Map || group['videos'] is! List) continue;
          for (final vg in group['videos'] as List) {
            if (vg is! Map || vg['data'] is! List) continue;
            for (final ep in vg['data'] as List) {
              if (ep is Map) addEp(Map<String, dynamic>.from(ep));
            }
          }
        }
      } else if (bkType == 'album_episodes' && blockData is List) {
        final groups = blockData.whereType<Map>().toList();
        if (groups.isEmpty) continue;
        Map? selected;
        if (targetSeason != null) {
          for (final g in groups) {
            final tabName = (g['tab_name'] ?? '').toString();
            if (DanmakuSourceHelpers.extractExplicitSeason(tabName) ==
                targetSeason) {
              selected = g;
              break;
            }
          }
        }
        selected ??= groups.firstWhere(
          (g) => g['videos'] is Map,
          orElse: () => groups.first,
        );
        var videosData = selected['videos'];
        if (videosData is String && videosData.startsWith('http')) {
          try {
            videosData = await ctx.getJson(videosData);
          } catch (_) {
            videosData = null;
          }
        }
        for (final ep in _collectSeasonEpisodes(videosData)) {
          addEp(ep);
        }
      }
    }

    final dedup = <String, ({String id, String title, int? order, String link})>{};
    for (final ep in allEps) {
      dedup.putIfAbsent(ep.id, () => ep);
    }
    final list = dedup.values.toList();
    final orders = list.map((e) => e.order).toList();
    if (orders.every((o) => o != null) && orders.toSet().length == list.length) {
      list.sort((a, b) => a.order!.compareTo(b.order!));
    }
    return list;
  }

  /// Builds a [BuiltInAnimeEntry] directly from an iQIYI mediaId (`linkId`,
  /// numeric `tvid`, or `movie_<qipuId>`).
  Future<BuiltInAnimeEntry?> buildEntryFromMediaId({
    required String mediaId,
    required String title,
    required String type,
    required String year,
    String imageUrl = '',
    required BuiltInDanmakuContext ctx,
    int? targetSeason,
  }) async {
    final eps = await fetchMediaEpisodes(
      mediaId,
      ctx,
      targetSeason: targetSeason,
    );
    if (eps.isEmpty) return null;

    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < eps.length; i++) {
      final ep = eps[i];
      final epNum = ep.order ?? (i + 1);
      final epTitle = ep.title.contains(_epLabelRe)
          ? ep.title
          : '第$epNum集 ${ep.title}'.trim();
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: mediaId,
          index: i,
          title: '【qiyi】 $epTitle',
          url: ep.link,
          platform: 'qiyi',
          sort: '$epNum',
        ),
      );
    }
    final animeId = DanmakuCodec.stableNumericId('iqiyi:$mediaId');
    return BuiltInAnimeEntry(
      anime: DanmakuAnime(
        animeId: animeId,
        bangumiId: mediaId,
        animeTitle: '$title(${year.isEmpty ? 'N/A' : year})【$type】from iqiyi',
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
      (item) => buildEntryFromMediaId(
        mediaId: item['mediaId'].toString(),
        title: item['title'].toString(),
        type: item['type'].toString(),
        year: item['year'].toString(),
        imageUrl: (item['imageUrl'] ?? '').toString(),
        ctx: ctx,
        targetSeason: targetSeason,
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
    final entry = await buildEntryFromMediaId(
      mediaId: bangumiId,
      title: bangumiId,
      type: '剧集',
      year: '',
      ctx: ctx,
      targetSeason: targetSeason,
    );
    return entry?.episodes ?? const [];
  }

  static void _parseIqiyiXmlInto(String xml, List<DanmakuComment> out) {
    final contents =
        _xmlContentRe.allMatches(xml).map((m) => m.group(1) ?? '').toList();
    final times =
        _xmlShowTimeRe.allMatches(xml).map((m) => m.group(1) ?? '').toList();
    final colors =
        _xmlColorRe.allMatches(xml).map((m) => m.group(1) ?? '').toList();
    for (var i = 0; i < contents.length; i++) {
      final text = contents[i].trim();
      if (text.isEmpty) continue;
      final t = i < times.length ? (double.tryParse(times[i]) ?? 0.0) : 0.0;
      final c = i < colors.length
          ? DanmakuCodec.hexColorToInt(colors[i])
          : 0xFFFFFF;
      out.add(
        DanmakuSourceHelpers.buildComment(
          timeSec: t,
          text: text,
          colorRgb: c,
          sourceTag: 'qiyi',
        ),
      );
    }
  }

  /// Zero-copy direct protobuf wire scanner for iQIYI bullet segments
  /// (avoids decoding binary outer message containers as malformed UTF-8).
  static void _parseIqiyiProtoInto(Uint8List bytes, List<DanmakuComment> out) {
    var outerPos = 0;
    final outerEnd = bytes.length;
    while (outerPos < outerEnd) {
      final tag = DanmakuCodec.readVarint(bytes, outerPos);
      final fn = tag.value >>> 3;
      final wt = tag.value & 0x07;
      outerPos = tag.nextOffset;
      if (fn == 0) break;

      if (fn != 6 || wt != 2) {
        final next = DanmakuCodec.skipProtoField(bytes, outerPos, wt);
        if (next <= outerPos || next > outerEnd) break;
        outerPos = next;
        continue;
      }

      final blockLen = DanmakuCodec.readVarint(bytes, outerPos);
      final blockStart = blockLen.nextOffset;
      final blockEnd = blockStart + blockLen.value;
      if (blockEnd > outerEnd) break;
      outerPos = blockEnd;

      // Pass 1 on block: read block-level fallback showTime (field 1)
      double blockShowTime = 0.0;
      var bPos = blockStart;
      while (bPos < blockEnd) {
        final bTag = DanmakuCodec.readVarint(bytes, bPos);
        final bFn = bTag.value >>> 3;
        final bWt = bTag.value & 0x07;
        bPos = bTag.nextOffset;
        if (bFn == 1 && bWt == 0) {
          final v = DanmakuCodec.readVarint(bytes, bPos);
          blockShowTime = v.value.toDouble();
          bPos = v.nextOffset;
        } else if (bFn == 1 && bWt == 2) {
          final l = DanmakuCodec.readVarint(bytes, bPos);
          final s = l.nextOffset;
          final e = s + l.value;
          if (e > blockEnd) break;
          blockShowTime = double.tryParse(
                utf8.decode(
                  Uint8List.sublistView(bytes, s, e),
                  allowMalformed: true,
                ),
              ) ??
              0.0;
          bPos = e;
        } else {
          final next = DanmakuCodec.skipProtoField(bytes, bPos, bWt);
          if (next <= bPos || next > blockEnd) break;
          bPos = next;
        }
      }

      // Pass 2 on block: scan field 2 bullet items
      bPos = blockStart;
      while (bPos < blockEnd) {
        final bTag = DanmakuCodec.readVarint(bytes, bPos);
        final bFn = bTag.value >>> 3;
        final bWt = bTag.value & 0x07;
        bPos = bTag.nextOffset;
        if (bFn != 2 || bWt != 2) {
          final next = DanmakuCodec.skipProtoField(bytes, bPos, bWt);
          if (next <= bPos || next > blockEnd) break;
          bPos = next;
          continue;
        }

        final itemLen = DanmakuCodec.readVarint(bytes, bPos);
        final itemStart = itemLen.nextOffset;
        final itemEnd = itemStart + itemLen.value;
        if (itemEnd > blockEnd) break;
        bPos = itemEnd;

        String? text;
        double? itemTime;
        String? colorStr;
        var iPos = itemStart;
        while (iPos < itemEnd) {
          final iTag = DanmakuCodec.readVarint(bytes, iPos);
          final iFn = iTag.value >>> 3;
          final iWt = iTag.value & 0x07;
          iPos = iTag.nextOffset;

          if (iWt == 0) {
            final v = DanmakuCodec.readVarint(bytes, iPos);
            iPos = v.nextOffset;
            if (iFn == 6) {
              itemTime = v.value.toDouble();
            } else if (iFn == 8) {
              colorStr = v.value.toString();
            }
          } else if (iWt == 2) {
            final l = DanmakuCodec.readVarint(bytes, iPos);
            final s = l.nextOffset;
            final e = s + l.value;
            if (e > itemEnd) break;
            iPos = e;
            if (iFn == 2) {
              text = utf8.decode(
                Uint8List.sublistView(bytes, s, e),
                allowMalformed: true,
              );
            } else if (iFn == 6) {
              itemTime = double.tryParse(
                utf8.decode(
                  Uint8List.sublistView(bytes, s, e),
                  allowMalformed: true,
                ),
              );
            } else if (iFn == 8) {
              colorStr = utf8.decode(
                Uint8List.sublistView(bytes, s, e),
                allowMalformed: true,
              );
            }
          } else {
            final next = DanmakuCodec.skipProtoField(bytes, iPos, iWt);
            if (next <= iPos || next > itemEnd) break;
            iPos = next;
          }
        }

        final cleanText = text?.trim() ?? '';
        if (cleanText.isEmpty) continue;
        out.add(
          DanmakuSourceHelpers.buildComment(
            timeSec: itemTime ?? blockShowTime,
            text: cleanText,
            colorRgb: (colorStr == null || colorStr.isEmpty)
                ? 0xFFFFFF
                : DanmakuCodec.hexColorToInt(colorStr),
            sourceTag: 'qiyi',
          ),
        );
      }
    }
  }

  static List<DanmakuComment> _decodeIqiyiSegmentsBatch(
    List<Uint8List> rawSegments,
  ) {
    final all = <DanmakuComment>[];
    for (var i = 0; i < rawSegments.length; i++) {
      final raw = rawSegments[i];
      if (raw.isEmpty) continue;
      Uint8List payload;
      if (raw[0] == 60) {
        payload = raw;
      } else {
        try {
          payload = DanmakuCodec.decompressBrotli(raw);
        } catch (_) {
          payload = raw;
        }
      }
      if (payload.isEmpty) continue;
      if (payload[0] == 60) {
        _parseIqiyiXmlInto(
          utf8.decode(payload, allowMalformed: true),
          all,
        );
      } else {
        _parseIqiyiProtoInto(payload, all);
      }
    }
    return DanmakuSourceHelpers.dedupAndSort(all);
  }

  @override
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async {
    final idMatch = _vIdRe.firstMatch(episodeUrlOrId);
    final originalTvid = idMatch?.group(1) ?? episodeUrlOrId.trim();
    if (originalTvid.isEmpty || ctx.cancelled) return const [];

    const headers = {'User-Agent': BuiltInDanmakuContext.macChromeUa};

    // Decode v_xxx to numeric tvid
    var tvid = originalTvid;
    if (!_digitsOnlyRe.hasMatch(tvid)) {
      try {
        final dec = await ctx.getJson(
          'https://pcw-api.iq.com/api/decode/$tvid?platformId=3&modeCode=intl&langCode=sg',
          headers: headers,
        );
        if (dec is Map && dec['data'] != null) {
          tvid = dec['data'].toString();
        }
      } catch (_) {
        final fallback = _videoIdToEntityId(tvid);
        if (fallback != null) tvid = fallback;
      }
    }

    var duration = 0;
    Future<int> probeDuration(String id) async {
      try {
        final info = await ctx.getJson(
          'https://pcw-api.iqiyi.com/video/video/baseinfo/$id',
          headers: headers,
        );
        if (info is Map && info['data'] is Map) {
          final vInfo = info['data'] as Map;
          if (vInfo['displayBarrage'] == false) return -1;
          return int.tryParse((vInfo['durationSec'] ?? '0').toString()) ?? 0;
        }
      } catch (_) {}
      return 0;
    }

    duration = await probeDuration(tvid);
    if (duration == -1) return const [];
    if (duration <= 0 && originalTvid != tvid) {
      final retryDur = await probeDuration(originalTvid);
      if (retryDur > 0) {
        tvid = originalTvid;
        duration = retryDur;
      }
    }
    if (duration <= 0 || ctx.cancelled) return const [];

    const segDuration = 60;
    final pages = (duration + segDuration - 1) ~/ segDuration;
    final padded = '0000$tvid';
    final bulletPath =
        '${padded.substring(padded.length - 4, padded.length - 2)}/${padded.substring(padded.length - 2)}';

    final segUrls = <String>[];
    for (var i = 1; i <= pages; i++) {
      final sign =
          DanmakuCodec.md5Hex('${tvid}_${segDuration}_${i}cbzuw1259a');
      final shortSign = sign.substring(sign.length - 8);
      segUrls.add(
        'https://cmts.iqiyi.com/bullet/$bulletPath/${tvid}_${segDuration}_${i}_$shortSign.br',
      );
    }

    final rawSegments = await DanmakuSourceHelpers.runBatched<String, Uint8List?>(
      segUrls,
      (url) async {
        final resp = await ctx.getBytesRaw(
          url,
          headers: const {
            'Accept-Encoding': 'br',
            'User-Agent': BuiltInDanmakuContext.macChromeUa,
          },
          validateStatus: (s) => s != null && (s == 200 || s == 404),
        );
        if (resp.statusCode == 404 ||
            resp.data == null ||
            resp.data!.isEmpty) {
          return null;
        }
        return resp.data is Uint8List
            ? resp.data! as Uint8List
            : Uint8List.fromList(resp.data!);
      },
      maxConcurrent: 16,
      isCancelled: () => ctx.cancelled,
    );

    final nonNullSegs = rawSegments.whereType<Uint8List>().toList();
    if (nonNullSegs.isEmpty || ctx.cancelled) return const [];

    var totalBytes = 0;
    for (var i = 0; i < nonNullSegs.length; i++) {
      totalBytes += nonNullSegs[i].length;
    }

    if (totalBytes >= _isolateSegBytesThreshold) {
      return Isolate.run(() => _decodeIqiyiSegmentsBatch(nonNullSegs));
    }
    return _decodeIqiyiSegmentsBatch(nonNullSegs);
  }
}
