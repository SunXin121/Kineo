class MediaMeta {
  const MediaMeta({
    required this.cleanTitle,
    this.doubanId = '',
    this.backdropUrl = '',
    this.posterUrl = '',
    this.rating = 0.0,
    this.year = '',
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

  final String cleanTitle;
  final String doubanId;
  final String backdropUrl;
  final String posterUrl;
  final double rating;
  final String year;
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
    String? backdropUrl,
    String? posterUrl,
    double? rating,
    String? year,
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
      backdropUrl: backdropUrl ?? this.backdropUrl,
      posterUrl: posterUrl ?? this.posterUrl,
      rating: rating ?? this.rating,
      year: year ?? this.year,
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
        'backdropUrl': backdropUrl,
        'posterUrl': posterUrl,
        'rating': rating,
        'year': year,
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
      for (final part in rawGenres.split(RegExp(r'[,/·]'))) {
        final s = part.trim();
        if (s.isNotEmpty) genres.add(s);
      }
    }

    return MediaMeta(
      cleanTitle: (json['cleanTitle'] ?? '').toString(),
      doubanId: (json['doubanId'] ?? '').toString(),
      backdropUrl: (json['backdropUrl'] ?? '').toString(),
      posterUrl: (json['posterUrl'] ?? '').toString(),
      rating: json['rating'] is num ? (json['rating'] as num).toDouble() : 0.0,
      year: (json['year'] ?? '').toString(),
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
