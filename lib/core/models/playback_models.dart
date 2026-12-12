import 'vod_item.dart';

class SubtitleTrack {
  const SubtitleTrack({
    required this.title,
    required this.url,
    this.language = '',
    this.format = '',
    this.isExternal = true,
  });

  final String title;
  final String url;
  final String language;
  final String format;
  final bool isExternal;

  Map<String, dynamic> toJson() => {
        'title': title,
        'url': url,
        'language': language,
        if (format.isNotEmpty) 'format': format,
        if (!isExternal) 'isExternal': isExternal,
      };

  factory SubtitleTrack.fromJson(Map<String, dynamic> json) {
    return SubtitleTrack(
      title: (json['title'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      language: (json['language'] ?? '').toString(),
      format: (json['format'] ?? '').toString(),
      isExternal:
          json['isExternal'] is bool ? json['isExternal'] as bool : true,
    );
  }
}

class StreamVariant {
  const StreamVariant({
    required this.label,
    required this.url,
    this.headers = const {},
    this.useLocalProxy = false,
    this.mirrorUrls = const [],
  });

  final String label;
  final String url;
  final Map<String, String> headers;
  final bool useLocalProxy;
  final List<String> mirrorUrls;

  StreamVariant copyWith({
    String? label,
    String? url,
    Map<String, String>? headers,
    bool? useLocalProxy,
    List<String>? mirrorUrls,
  }) {
    return StreamVariant(
      label: label ?? this.label,
      url: url ?? this.url,
      headers: headers ?? this.headers,
      useLocalProxy: useLocalProxy ?? this.useLocalProxy,
      mirrorUrls: mirrorUrls ?? this.mirrorUrls,
    );
  }

  Map<String, dynamic> toJson() => {
        'label': label,
        'url': url,
        'headers': headers,
        'useLocalProxy': useLocalProxy,
        if (mirrorUrls.isNotEmpty) 'mirrorUrls': mirrorUrls,
      };

  factory StreamVariant.fromJson(Map<String, dynamic> json) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        headers[k.toString()] = (v ?? '').toString();
      });
    }
    final mirrors = json['mirrorUrls'] is List
        ? (json['mirrorUrls'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    return StreamVariant(
      label: (json['label'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      headers: headers,
      useLocalProxy:
          json['useLocalProxy'] is bool ? json['useLocalProxy'] as bool : false,
      mirrorUrls: mirrors,
    );
  }
}

class PlayableStream {
  const PlayableStream({
    required this.url,
    this.headers = const {},
    this.title = '',
    this.qualityLabel = '',
    this.subtitles = const [],
    this.variants = const [],
    this.useLocalProxy = false,
    this.mirrorUrls = const [],
  });

  final String url;
  final Map<String, String> headers;
  final String title;
  final String qualityLabel;
  final List<SubtitleTrack> subtitles;
  final List<StreamVariant> variants;
  final bool useLocalProxy;
  final List<String> mirrorUrls;

  PlayableStream copyWith({
    String? url,
    Map<String, String>? headers,
    String? title,
    String? qualityLabel,
    List<SubtitleTrack>? subtitles,
    List<StreamVariant>? variants,
    bool? useLocalProxy,
    List<String>? mirrorUrls,
  }) {
    return PlayableStream(
      url: url ?? this.url,
      headers: headers ?? this.headers,
      title: title ?? this.title,
      qualityLabel: qualityLabel ?? this.qualityLabel,
      subtitles: subtitles ?? this.subtitles,
      variants: variants ?? this.variants,
      useLocalProxy: useLocalProxy ?? this.useLocalProxy,
      mirrorUrls: mirrorUrls ?? this.mirrorUrls,
    );
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'headers': headers,
        'title': title,
        'qualityLabel': qualityLabel,
        'subtitles': subtitles.map((s) => s.toJson()).toList(),
        'variants': variants.map((v) => v.toJson()).toList(),
        'useLocalProxy': useLocalProxy,
        if (mirrorUrls.isNotEmpty) 'mirrorUrls': mirrorUrls,
      };

  factory PlayableStream.fromJson(Map<String, dynamic> json) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        headers[k.toString()] = (v ?? '').toString();
      });
    }
    final subtitles = <SubtitleTrack>[];
    if (json['subtitles'] is List) {
      for (final item in json['subtitles'] as List) {
        if (item is Map) {
          subtitles.add(SubtitleTrack.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final variants = <StreamVariant>[];
    if (json['variants'] is List) {
      for (final item in json['variants'] as List) {
        if (item is Map) {
          variants.add(StreamVariant.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final mirrors = json['mirrorUrls'] is List
        ? (json['mirrorUrls'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    return PlayableStream(
      url: (json['url'] ?? '').toString(),
      headers: headers,
      title: (json['title'] ?? '').toString(),
      qualityLabel: (json['qualityLabel'] ?? '').toString(),
      subtitles: subtitles,
      variants: variants,
      useLocalProxy:
          json['useLocalProxy'] is bool ? json['useLocalProxy'] as bool : false,
      mirrorUrls: mirrors,
    );
  }
}

class EpisodeProgressEntry {
  const EpisodeProgressEntry({
    required this.positionMs,
    required this.durationMs,
    this.updatedAt = 0,
    this.season,
    this.episode,
  });

  final int positionMs;
  final int durationMs;
  final int updatedAt;
  final int? season;
  final int? episode;

  double get progress {
    if (durationMs <= 0) return 0.0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toJson() => {
        'positionMs': positionMs,
        'durationMs': durationMs,
        if (updatedAt > 0) 'updatedAt': updatedAt,
        if (season != null && season! > 0) 'season': season,
        if (episode != null && episode! >= 0) 'episode': episode,
      };

  factory EpisodeProgressEntry.fromJson(Map<String, dynamic> json) {
    final posMs = json['positionMs'] is num
        ? (json['positionMs'] as num).toInt()
        : (json['positionSec'] is num
            ? ((json['positionSec'] as num).toDouble() * 1000).round()
            : 0);
    final durMs = json['durationMs'] is num
        ? (json['durationMs'] as num).toInt()
        : (json['durationSec'] is num
            ? ((json['durationSec'] as num).toDouble() * 1000).round()
            : 0);
    return EpisodeProgressEntry(
      positionMs: posMs < 0 ? 0 : posMs,
      durationMs: durMs < 0 ? 0 : durMs,
      updatedAt:
          json['updatedAt'] is num ? (json['updatedAt'] as num).toInt() : 0,
      season: json['season'] is num ? (json['season'] as num).toInt() : null,
      episode:
          json['episode'] is num ? (json['episode'] as num).toInt() : null,
    );
  }
}

class WatchHistoryItem {
  const WatchHistoryItem({
    required this.vodKey,
    required this.siteKey,
    required this.siteName,
    required this.vodId,
    required this.title,
    this.posterUrl = '',
    this.episodeName = '',
    this.episodeIndex = 0,
    this.routeIndex = 0,
    this.positionMs = 0,
    this.durationMs = 0,
    required this.updatedAt,
    this.year = '',
    this.tmdbId = '',
    this.mediaType = '',
    this.totalEpisodes = 1,
    this.shareUrl = '',
    this.passcode = '',
    this.panProvider = '',
    this.routeName = '',
    this.episodeProgress = const {},
    this.isShortDrama = false,
  });

  final String vodKey;
  final String siteKey;
  final String siteName;
  final String vodId;
  final String title;
  final String posterUrl;
  final String episodeName;
  final int episodeIndex;
  final int routeIndex;
  final int positionMs;
  final int durationMs;
  final int updatedAt;

  /// Extended cross-source unification & PanSou recovery metadata (ported from
  /// `moontv-desktop` `PlayRecord`).
  final String year;
  final String tmdbId;
  final String mediaType; // 'movie' | 'tv' | ''
  final int totalEpisodes;
  final String shareUrl;
  final String passcode;
  final String panProvider;
  final String routeName;
  final Map<String, EpisodeProgressEntry> episodeProgress;
  final bool isShortDrama;

  double get progress {
    if (durationMs <= 0) return 0.0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  WatchHistoryItem copyWith({
    String? vodKey,
    String? siteKey,
    String? siteName,
    String? vodId,
    String? title,
    String? posterUrl,
    String? episodeName,
    int? episodeIndex,
    int? routeIndex,
    int? positionMs,
    int? durationMs,
    int? updatedAt,
    String? year,
    String? tmdbId,
    String? mediaType,
    int? totalEpisodes,
    String? shareUrl,
    String? passcode,
    String? panProvider,
    String? routeName,
    Map<String, EpisodeProgressEntry>? episodeProgress,
    bool? isShortDrama,
  }) {
    return WatchHistoryItem(
      vodKey: vodKey ?? this.vodKey,
      siteKey: siteKey ?? this.siteKey,
      siteName: siteName ?? this.siteName,
      vodId: vodId ?? this.vodId,
      title: title ?? this.title,
      posterUrl: posterUrl ?? this.posterUrl,
      episodeName: episodeName ?? this.episodeName,
      episodeIndex: episodeIndex ?? this.episodeIndex,
      routeIndex: routeIndex ?? this.routeIndex,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      updatedAt: updatedAt ?? this.updatedAt,
      year: year ?? this.year,
      tmdbId: tmdbId ?? this.tmdbId,
      mediaType: mediaType ?? this.mediaType,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      shareUrl: shareUrl ?? this.shareUrl,
      passcode: passcode ?? this.passcode,
      panProvider: panProvider ?? this.panProvider,
      routeName: routeName ?? this.routeName,
      episodeProgress: episodeProgress ?? this.episodeProgress,
      isShortDrama: isShortDrama ?? this.isShortDrama,
    );
  }

  Map<String, dynamic> toJson() => {
        'vodKey': vodKey,
        'siteKey': siteKey,
        'siteName': siteName,
        'vodId': vodId,
        'title': title,
        'posterUrl': posterUrl,
        'episodeName': episodeName,
        'episodeIndex': episodeIndex,
        'routeIndex': routeIndex,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'updatedAt': updatedAt,
        if (year.isNotEmpty) 'year': year,
        if (tmdbId.isNotEmpty) 'tmdbId': tmdbId,
        if (mediaType.isNotEmpty) 'mediaType': mediaType,
        if (totalEpisodes > 1) 'totalEpisodes': totalEpisodes,
        if (shareUrl.isNotEmpty) 'shareUrl': shareUrl,
        if (passcode.isNotEmpty) 'passcode': passcode,
        if (panProvider.isNotEmpty) 'panProvider': panProvider,
        if (routeName.isNotEmpty) 'routeName': routeName,
        if (episodeProgress.isNotEmpty)
          'episodeProgress':
              episodeProgress.map((k, v) => MapEntry(k, v.toJson())),
        if (isShortDrama) 'isShortDrama': true,
      };

  factory WatchHistoryItem.fromJson(Map<String, dynamic> json) {
    final siteKey = (json['siteKey'] ?? '').toString();
    final vodId = (json['vodId'] ?? '').toString();
    final rawKey = (json['vodKey'] ?? '').toString();
    final rawProg = json['episodeProgress'];
    final epProgress = <String, EpisodeProgressEntry>{};
    if (rawProg is Map) {
      rawProg.forEach((k, v) {
        if (v is Map) {
          epProgress[k.toString()] =
              EpisodeProgressEntry.fromJson(Map<String, dynamic>.from(v));
        }
      });
    }
    return WatchHistoryItem(
      vodKey: rawKey.isNotEmpty ? rawKey : '$siteKey::$vodId',
      siteKey: siteKey,
      siteName: (json['siteName'] ?? '').toString(),
      vodId: vodId,
      title: (json['title'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      episodeName: (json['episodeName'] ?? '').toString(),
      episodeIndex:
          json['episodeIndex'] is num ? (json['episodeIndex'] as num).toInt() : 0,
      routeIndex:
          json['routeIndex'] is num ? (json['routeIndex'] as num).toInt() : 0,
      positionMs:
          json['positionMs'] is num ? (json['positionMs'] as num).toInt() : 0,
      durationMs:
          json['durationMs'] is num ? (json['durationMs'] as num).toInt() : 0,
      updatedAt: json['updatedAt'] is num
          ? (json['updatedAt'] as num).toInt()
          : DateTime.now().millisecondsSinceEpoch,
      year: (json['year'] ?? '').toString(),
      tmdbId: (json['tmdbId'] ?? '').toString(),
      mediaType: (json['mediaType'] ?? '').toString(),
      totalEpisodes: json['totalEpisodes'] is num
          ? (json['totalEpisodes'] as num).toInt().clamp(1, 100000)
          : 1,
      shareUrl: (json['shareUrl'] ?? '').toString(),
      passcode: (json['passcode'] ?? '').toString(),
      panProvider: (json['panProvider'] ?? '').toString(),
      routeName: (json['routeName'] ?? '').toString(),
      episodeProgress: epProgress,
      isShortDrama: json['isShortDrama'] == true,
    );
  }
}

class FavoriteItem {
  const FavoriteItem({
    required this.vodKey,
    required this.siteKey,
    required this.siteName,
    required this.vodId,
    required this.title,
    this.posterUrl = '',
    this.remarks = '',
    this.year = '',
    required this.addedAt,
  });

  final String vodKey;
  final String siteKey;
  final String siteName;
  final String vodId;
  final String title;
  final String posterUrl;
  final String remarks;
  final String year;
  final int addedAt;

  Map<String, dynamic> toJson() => {
        'vodKey': vodKey,
        'siteKey': siteKey,
        'siteName': siteName,
        'vodId': vodId,
        'title': title,
        'posterUrl': posterUrl,
        'remarks': remarks,
        'year': year,
        'addedAt': addedAt,
      };

  factory FavoriteItem.fromJson(Map<String, dynamic> json) {
    final siteKey = (json['siteKey'] ?? '').toString();
    final vodId = (json['vodId'] ?? '').toString();
    final rawKey = (json['vodKey'] ?? '').toString();
    return FavoriteItem(
      vodKey: rawKey.isNotEmpty ? rawKey : '$siteKey::$vodId',
      siteKey: siteKey,
      siteName: (json['siteName'] ?? '').toString(),
      vodId: vodId,
      title: (json['title'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      remarks: (json['remarks'] ?? '').toString(),
      year: (json['year'] ?? '').toString(),
      addedAt: json['addedAt'] is num
          ? (json['addedAt'] as num).toInt()
          : DateTime.now().millisecondsSinceEpoch,
    );
  }
}

class SearchChunk {
  const SearchChunk({
    required this.siteKey,
    required this.siteName,
    required this.isPanSite,
    this.items = const [],
    this.completed = false,
    this.error = '',
  });

  final String siteKey;
  final String siteName;
  final bool isPanSite;
  final List<VodItem> items;
  final bool completed;
  final String error;

  Map<String, dynamic> toJson() => {
        'siteKey': siteKey,
        'siteName': siteName,
        'isPanSite': isPanSite,
        'items': items.map((e) => e.toJson()).toList(),
        'completed': completed,
        'error': error,
      };

  factory SearchChunk.fromJson(Map<String, dynamic> json) {
    final items = <VodItem>[];
    if (json['items'] is List) {
      for (final item in json['items'] as List) {
        if (item is Map) {
          items.add(VodItem.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return SearchChunk(
      siteKey: (json['siteKey'] ?? '').toString(),
      siteName: (json['siteName'] ?? '').toString(),
      isPanSite: json['isPanSite'] is bool ? json['isPanSite'] as bool : false,
      items: items,
      completed: json['completed'] is bool ? json['completed'] as bool : false,
      error: (json['error'] ?? '').toString(),
    );
  }
}

/// Per-series / per-media automatic skip intro & outro configuration.
///
/// - [introMs]: absolute offset from the beginning of each episode (e.g., 90s).
/// - [outroMs]: remaining duration before the end of each episode (e.g., 120s),
///   so episodes with varying total lengths still trigger accurately at credits.
class SkipIntroOutroConfig {
  const SkipIntroOutroConfig({
    this.enabled = true,
    this.introMs = 0,
    this.outroMs = 0,
    this.updatedAt = 0,
  });

  static const SkipIntroOutroConfig empty = SkipIntroOutroConfig();

  final bool enabled;
  final int introMs;
  final int outroMs;
  final int updatedAt;

  bool get hasIntro => introMs > 0;
  bool get hasOutro => outroMs > 0;
  bool get hasAnyTime => hasIntro || hasOutro;
  bool get isActive => enabled && hasAnyTime;

  /// Computes the playback position (in ms) at which outro skipping should fire
  /// for a video of length [durationMs], or `null` if outro cannot safely apply.
  int? outroTriggerMs(int durationMs) {
    if (!hasOutro || durationMs <= 0) return null;
    final trigger = durationMs - outroMs;
    final minTrigger = (introMs > 0 ? introMs : 0) + 5000;
    if (trigger <= minTrigger || trigger >= durationMs) return null;
    return trigger;
  }

  SkipIntroOutroConfig copyWith({
    bool? enabled,
    int? introMs,
    int? outroMs,
    int? updatedAt,
  }) {
    return SkipIntroOutroConfig(
      enabled: enabled ?? this.enabled,
      introMs: introMs ?? this.introMs,
      outroMs: outroMs ?? this.outroMs,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'introMs': introMs,
        'outroMs': outroMs,
        if (updatedAt > 0) 'updatedAt': updatedAt,
      };

  factory SkipIntroOutroConfig.fromJson(Map<String, dynamic> json) {
    final intro = json['introMs'] is num ? (json['introMs'] as num).toInt() : 0;
    final outro = json['outroMs'] is num ? (json['outroMs'] as num).toInt() : 0;
    return SkipIntroOutroConfig(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      introMs: intro < 0 ? 0 : intro,
      outroMs: outro < 0 ? 0 : outro,
      updatedAt:
          json['updatedAt'] is num ? (json['updatedAt'] as num).toInt() : 0,
    );
  }
}
