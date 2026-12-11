import 'dart:convert';

import '../../danmaku_models.dart';
import '../danmaku_codec.dart';
import '../danmaku_source_base.dart';

/// Native Dart implementation of Tencent Video (`v.qq.com`) danmaku search,
/// episode discovery, and segmented barrage fetching.
class TencentDanmakuSource extends BuiltInDanmakuSource {
  @override
  String get key => 'tencent';

  @override
  String get displayName => '腾讯视频';

  static const Set<String> _allowedTypes = {
    '电视剧',
    '动漫',
    '电影',
    '纪录片',
    '综艺',
    '综艺节目',
  };

  static const List<String> _nonFormalMovieKeywords = [
    '花絮',
    '彩蛋',
    '幕后',
    '独家',
    '解说',
    '特辑',
    '探班',
    '拍摄',
    '制作',
    '导演',
    '记录',
    '回顾',
    '盘点',
    '混剪',
    '解析',
    '抢先',
  ];

  static final RegExp _vidQueryRe = RegExp(r'[?&]vid=([^&]+)');
  static final RegExp _aliasHeaderRe = RegExp(r'(?:又名|别名)\s*[：:]\s*(.+)$');
  static final RegExp _aliasSplitRe = RegExp(r'[、,，/|]+');
  static final RegExp _emTagRe = RegExp(r'</?em>');
  static final RegExp _digitsOnlyRe = RegExp(r'^\d+$');
  static final RegExp _unionEpRe = RegExp(r'^(.*?)_0*(\d+)$');
  static final RegExp _leadingZeroEpRe = RegExp(r'第0+(\d+)([集话回期])');

  static String extractVid(String idOrUrl) {
    final trimmed = idOrUrl.trim();
    if (trimmed.startsWith('http') || trimmed.contains('vid=')) {
      final qm = _vidQueryRe.firstMatch(trimmed);
      if (qm != null) return qm.group(1)!;
      final clean = trimmed.split('?').first.split('#').first;
      final last = clean.split('/').last;
      return last.split('.').first;
    }
    return trimmed;
  }

