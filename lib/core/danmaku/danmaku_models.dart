/// Metadata describing a built-in native Danmaku source integrated directly
/// inside Kineo (no external danmu_api server required).
class BuiltInDanmakuSourceInfo {
  const BuiltInDanmakuSourceInfo({
    required this.key,
    required this.name,
    required this.category,
    this.isAggregator = false,
  });

  final String key;
  final String name;

  /// `'aggregator'` | `'domestic'` | `'overseas'` | `'anime'`
  final String category;
  final bool isAggregator;
}

/// Default built-in source priority matching `danmu_api`'s recommended
/// `SOURCE_ORDER`.
const List<String> defaultDanmakuSourceOrder = [
  'douban',
  '360',
  'renren',
  'hanjutv',
];

/// Complete catalog of all built-in Danmaku sources ported from `danmu_api`.
const List<BuiltInDanmakuSourceInfo> allBuiltInDanmakuSources = [
  // Aggregators (discover official links across platforms)
  BuiltInDanmakuSourceInfo(
    key: 'douban',
    name: '豆瓣',
    category: 'aggregator',
    isAggregator: true,
  ),
  BuiltInDanmakuSourceInfo(
    key: '360',
    name: '360 影视',
    category: 'aggregator',
    isAggregator: true,
  ),
  BuiltInDanmakuSourceInfo(
    key: 'tmdb',
    name: 'TMDB',
    category: 'aggregator',
    isAggregator: true,
  ),
  BuiltInDanmakuSourceInfo(
    key: 'vod',
    name: '已配资源站',
    category: 'aggregator',
    isAggregator: true,
  ),

  // Domestic Official Platforms
  BuiltInDanmakuSourceInfo(key: 'tencent', name: '腾讯视频', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'iqiyi', name: '爱奇艺', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'youku', name: '优酷', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'imgo', name: '芒果 TV', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'bilibili', name: '哔哩哔哩', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'migu', name: '咪咕视频', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'sohu', name: '搜狐视频', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'leshi', name: '乐视视频', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'xigua', name: '西瓜视频', category: 'domestic'),
  BuiltInDanmakuSourceInfo(key: 'hongguo', name: '红果短剧', category: 'domestic'),

  // Overseas / Drama Platforms
  BuiltInDanmakuSourceInfo(key: 'renren', name: '人人视频', category: 'overseas'),
  BuiltInDanmakuSourceInfo(key: 'hanjutv', name: '韩剧 TV', category: 'overseas'),
  BuiltInDanmakuSourceInfo(key: 'maiduidui', name: '埋堆堆', category: 'overseas'),
  BuiltInDanmakuSourceInfo(key: 'aiyifan', name: '爱壹帆', category: 'overseas'),

  // Anime Platforms
  BuiltInDanmakuSourceInfo(key: 'dandan', name: '弹弹play', category: 'anime'),
  BuiltInDanmakuSourceInfo(key: 'bahamut', name: '巴哈姆特', category: 'anime'),
  BuiltInDanmakuSourceInfo(key: 'animeko', name: 'Animeko', category: 'anime'),
  BuiltInDanmakuSourceInfo(key: 'lanerc', name: 'Lanerc', category: 'anime'),
  BuiltInDanmakuSourceInfo(key: '5dm', name: '5dm', category: 'anime'),
];

final Set<String> allBuiltInDanmakuSourceKeys =
    allBuiltInDanmakuSources.map((e) => e.key).toSet();

/// Complete Danmaku configuration (built-in native engine + playback style,
/// offset, filters, and cache preferences; no external server required).
class DanmakuSettings {
  const DanmakuSettings({
    this.enabled = true,
    this.sourceOrder = defaultDanmakuSourceOrder,
    this.bilibiliCookie = '',
    this.doubanCookie = '',
    this.dandanplayAccount = '',
    this.dandanplayPassword = '',
    this.enableThirdPartyFallback = true,
    this.autoMatch = true,
    this.defaultAutoLoad = true,
    this.maxCount = 6000,
    this.heatmapEnabled = true,
    this.preloadNext = true,
    this.traditionalToSimplified = false,
    this.opacity = 0.82,
    this.fontSize = 40.0,
    this.fontName = '',
    this.durationSec = 12.0,
    this.displayArea = 0.55,
    this.displayPosition = 'top',
    this.bold = true,
    this.outline = 1.8,
    this.timeShiftSec = 0.0,
    this.blockTop = false,
    this.blockBottom = false,
    this.blockScroll = false,
    this.blockColor = false,
  });

  static const DanmakuSettings defaults = DanmakuSettings();

  final bool enabled;

