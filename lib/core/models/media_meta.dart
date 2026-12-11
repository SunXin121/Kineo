class MediaMeta {
  const MediaMeta({
    required this.cleanTitle,
    this.doubanId = '',
    this.tmdbId,
    this.mediaType = '',
    this.backdropUrl = '',
    this.posterUrl = '',
    this.rating = 0.0,
    this.voteCount = 0,
    this.runtimeMinutes = 0,
    this.year = '',
    this.area = '',
    this.director = '',
    this.actor = '',
    this.status = '',
    this.genres = const [],
    this.overview = '',
    this.clearLogoUrl = '',
    required this.cachedAt,
    this.source = sourceDouban,
    this.isMiss = false,
  });

  static const String sourceDouban = 'douban';
  static const String sourceTmdb = 'tmdb';
  static const String sourceMiss = 'miss';
  static const String sourceTempFailure = 'temp_failure';

  static const Duration hitTtl = Duration(days: 30);
  static const Duration missTtl = Duration(days: 3);
  static const Duration tempFailureTtl = Duration(minutes: 10);
  static final RegExp _genreSplitRegex = RegExp(r'[,/·]');

  final String cleanTitle;
  final String doubanId;
  final int? tmdbId;
  final String mediaType;
  final String backdropUrl;
  final String posterUrl;
  final double rating;
  final int voteCount;
  final int runtimeMinutes;
  final String year;
  final String area;
  final String director;
  final String actor;
  final String status;
  final List<String> genres;
  final String overview;
  final String clearLogoUrl;
  final int cachedAt;
  final String source;
  final bool isMiss;

  bool get isTempFailure => source == sourceTempFailure;
  bool get hasValidBackdrop => backdropUrl.trim().isNotEmpty;
  bool get hasValidRating => rating > 0.05;

  bool isExpired([int? nowMs]) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final age = now - cachedAt;
    if (isTempFailure) return age > tempFailureTtl.inMilliseconds;
    if (isMiss) return age > missTtl.inMilliseconds;
    return age > hitTtl.inMilliseconds;
  }

  factory MediaMeta.miss(String cleanTitle) => MediaMeta(
        cleanTitle: cleanTitle,
        cachedAt: DateTime.now().millisecondsSinceEpoch,
        source: sourceMiss,
        isMiss: true,
      );

  factory MediaMeta.tempFailure(String cleanTitle) => MediaMeta(
        cleanTitle: cleanTitle,
        cachedAt: DateTime.now().millisecondsSinceEpoch,
        source: sourceTempFailure,
        isMiss: true,
      );

  MediaMeta copyWith({
    String? cleanTitle,
    String? doubanId,
    int? tmdbId,
    String? mediaType,
    String? backdropUrl,
    String? posterUrl,
    double? rating,
    int? voteCount,
    int? runtimeMinutes,
    String? year,
    String? area,
    String? director,
    String? actor,
    String? status,
    List<String>? genres,
    String? overview,
    String? clearLogoUrl,
    int? cachedAt,
    String? source,
    bool? isMiss,
  }) {
    return MediaMeta(
      cleanTitle: cleanTitle ?? this.cleanTitle,
      doubanId: doubanId ?? this.doubanId,
      tmdbId: tmdbId ?? this.tmdbId,
      mediaType: mediaType ?? this.mediaType,
      backdropUrl: backdropUrl ?? this.backdropUrl,
      posterUrl: posterUrl ?? this.posterUrl,
      rating: rating ?? this.rating,
      voteCount: voteCount ?? this.voteCount,
      runtimeMinutes: runtimeMinutes ?? this.runtimeMinutes,
      year: year ?? this.year,
      area: area ?? this.area,
      director: director ?? this.director,
      actor: actor ?? this.actor,
      status: status ?? this.status,
      genres: genres ?? this.genres,
      overview: overview ?? this.overview,
      clearLogoUrl: clearLogoUrl ?? this.clearLogoUrl,
      cachedAt: cachedAt ?? this.cachedAt,
      source: source ?? this.source,
      isMiss: isMiss ?? this.isMiss,
    );
  }

  Map<String, dynamic> toJson() => {
        'cleanTitle': cleanTitle,
        'doubanId': doubanId,
        if (tmdbId != null && tmdbId! > 0) 'tmdbId': tmdbId,
        if (mediaType.isNotEmpty) 'mediaType': mediaType,
        'backdropUrl': backdropUrl,
        'posterUrl': posterUrl,
        'rating': rating,
        if (voteCount > 0) 'voteCount': voteCount,
        if (runtimeMinutes > 0) 'runtimeMinutes': runtimeMinutes,
        'year': year,
        if (area.isNotEmpty) 'area': area,
        if (director.isNotEmpty) 'director': director,
        if (actor.isNotEmpty) 'actor': actor,
        if (status.isNotEmpty) 'status': status,
        'genres': genres,
        'overview': overview,
        'clearLogoUrl': clearLogoUrl,
        'cachedAt': cachedAt,
        'source': source,
        'isMiss': isMiss,
      };

  factory MediaMeta.fromJson(Map<String, dynamic> json) {
    final rawGenres = json['genres'];
    final genres = <String>[];
    if (rawGenres is List) {
      for (final g in rawGenres) {
        final s = g.toString().trim();
        if (s.isNotEmpty) genres.add(s);
      }
    } else if (rawGenres is String && rawGenres.trim().isNotEmpty) {
      for (final part in rawGenres.split(_genreSplitRegex)) {
        final s = part.trim();
        if (s.isNotEmpty) genres.add(s);
      }
    }

    final parsedTmdbId = json['tmdbId'] is num
        ? (json['tmdbId'] as num).toInt()
        : int.tryParse((json['tmdbId'] ?? '').toString());

    return MediaMeta(
      cleanTitle: (json['cleanTitle'] ?? '').toString(),
      doubanId: (json['doubanId'] ?? '').toString(),
      tmdbId: parsedTmdbId != null && parsedTmdbId > 0 ? parsedTmdbId : null,
      mediaType: (json['mediaType'] ?? '').toString(),
      backdropUrl: (json['backdropUrl'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      rating: json['rating'] is num ? (json['rating'] as num).toDouble() : 0.0,
      voteCount:
          json['voteCount'] is num ? (json['voteCount'] as num).toInt() : 0,
      runtimeMinutes: json['runtimeMinutes'] is num
          ? (json['runtimeMinutes'] as num).toInt()
          : 0,
      year: (json['year'] ?? '').toString(),
      area: (json['area'] ?? '').toString(),
      director: (json['director'] ?? '').toString(),
      actor: (json['actor'] ?? '').toString(),
      status: (json['status'] ?? '').toString(),
      genres: genres,
      overview: (json['overview'] ?? '').toString(),
      clearLogoUrl: (json['clearLogoUrl'] ?? '').toString(),
      cachedAt: json['cachedAt'] is num
          ? (json['cachedAt'] as num).toInt()
          : DateTime.now().millisecondsSinceEpoch,
      source: (json['source'] ?? sourceDouban).toString(),
      isMiss: json['isMiss'] is bool ? json['isMiss'] as bool : false,
    );
  }
}

/// A single Douban short review item displayed below the embedded player.
class DoubanComment {
  const DoubanComment({
    required this.id,
    required this.userName,
    this.userAvatar = '',
    this.rating,
    required this.content,
    this.time = '',
    this.votes = 0,
  });

  final String id;
  final String userName;
  final String userAvatar;

  /// 1..5 stars when provided by the user.
  final int? rating;
  final String content;
  final String time;
  final int votes;
}

/// Paginated response for Douban short reviews.
class DoubanCommentsPage {
  const DoubanCommentsPage({
    required this.comments,
    required this.total,
    required this.start,
    required this.limit,
    required this.hasMore,
    this.channel = '',
    this.doubanId = '',
  });

  final List<DoubanComment> comments;
  final int total;
  final int start;
  final int limit;
  final bool hasMore;
  final String channel;
  final String doubanId;
}

/// Unified related recommendation item sourced from Douban Rexxar or TMDB.
class SmartRecommendationItem {
  const SmartRecommendationItem({
    required this.title,
    this.posterUrl = '',
    this.rating = 0.0,
    this.year = '',
    this.mediaType = 'movie',
    required this.source,
    this.doubanId = '',
    this.tmdbId,
  });

  final String title;
  final String posterUrl;
  final double rating;
  final String year;
  final String mediaType;
  final String source; // 'douban' | 'tmdb'
  final String doubanId;
  final int? tmdbId;
}

/// Result container returned by [MediaMetaService.fetchSmartRecommendations].
class SmartRecommendationsResult {
  const SmartRecommendationsResult({
    required this.mode,
    required this.items,
    this.resolvedSources = const [],
  });

  final String mode; // 'mixed' | 'douban' | 'tmdb'
  final List<SmartRecommendationItem> items;
  final List<String> resolvedSources;
}