  List<String> _extractAliases(String? hintWords) {
    if (hintWords == null || hintWords.isEmpty) return const [];
    final m = _aliasHeaderRe.firstMatch(hintWords);
    if (m == null) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final raw in m.group(1)!.split(_aliasSplitRe)) {
      final clean = raw.replaceAll(_emTagRe, '').trim();
      if (clean.isNotEmpty && seen.add(clean)) out.add(clean);
    }
    return out;
  }

  Map<String, dynamic>? _filterSearchItem(Map<String, dynamic> item) {
    final videoInfo = item['videoInfo'];
    final doc = item['doc'];
    if (videoInfo is! Map || doc is! Map) return null;

    final mediaId = (doc['id'] ?? '').toString().trim();
    final year = videoInfo['year'];
    if (mediaId.isEmpty || year == null || year == 0 || year == '0') return null;

    if (videoInfo['subTitle'] == '全网搜' || videoInfo['playFlag'] == 2) {
      return null;
    }

    final rawTitle = (videoInfo['title'] ?? '').toString();
    final title = rawTitle.replaceAll(_emTagRe, '').trim();
    if (title.isEmpty) return null;

    final contentType = (videoInfo['typeName'] ?? '').toString();
    if (contentType.contains('短剧') || !_allowedTypes.contains(contentType)) {
      return null;
    }

    final playSites = [
      ...(videoInfo['playSites'] is List ? videoInfo['playSites'] as List : []),
      ...(videoInfo['episodeSites'] is List
          ? videoInfo['episodeSites'] as List
          : []),
    ];
    if (playSites.isNotEmpty &&
        !playSites.any((s) => s is Map && s['enName'] == 'qq')) {
      return null;
    }

    if (contentType == '电影' &&
        _nonFormalMovieKeywords.any((kw) => title.contains(kw))) {
      return null;
    }

    final chapters = <String>[];
    for (final site in playSites) {
      if (site is Map &&
          site['chapterInfo'] is Map &&
          (site['chapterInfo'] as Map)['chapters'] is List) {
        for (final ch in (site['chapterInfo'] as Map)['chapters'] as List) {
          if (ch is Map && (ch['title'] ?? '').toString().trim().isNotEmpty) {
            chapters.add(ch['title'].toString().trim());
          }
        }
      }
    }

    final aliases = _extractAliases(videoInfo['hintWords']?.toString())
        .where((a) => a != title)
        .toList();

    return {
      'mediaId': mediaId,
      'title': title,
      'aliases': aliases,
      'type': contentType,
      'year': year.toString(),
      'imageUrl': (videoInfo['imgUrl'] ?? '').toString(),
      'chapters': chapters,
    };
  }

  Future<List<Map<String, dynamic>>> _rawSearch(
    String keyword,
    BuiltInDanmakuContext ctx,
  ) async {
    const searchUrl =
        'https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.MultiTerminalSearch/MbSearch?vplatform=2';
    final payload = {
      'version': '25071701',
      'clientType': 1,
      'filterValue': '',
      'uuid': '0379274D-05A0-4EB6-A89C-878C9A460426',
      'query': keyword,
      'retry': 0,
      'pagenum': 0,
      'isPrefetch': true,
      'pagesize': 30,
      'queryFrom': 0,
      'searchDatakey': '',
      'transInfo': '',
      'isneedQc': true,
      'preQid': '',
      'adClientInfo': '',
      'extraInfo': {
        'multi_terminal_pc': '1',
        'themeType': '1',
        'sugRelatedIds': '{}',
        'appVersion': '',
      },
    };
    final headers = {
      'Origin': 'https://v.qq.com',
      'Referer':
          'https://v.qq.com/x/search/?q=${Uri.encodeQueryComponent(keyword)}&stag=&smartbox_ab=',
      'H38': '220496a1fb1498325e9be6d938',
      'H42':
          '335a00a80ab9bbbef56793d8e7a97e87b9341dee34ebd83d61afc0cdb303214caaece3',
      'Uk': '8e91af25d3af99d0f0640327e7307666',
      'Cookie':
          'tvfe_boss_uuid=ee8f05103d59226f; pgv_pvid=3155633511; video_platform=2; ptag=v_qq_com; main_login=qq',
    };

    try {
      final data = await ctx.postJson(searchUrl, payload, headers: headers);
      if (data is! Map || data['ret'] != 0) return const [];
      final inner = data['data'];
      if (inner is! Map) return const [];

      final itemList = <Map<String, dynamic>>[];
      if (inner['areaBoxList'] is List) {
        for (final box in inner['areaBoxList'] as List) {
          if (box is Map &&
              box['boxId'] == 'MainNeed' &&
              box['itemList'] is List) {
            for (final it in box['itemList'] as List) {
              if (it is Map) itemList.add(Map<String, dynamic>.from(it));
            }
            break;
          }
        }
      }
      if (itemList.isEmpty &&
          inner['normalList'] is Map &&
          (inner['normalList'] as Map)['itemList'] is List) {
        for (final it in (inner['normalList'] as Map)['itemList'] as List) {
          if (it is Map) itemList.add(Map<String, dynamic>.from(it));
        }
      }

      final results = <Map<String, dynamic>>[];
      for (final item in itemList) {
        final filtered = _filterSearchItem(item);
        if (filtered != null) results.add(filtered);
      }
      return results;
    } catch (_) {
      return const [];
    }
  }

  String _buildEpisodeTitle(Map<String, dynamic> p, int fallbackIndex) {
    final playTitle = (p['play_title'] ?? '').toString().trim();
    final subtitle = (p['video_subtitle'] ?? '').toString().trim();
    final unionTitle = (p['union_title'] ?? '').toString().trim();
    final cTitle = (p['c_title_output'] ?? '').toString().trim();
    final title = (p['title'] ?? '').toString().trim();

    String formatNum(String v) {
      if (v.isEmpty) return '';
      if (_digitsOnlyRe.hasMatch(v)) return '第${int.parse(v)}集';
      return v;
    }

    String normUnion(String u) {
      if (u.isEmpty) return '';
      final m = _unionEpRe.firstMatch(u);
      if (m != null && (m.group(1) ?? '').isNotEmpty) {
        return '${m.group(1)} 第${m.group(2)}集';
      }
      return formatNum(u);
    }

    var base = playTitle.isNotEmpty
        ? playTitle
        : normUnion(unionTitle).isNotEmpty
            ? normUnion(unionTitle)
            : formatNum(cTitle).isNotEmpty
                ? formatNum(cTitle)
                : formatNum(title);
    if (base.isEmpty) base = '第$fallbackIndex集';
    base = base.replaceAllMapped(
      _leadingZeroEpRe,
      (m) => '第${m.group(1)}${m.group(2)}',
    );
    if (subtitle.isNotEmpty && !base.contains(subtitle)) {
      base = '$base $subtitle';
    }
    return base;
  }

  Future<List<Map<String, dynamic>>> fetchCidEpisodes(
    String cid,
    BuiltInDanmakuContext ctx, {
    List<String> chapterContexts = const [],
  }) async {
    const episodesUrl =
        'https://pbaccess.video.qq.com/trpc.universal_backend_service.page_server_rpc.PageServer/GetPageData?video_appid=3000010&vversion_name=8.2.96&vversion_platform=2';
    final headers = {
      'Origin': 'https://v.qq.com',
      'Referer': 'https://v.qq.com/x/cover/$cid.html',
      'User-Agent':
          'Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/537.36 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1',
    };

    Map<String, dynamic> buildPayload(String pageContext) => {
          'has_cache': 1,
          'page_params': {
            'req_from': 'web_vsite',
            'page_id': 'vsite_episode_list',
            'page_type': 'detail_operation',
            'id_type': '1',
            'page_size': '',
            'cid': cid,
            'vid': '',
            'lid': '',
            'page_num': '',
            'page_context': pageContext,
            'detail_page_type': '1',
          },
        };

    try {
      final data = await ctx.postJson(
        episodesUrl,
        buildPayload(
          'cid=$cid&detail_page_type=1&req_from=web_vsite&req_from_second_type=&req_type=0',
        ),
        headers: headers,
      );
      if (data is! Map || data['ret'] != 0 || data['data'] is! Map) {
        return const [];
      }
      final inner = data['data'] as Map;

      final tabs = <Map<String, dynamic>>[];
      void extractTabs(Map root) {
        if (root['module_list_datas'] is! List) return;
        for (final ml in root['module_list_datas'] as List) {
          if (ml is! Map || ml['module_datas'] is! List) continue;
          for (final md in ml['module_datas'] as List) {
            if (md is Map &&
                md['module_params'] is Map &&
                (md['module_params'] as Map)['tabs'] != null) {
              try {
                final rawTabs = (md['module_params'] as Map)['tabs'];
                final decoded = rawTabs is String ? jsonDecode(rawTabs) : rawTabs;
                if (decoded is List) {
                  for (final t in decoded) {
                    if (t is Map) tabs.add(Map<String, dynamic>.from(t));
                  }
                }
              } catch (_) {}
              if (tabs.isNotEmpty) return;
            }
          }
        }
      }

      extractTabs(inner);

      final allEps = <Map<String, dynamic>>[];
      final seenVids = <String>{};

      void collectFromData(Map root) {
        if (root['module_list_datas'] is! List) return;
        for (final ml in root['module_list_datas'] as List) {
          if (ml is! Map || ml['module_datas'] is! List) continue;
          for (final md in ml['module_datas'] as List) {
            if (md is! Map || md['item_data_lists'] is! Map) continue;
            final list = (md['item_data_lists'] as Map)['item_datas'];
            if (list is! List) continue;
            for (final item in list) {
              if (item is! Map || item['item_params'] is! Map) continue;
              final p = Map<String, dynamic>.from(item['item_params'] as Map);
              final vid = (p['vid'] ?? '').toString().trim();
              if (vid.isEmpty || p['is_trailer']?.toString() == '1') continue;
              if (seenVids.add(vid)) {
                allEps.add(p);
              }
            }
          }
        }
      }

      if (tabs.isEmpty) {
        collectFromData(inner);
        if (chapterContexts.isNotEmpty) {
          final targetChapters = chapterContexts.contains('正片')
              ? const ['正片']
              : chapterContexts;
          for (final ch in targetChapters) {
            var pageNum = 0;
            while (pageNum < 15) {
              final chCtx =
                  'lid=&cid=$cid&page_num=$pageNum&page_size=30&id_type=1&req_type=6&req_from=web_vsite&req_from_second_type=&detail_page_type=1&year=&tab_type=4&chapter_name=$ch&is_nocopyright=false';
              final chResp = await ctx.postJson(
                episodesUrl,
                buildPayload(chCtx),
                headers: headers,
              );
              if (chResp is! Map ||
                  chResp['ret'] != 0 ||
                  chResp['data'] is! Map) {
                break;
              }
              final before = allEps.length;
              collectFromData(chResp['data'] as Map);
              if (allEps.length == before) break;
              pageNum++;
            }
          }
        }
      } else {
        for (final tab in tabs) {
          final pCtx = (tab['page_context'] ?? '').toString();
          if (pCtx.isEmpty) continue;
          final tabResp = await ctx.postJson(
            episodesUrl,
            buildPayload(pCtx),
            headers: headers,
          );
          if (tabResp is Map && tabResp['ret'] == 0 && tabResp['data'] is Map) {
            collectFromData(tabResp['data'] as Map);
          }
        }
      }

      return allEps;
    } catch (_) {
      return const [];
    }
  }

  /// Builds a [BuiltInAnimeEntry] directly from a Tencent `cid` (used by both
  /// direct Tencent search and Douban aggregator).
  Future<BuiltInAnimeEntry?> buildEntryFromCid({
    required String cid,
    required String title,
    required String type,
    required String year,
    String imageUrl = '',
    List<String> aliases = const [],
    List<String> chapterContexts = const [],
    required BuiltInDanmakuContext ctx,
  }) async {
    final eps = await fetchCidEpisodes(
      cid,
      ctx,
      chapterContexts: chapterContexts,
    );
    if (eps.isEmpty) return null;

    final links = <BuiltInEpisodeLink>[];
    for (var i = 0; i < eps.length; i++) {
      final ep = eps[i];
      final vid = (ep['vid'] ?? '').toString().trim();
      if (vid.isEmpty) continue;
      final epTitle = _buildEpisodeTitle(ep, i + 1);
      final url = 'https://v.qq.com/x/cover/$cid/$vid.html';
      links.add(
        DanmakuSourceHelpers.makeEpisodeLink(
          sourceKey: key,
          animeKey: cid,
          index: i,
          title: '【qq】 $epTitle',
          url: url,
          platform: 'qq',
          sort: '${i + 1}',
        ),
      );
    }
    if (links.isEmpty) return null;

    final animeId = DanmakuCodec.stableNumericId('tencent:$cid');
    return BuiltInAnimeEntry(
      anime: DanmakuAnime(
        animeId: animeId,
        bangumiId: cid,
        animeTitle: '$title(${year.isEmpty ? 'N/A' : year})【$type】from tencent',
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
    final raw = await _rawSearch(keyword, ctx);
    final matched = raw.where((item) {
      final t = (item['title'] ?? '').toString();
      if (DanmakuSourceHelpers.titleMatches(
        t,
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
      (item) => buildEntryFromCid(
        cid: item['mediaId'].toString(),
        title: item['title'].toString(),
        type: item['type'].toString(),
        year: item['year'].toString(),
        imageUrl: (item['imageUrl'] ?? '').toString(),
        aliases: (item['aliases'] as List<String>?) ?? const [],
        chapterContexts: (item['chapters'] as List<String>?) ?? const [],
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
    final entry = await buildEntryFromCid(
      cid: bangumiId,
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
    final vid = extractVid(episodeUrlOrId);
    if (vid.isEmpty) return const [];

    const baseApi = 'https://dm.video.qq.com/barrage/base/';
    const segApi = 'https://dm.video.qq.com/barrage/segment/';
    const headers = {
      'User-Agent': BuiltInDanmakuContext.macChromeUa,
    };

    try {
      final baseData = await ctx.getJson('$baseApi$vid', headers: headers);
      if (baseData is! Map || baseData['segment_index'] is! Map) {
        return const [];
      }
      final segIndex = baseData['segment_index'] as Map;
      final segUrls = <String>[];
      for (final item in segIndex.values) {
        if (item is Map && (item['segment_name'] ?? '').toString().isNotEmpty) {
          segUrls.add('$segApi$vid/${item['segment_name']}');
        }
      }
      if (segUrls.isEmpty) return const [];

      final segBatches = await DanmakuSourceHelpers.runBatched(
        segUrls,
        (url) async {
          final segData = await ctx.getJson(url, headers: headers);
          if (segData is Map && segData['barrage_list'] is List) {
            return (segData['barrage_list'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList();
          }
          return const <Map<String, dynamic>>[];
        },
        maxConcurrent: 20,
        isCancelled: () => ctx.cancelled,
      );

      final out = <DanmakuComment>[];
      for (final batch in segBatches) {
        for (final item in batch) {
          final content = (item['content'] ?? '').toString().trim();
          if (content.isEmpty) continue;
          final offsetMs =
              double.tryParse((item['time_offset'] ?? '0').toString()) ?? 0.0;
          var color = 0xFFFFFF;
          var mode = 1;
          final styleStr = (item['content_style'] ?? '').toString().trim();
          if (styleStr.isNotEmpty) {
            try {
              final style = jsonDecode(styleStr);
              if (style is Map) {
                if (style['gradient_colors'] is List &&
                    (style['gradient_colors'] as List).isNotEmpty) {
                  color = DanmakuCodec.hexColorToInt(
                    (style['gradient_colors'] as List).first.toString(),
                  );
                } else if (style['color'] != null &&
                    style['color'].toString().toLowerCase() != 'ffffff') {
                  color = DanmakuCodec.hexColorToInt(style['color'].toString());
                }
                final pos = style['position'];
                if (pos == 2) {
                  mode = 5;
                } else if (pos == 3) {
                  mode = 4;
                }
              }
            } catch (_) {}
          }
          out.add(
            DanmakuSourceHelpers.buildComment(
              timeSec: offsetMs / 1000.0,
              text: content,
              mode: mode,
              colorRgb: color,
              sourceTag: 'qq',
            ),
          );
        }
      }
      return await DanmakuSourceHelpers.dedupAndSortAsync(out);
    } catch (_) {
      return const [];
    }
  }
}