  /// Ordered list of enabled built-in Danmaku sources.
  final List<String> sourceOrder;

  /// Optional Bilibili Cookie (`SESSDATA=...`) for complete Bilibili danmaku.
  final String bilibiliCookie;

  /// Optional Douban Cookie to improve Douban search/detail stability.
  final String doubanCookie;

  /// Optional DanDanPlay account credentials for NipaPlay gateway.
  final String dandanplayAccount;
  final String dandanplayPassword;

  /// Whether to fall back to public URL-based danmaku resolvers (`api.danmu.icu`)
  /// when direct scraping of a platform URL returns empty.
  final bool enableThirdPartyFallback;

  final bool autoMatch;
  final bool defaultAutoLoad;
  final int maxCount;
  final bool heatmapEnabled;
  final bool preloadNext;
  final bool traditionalToSimplified;
  final double opacity;
  final double fontSize;
  final String fontName;
  final double durationSec;
  final double displayArea;
  final String displayPosition; // 'top' | 'middle' | 'bottom'
  final bool bold;
  final double outline;
  final double timeShiftSec;
  final bool blockTop;
  final bool blockBottom;
  final bool blockScroll;
  final bool blockColor;

  bool get hasCredentials =>
      bilibiliCookie.trim().isNotEmpty ||
      doubanCookie.trim().isNotEmpty ||
      (dandanplayAccount.trim().isNotEmpty && dandanplayPassword.isNotEmpty);

  /// Resets the 13 style/offset/filter playback controls to defaults while
  /// keeping global source/feature settings intact.
  DanmakuSettings resetPlaybackStyle() => copyWith(
        opacity: defaults.opacity,
        fontSize: defaults.fontSize,
        fontName: defaults.fontName,
        durationSec: defaults.durationSec,
        displayArea: defaults.displayArea,
        displayPosition: defaults.displayPosition,
        bold: defaults.bold,
        outline: defaults.outline,
        timeShiftSec: defaults.timeShiftSec,
        blockTop: defaults.blockTop,
        blockBottom: defaults.blockBottom,
        blockScroll: defaults.blockScroll,
        blockColor: defaults.blockColor,
      );

