/// Built-in DanDanPlay v2-compatible API constants ported from `moontv-desktop`.
const String builtinDanmakuApiBase =
    'https://mtvpls-danmu.netlify.app/87654321';
const String builtinDanmakuApiToken = '87654321';

/// Complete 23-field Danmaku configuration matching `moontv-desktop`'s
/// `DanmakuSettings` 1:1.
class DanmakuSettings {
  const DanmakuSettings({
    this.enabled = true,
    this.sourceType = 'builtin',
    this.apiBase = 'http://localhost:9321',
    this.apiToken = builtinDanmakuApiToken,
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
  final String sourceType; // 'builtin' | 'custom'
  final String apiBase;
  final String apiToken;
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

  /// Resets the 13 style/offset/filter playback controls to defaults while
  /// keeping global source/API/feature settings intact.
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
    String? sourceType,
    String? apiBase,
    String? apiToken,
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
      sourceType: sourceType ?? this.sourceType,
      apiBase: apiBase ?? this.apiBase,
      apiToken: apiToken ?? this.apiToken,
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
        'sourceType': sourceType,
        'apiBase': apiBase,
        'apiToken': apiToken,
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

    return DanmakuSettings(
      enabled: readBool('enabled', defaults.enabled),
      sourceType: readStr('sourceType', defaults.sourceType) == 'custom'
          ? 'custom'
          : 'builtin',
      apiBase: readStr('apiBase', defaults.apiBase),
      apiToken: readStr('apiToken', defaults.apiToken),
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
class DanmakuRenderItem {
  const DanmakuRenderItem({
    required this.t,
    required this.m,
    required this.c,
    required this.s,
  });

  /// Timestamp in seconds (unshifted; live timeShiftSec applied in Canvas).
  final double t;

  /// Mode: 1..3 scroll, 4 bottom fixed, 5 top fixed.
  final int m;

  /// 24-bit RGB color (`0xRRGGBB`).
  final int c;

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
  });

  final String mediaKey;
  final int animeId;
  final String animeTitle;
  final int updatedAt;

  Map<String, dynamic> toJson() => {
        'mediaKey': mediaKey,
        'animeId': animeId,
        'animeTitle': animeTitle,
        'updatedAt': updatedAt,
      };

  factory DanmakuMemoryRecord.fromJson(Map<String, dynamic> json) {
    return DanmakuMemoryRecord(
      mediaKey: (json['mediaKey'] ?? '').toString(),
      animeId: json['animeId'] is num ? (json['animeId'] as num).toInt() : 0,
      animeTitle: (json['animeTitle'] ?? '').toString(),
      updatedAt:
          json['updatedAt'] is num ? (json['updatedAt'] as num).toInt() : 0,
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