  DanmakuSettings copyWith({
    bool? enabled,
    List<String>? sourceOrder,
    String? bilibiliCookie,
    String? doubanCookie,
    String? dandanplayAccount,
    String? dandanplayPassword,
    bool? enableThirdPartyFallback,
    bool? autoMatch,
    bool? defaultAutoLoad,
    int? maxCount,
    bool? heatmapEnabled,
    bool? preloadNext,
    bool? traditionalToSimplified,
    double? opacity,
    double? fontSize,
    String? fontName,
    double? durationSec,
    double? displayArea,
    String? displayPosition,
    bool? bold,
    double? outline,
    double? timeShiftSec,
    bool? blockTop,
    bool? blockBottom,
    bool? blockScroll,
    bool? blockColor,
  }) {
    return DanmakuSettings(
      enabled: enabled ?? this.enabled,
      sourceOrder: sourceOrder ?? this.sourceOrder,
      bilibiliCookie: bilibiliCookie ?? this.bilibiliCookie,
      doubanCookie: doubanCookie ?? this.doubanCookie,
      dandanplayAccount: dandanplayAccount ?? this.dandanplayAccount,
      dandanplayPassword: dandanplayPassword ?? this.dandanplayPassword,
      enableThirdPartyFallback:
          enableThirdPartyFallback ?? this.enableThirdPartyFallback,
      autoMatch: autoMatch ?? this.autoMatch,
      defaultAutoLoad: defaultAutoLoad ?? this.defaultAutoLoad,
      maxCount: maxCount ?? this.maxCount,
      heatmapEnabled: heatmapEnabled ?? this.heatmapEnabled,
      preloadNext: preloadNext ?? this.preloadNext,
      traditionalToSimplified:
          traditionalToSimplified ?? this.traditionalToSimplified,
      opacity: opacity ?? this.opacity,
      fontSize: fontSize ?? this.fontSize,
      fontName: fontName ?? this.fontName,
      durationSec: durationSec ?? this.durationSec,
      displayArea: displayArea ?? this.displayArea,
      displayPosition: displayPosition ?? this.displayPosition,
      bold: bold ?? this.bold,
      outline: outline ?? this.outline,
      timeShiftSec: timeShiftSec ?? this.timeShiftSec,
      blockTop: blockTop ?? this.blockTop,
      blockBottom: blockBottom ?? this.blockBottom,
      blockScroll: blockScroll ?? this.blockScroll,
      blockColor: blockColor ?? this.blockColor,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'sourceOrder': sourceOrder,
        'bilibiliCookie': bilibiliCookie,
        'doubanCookie': doubanCookie,
        'dandanplayAccount': dandanplayAccount,
        'dandanplayPassword': dandanplayPassword,
        'enableThirdPartyFallback': enableThirdPartyFallback,
        'autoMatch': autoMatch,
        'defaultAutoLoad': defaultAutoLoad,
        'maxCount': maxCount,
        'heatmapEnabled': heatmapEnabled,
        'preloadNext': preloadNext,
        'traditionalToSimplified': traditionalToSimplified,
        'opacity': opacity,
        'fontSize': fontSize,
        'fontName': fontName,
        'durationSec': durationSec,
        'displayArea': displayArea,
        'displayPosition': displayPosition,
        'bold': bold,
        'outline': outline,
        'timeShiftSec': timeShiftSec,
        'blockTop': blockTop,
        'blockBottom': blockBottom,
        'blockScroll': blockScroll,
        'blockColor': blockColor,
      };

  factory DanmakuSettings.fromJson(Map<String, dynamic> json) {
    bool readBool(String key, bool fallback) =>
        json[key] is bool ? json[key] as bool : fallback;
    double readDouble(String key, double fallback) =>
        json[key] is num ? (json[key] as num).toDouble() : fallback;
    int readInt(String key, int fallback) =>
        json[key] is num ? (json[key] as num).toInt() : fallback;
    String readStr(String key, String fallback) =>
        json[key] != null ? json[key].toString() : fallback;

    List<String> readSourceOrder() {
      final raw = json['sourceOrder'];
      final parsed = <String>[];
      final seen = <String>{};
      if (raw is List) {
        for (final item in raw) {
          final k = item.toString().trim().toLowerCase();
          if (allBuiltInDanmakuSourceKeys.contains(k) && seen.add(k)) {
            parsed.add(k);
          }
        }
      } else if (raw is String && raw.trim().isNotEmpty) {
        for (final part in raw.split(',')) {
          final k = part.trim().toLowerCase();
          if (allBuiltInDanmakuSourceKeys.contains(k) && seen.add(k)) {
            parsed.add(k);
          }
        }
      }
      return parsed.isNotEmpty ? parsed : defaultDanmakuSourceOrder;
    }

    return DanmakuSettings(
      enabled: readBool('enabled', defaults.enabled),
      sourceOrder: readSourceOrder(),
      bilibiliCookie: readStr('bilibiliCookie', defaults.bilibiliCookie),
      doubanCookie: readStr('doubanCookie', defaults.doubanCookie),
      dandanplayAccount:
          readStr('dandanplayAccount', defaults.dandanplayAccount),
      dandanplayPassword:
          readStr('dandanplayPassword', defaults.dandanplayPassword),
      enableThirdPartyFallback: readBool(
        'enableThirdPartyFallback',
        defaults.enableThirdPartyFallback,
      ),
      autoMatch: readBool('autoMatch', defaults.autoMatch),
      defaultAutoLoad: readBool('defaultAutoLoad', defaults.defaultAutoLoad),
      maxCount: readInt('maxCount', defaults.maxCount).clamp(100, 30000),
      heatmapEnabled: readBool('heatmapEnabled', defaults.heatmapEnabled),
      preloadNext: readBool('preloadNext', defaults.preloadNext),
      traditionalToSimplified: readBool(
        'traditionalToSimplified',
        defaults.traditionalToSimplified,
      ),
      opacity: readDouble('opacity', defaults.opacity).clamp(0.05, 1.0),
      fontSize: readDouble('fontSize', defaults.fontSize).clamp(18.0, 96.0),
      fontName: readStr('fontName', defaults.fontName),
      durationSec:
          readDouble('durationSec', defaults.durationSec).clamp(4.0, 24.0),
      displayArea:
          readDouble('displayArea', defaults.displayArea).clamp(0.15, 1.0),
      displayPosition: readStr('displayPosition', defaults.displayPosition),
      bold: readBool('bold', defaults.bold),
      outline: readDouble('outline', defaults.outline).clamp(0.0, 5.0),
      timeShiftSec: readDouble('timeShiftSec', defaults.timeShiftSec),
      blockTop: readBool('blockTop', defaults.blockTop),
      blockBottom: readBool('blockBottom', defaults.blockBottom),
      blockScroll: readBool('blockScroll', defaults.blockScroll),
      blockColor: readBool('blockColor', defaults.blockColor),
    );
  }
}

class DanmakuComment {
  const DanmakuComment({
    required this.p,
    required this.m,
    this.cid = 0,
  });

  final String p;
  final String m;
  final int cid;

  Map<String, dynamic> toJson() => {
        'p': p,
        'm': m,
        if (cid != 0) 'cid': cid,
      };

  factory DanmakuComment.fromJson(Map<String, dynamic> json) {
    return DanmakuComment(
      p: (json['p'] ?? '').toString(),
      m: (json['m'] ?? '').toString(),
      cid: json['cid'] is num ? (json['cid'] as num).toInt() : 0,
    );
  }
}

/// Compact pre-parsed comment delivered to `DanmakuCanvas`.
///
/// Packs 8-bit `mode` and 24-bit `colorRgb` into a single 64-bit unboxed word
/// alongside `t` and `s`, trimming per-item heap footprint across 30k+ items.
class DanmakuRenderItem {
  const DanmakuRenderItem({
    required this.t,
    required int m,
    required int c,
    required this.s,
  }) : _packedModeColor = (m << 24) | (c & 0xFFFFFF);

  /// Timestamp in seconds (unshifted; live timeShiftSec applied in Canvas).
  final double t;

  final int _packedModeColor;

  /// Mode: 1..3 scroll, 4 bottom fixed, 5 top fixed.
  @pragma('vm:prefer-inline')
  int get m => _packedModeColor >> 24;

  /// 24-bit RGB color (`0xRRGGBB`).
  @pragma('vm:prefer-inline')
  int get c => _packedModeColor & 0xFFFFFF;

  /// Sanitized comment text.
  final String s;
}

class DanmakuAnime {
  const DanmakuAnime({
    required this.animeId,
    required this.animeTitle,
    this.bangumiId = '',
    this.type = '',
    this.typeDescription = '',
    this.imageUrl = '',
    this.startDate = '',
    this.episodeCount = 0,
    this.rating = 0.0,
    this.source = '',
  });

  final int animeId;
  final String animeTitle;
  final String bangumiId;
  final String type;
  final String typeDescription;
  final String imageUrl;
  final String startDate;
  final int episodeCount;
  final double rating;
  final String source;

  factory DanmakuAnime.fromJson(Map<String, dynamic> json) {
    return DanmakuAnime(
      animeId: json['animeId'] is num ? (json['animeId'] as num).toInt() : 0,
      animeTitle: (json['animeTitle'] ?? '').toString(),
      bangumiId: (json['bangumiId'] ?? '').toString(),
      type: (json['type'] ?? '').toString(),
      typeDescription: (json['typeDescription'] ?? '').toString(),
      imageUrl: (json['imageUrl'] ?? '').toString(),
      startDate: (json['startDate'] ?? '').toString(),
      episodeCount: json['episodeCount'] is num
          ? (json['episodeCount'] as num).toInt()
          : 0,
      rating: json['rating'] is num ? (json['rating'] as num).toDouble() : 0.0,
      source: (json['source'] ?? '').toString(),
    );
  }
}

class DanmakuEpisode {
  const DanmakuEpisode({
    required this.episodeId,
    required this.episodeTitle,
  });

  final int episodeId;
  final String episodeTitle;

  factory DanmakuEpisode.fromJson(Map<String, dynamic> json) {
    return DanmakuEpisode(
      episodeId:
          json['episodeId'] is num ? (json['episodeId'] as num).toInt() : 0,
      episodeTitle: (json['episodeTitle'] ?? '').toString(),
    );
  }
}

class DanmakuMatchItem {
  const DanmakuMatchItem({
    required this.episodeId,
    required this.animeId,
    required this.animeTitle,
    required this.episodeTitle,
    this.type = '',
    this.typeDescription = '',
    this.shift = 0.0,
    this.imageUrl = '',
  });

  final int episodeId;
  final int animeId;
  final String animeTitle;
  final String episodeTitle;
  final String type;
  final String typeDescription;
  final double shift;
  final String imageUrl;

  factory DanmakuMatchItem.fromJson(Map<String, dynamic> json) {
    return DanmakuMatchItem(
      episodeId:
          json['episodeId'] is num ? (json['episodeId'] as num).toInt() : 0,
      animeId: json['animeId'] is num ? (json['animeId'] as num).toInt() : 0,
      animeTitle: (json['animeTitle'] ?? '').toString(),
      episodeTitle: (json['episodeTitle'] ?? '').toString(),
      type: (json['type'] ?? '').toString(),
      typeDescription: (json['typeDescription'] ?? '').toString(),
      shift: json['shift'] is num ? (json['shift'] as num).toDouble() : 0.0,
      imageUrl: (json['imageUrl'] ?? '').toString(),
    );
  }
}

class DanmakuLoadedInfo {
  const DanmakuLoadedInfo({
    required this.episodeId,
    this.animeId,
    required this.animeTitle,
    required this.episodeTitle,
    required this.totalCount,
    required this.filteredCount,
    required this.renderedCount,
    this.fromCache = false,
  });

  final int episodeId;
  final int? animeId;
  final String animeTitle;
  final String episodeTitle;
  final int totalCount;
  final int filteredCount;
  final int renderedCount;
  final bool fromCache;
}

class DanmakuLoadResult {
  const DanmakuLoadResult({
    required this.info,
    required this.items,
    required this.heatmap,
  });

  final DanmakuLoadedInfo info;
  final List<DanmakuRenderItem> items;
  final DanmakuHeatmapData heatmap;
}

class DanmakuMemoryRecord {
  const DanmakuMemoryRecord({
    required this.mediaKey,
    required this.animeId,
    required this.animeTitle,
    required this.updatedAt,
    this.source = '',
    this.bangumiId = '',
  });

  final String mediaKey;
  final int animeId;
  final String animeTitle;
  final int updatedAt;
  final String source;
  final String bangumiId;

  Map<String, dynamic> toJson() => {
        'mediaKey': mediaKey,
        'animeId': animeId,
        'animeTitle': animeTitle,
        'updatedAt': updatedAt,
        if (source.isNotEmpty) 'source': source,
        if (bangumiId.isNotEmpty) 'bangumiId': bangumiId,
      };

  factory DanmakuMemoryRecord.fromJson(Map<String, dynamic> json) {
    return DanmakuMemoryRecord(
      mediaKey: (json['mediaKey'] ?? '').toString(),
      animeId: json['animeId'] is num ? (json['animeId'] as num).toInt() : 0,
      animeTitle: (json['animeTitle'] ?? '').toString(),
      updatedAt:
          json['updatedAt'] is num ? (json['updatedAt'] as num).toInt() : 0,
      source: (json['source'] ?? '').toString(),
      bangumiId: (json['bangumiId'] ?? '').toString(),
    );
  }
}

class DanmakuFilterRule {
  const DanmakuFilterRule({
    required this.id,
    required this.pattern,
    this.isRegex = false,
    this.enabled = true,
    this.note = '',
  });

  final int id;
  final String pattern;
  final bool isRegex;
  final bool enabled;
  final String note;

  DanmakuFilterRule copyWith({
    int? id,
    String? pattern,
    bool? isRegex,
    bool? enabled,
    String? note,
  }) {
    return DanmakuFilterRule(
      id: id ?? this.id,
      pattern: pattern ?? this.pattern,
      isRegex: isRegex ?? this.isRegex,
      enabled: enabled ?? this.enabled,
      note: note ?? this.note,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'pattern': pattern,
        'isRegex': isRegex,
        'enabled': enabled,
        if (note.isNotEmpty) 'note': note,
      };

  factory DanmakuFilterRule.fromJson(Map<String, dynamic> json) {
    return DanmakuFilterRule(
      id: json['id'] is num ? (json['id'] as num).toInt() : 0,
      pattern: (json['pattern'] ?? json['keyword'] ?? '').toString(),
      isRegex: json['isRegex'] is bool
          ? json['isRegex'] as bool
          : (json['is_regex'] is bool
              ? json['is_regex'] as bool
              : json['type'] == 'regex'),
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      note: (json['note'] ?? '').toString(),
    );
  }
}

class DanmakuHeatmapData {
  const DanmakuHeatmapData({
    required this.buckets,
    required this.rawCounts,
    required this.maxCount,
    required this.durationSec,
  });

  static const DanmakuHeatmapData empty = DanmakuHeatmapData(
    buckets: [],
    rawCounts: [],
    maxCount: 0,
    durationSec: 1.0,
  );

  final List<double> buckets;
  final List<int> rawCounts;
  final int maxCount;
  final double durationSec;
}

class DanmakuCacheStats {
  const DanmakuCacheStats({
    required this.count,
    required this.totalBytes,
  });

  final int count;
  final int totalBytes;
}

enum DanmakuAutoMatchKind {
  loaded,
  candidates,
  empty,
}

class DanmakuAutoMatchOutcome {
  const DanmakuAutoMatchOutcome({
    required this.kind,
    this.loaded,
    this.animes = const [],
    this.selectedAnime,
    this.episodes = const [],
    this.message = '',
  });

  final DanmakuAutoMatchKind kind;
  final DanmakuLoadResult? loaded;
  final List<DanmakuAnime> animes;
  final DanmakuAnime? selectedAnime;
  final List<DanmakuEpisode> episodes;
  final String message;
}
