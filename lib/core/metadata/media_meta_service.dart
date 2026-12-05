import 'dart:collection';

import '../models/media_meta.dart';
import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import '../utils/poster_url_sanitizer.dart';
import '../utils/title_cleaner.dart';

class _ScrapeOutcome {
  const _ScrapeOutcome({this.meta, this.networkError = false});

  final MediaMeta? meta;
  final bool networkError;
}

/// Keyless Douban mobile Rexxar high-res landscape still scraper + optional
/// TMDB backdrop/ClearLogo enhancer, with in-memory LRU, in-flight deduplication,
/// 30-day disk cache, and negative caching.
class MediaMetaService {
  MediaMetaService({
    required this.storage,
    HttpClient? httpClient,
    this.memoryCacheCapacity = 128,
  }) : _http = httpClient ?? HttpClient();

  static const int _minBackdropWidth = 780;

  final StorageService storage;
  final HttpClient _http;
  final int memoryCacheCapacity;

  final LinkedHashMap<String, MediaMeta> _memLru = LinkedHashMap();
  final Map<String, Future<MediaMeta?>> _inflight = {};
  bool _prunedOnce = false;

  /// Returns required HTTP headers for loading scraped artwork.
  /// Automatically adds `Referer: https://m.douban.com/` for `doubanio.com`
  /// URLs to prevent HTTP 418 anti-hotlink rejections.
  static Map<String, String> imageHeadersFor(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('doubanio.com') || lower.contains('douban.com')) {
      return const {
        'Referer': 'https://m.douban.com/',
        'User-Agent': HttpClient.mobileUserAgent,
      };
    }
    return const {};
  }

  /// Fetches metadata (landscape still, rating, year, overview, optional logo)
  /// for [rawTitle]. Returns `null` when unavailable or scraping is disabled.
  Future<MediaMeta?> fetchMeta(
    String rawTitle, {
    String rawYear = '',
  }) async {
    final parsed = TitleCleaner.parse(rawTitle, rawYear);
    if (parsed.cleanTitle.isEmpty || parsed.cacheKey.isEmpty) return null;

    final now = DateTime.now().millisecondsSinceEpoch;
    final memHit = _lruGet(parsed.cacheKey);
    if (memHit != null && !memHit.isExpired(now)) {
      return memHit.isMiss ? null : memHit;
    }

    final existingFuture = _inflight[parsed.cacheKey];
    if (existingFuture != null) {
      return existingFuture;
    }

    final future = _resolveAndCache(parsed);
    _inflight[parsed.cacheKey] = future;
    try {
      return await future;
    } finally {
      _inflight.remove(parsed.cacheKey);
    }
  }

  void clearMemoryCache() {
    _memLru.clear();
  }

  Future<void> clearAllCache() async {
    _memLru.clear();
    await storage.clearMediaMetaCache();
  }

  Future<int> getDiskCacheCount() => storage.getMediaMetaCacheCount();

  Future<MediaMeta?> _resolveAndCache(ParsedTitle parsed) async {
    if (!_prunedOnce) {
      _prunedOnce = true;
      await storage.pruneExpiredMediaMeta();
    }

    final diskHit = await storage.readMediaMeta(parsed.cacheKey);
    if (diskHit != null && !diskHit.isExpired()) {
      _lruPut(parsed.cacheKey, diskHit);
      return diskHit.isMiss ? null : diskHit;
    }

    final tmdbToken = storage.tmdbToken.trim();
    final hasTmdb = tmdbToken.isNotEmpty;
    final doubanEnabled = storage.doubanScrapeEnabled;
    if (!hasTmdb && !doubanEnabled) {
      return null;
    }

    MediaMeta? scraped;
    var hadNetworkError = false;

    if (hasTmdb) {
      final tmdbOutcome = await _scrapeTmdb(parsed, tmdbToken);
      scraped = tmdbOutcome.meta;
      hadNetworkError = hadNetworkError || tmdbOutcome.networkError;
    }

    if (scraped == null && doubanEnabled) {
      final doubanOutcome = await _scrapeDouban(parsed);
      scraped = doubanOutcome.meta;
      hadNetworkError = hadNetworkError || doubanOutcome.networkError;
    }

    if (scraped == null) {
      if (hadNetworkError) {
        // Network error / timeout / 418: short in-memory backoff only.
        final tempFail = MediaMeta.tempFailure(parsed.cleanTitle);
        _lruPut(parsed.cacheKey, tempFail);
        return null;
      }
      final miss = MediaMeta.miss(parsed.cleanTitle);
      _lruPut(parsed.cacheKey, miss);
      await storage.writeMediaMeta(parsed.cacheKey, miss);
      return null;
    }

    final finalMeta = scraped.copyWith(
      cleanTitle: parsed.cleanTitle,
      cachedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _lruPut(parsed.cacheKey, finalMeta);
    await storage.writeMediaMeta(parsed.cacheKey, finalMeta);
    return finalMeta;
  }

  // ---------------------------------------------------------------------------
  // Keyless Douban Mobile Rexxar Pipeline (CupO 2.0.6)
  // ---------------------------------------------------------------------------

  Future<_ScrapeOutcome> _scrapeDouban(ParsedTitle parsed) async {
    try {
      final encodedQ = Uri.encodeQueryComponent(parsed.cleanTitle);
      var doubanId = '';
      var kind = 'movie';
      var bestYear = parsed.year;
      var bestPoster = '';
      var searchNetworkErr = false;

      // Primary: Douban Mobile Rexxar search API.
      final rexxarUrl =
          'https://m.douban.com/rexxar/api/v2/search/weixin?q=$encodedQ&start=0&count=3';
      try {
        final decoded = await _http.getJson(
          rexxarUrl,
          headers: const {'Referer': 'https://m.douban.com/'},
          mobileUa: true,
          receiveTimeout: const Duration(seconds: 8),
        );
        if (decoded is Map) {
          final items = decoded['items'];
          if (items is List && items.isNotEmpty) {
            final best = _pickBestDoubanRexxar(items, parsed);
            if (best != null) {
              doubanId = (best['id'] ?? '').toString().trim();
              kind =
                  (best['_kind'] ?? '').toString().toLowerCase() == 'tv'
                      ? 'tv'
                      : 'movie';
              final yr = (best['year'] ?? '').toString().trim();
              if (yr.isNotEmpty) bestYear = yr;
              bestPoster = _extractDoubanPoster(best);
            }
          }
        }
      } catch (_) {
        searchNetworkErr = true;
      }

      // Fallback: legacy subject_suggest endpoint.
      if (doubanId.isEmpty) {
        final suggestUrl =
            'https://movie.douban.com/j/subject_suggest?q=$encodedQ';
        try {
          final decoded = await _http.getJson(
            suggestUrl,
            headers: const {'Referer': 'https://movie.douban.com/'},
            mobileUa: true,
            receiveTimeout: const Duration(seconds: 8),
          );
          if (decoded is List && decoded.isNotEmpty) {
            final best = _pickBestDoubanSuggest(decoded, parsed);
            if (best != null) {
              doubanId = (best['id'] ?? '').toString().trim();
              kind =
                  (best['type'] ?? '').toString().toLowerCase() == 'tv'
                      ? 'tv'
                      : 'movie';
              final yr = (best['year'] ?? '').toString().trim();
              if (yr.isNotEmpty) bestYear = yr;
              final img = (best['img'] ?? '').toString().trim();
              if (img.isNotEmpty) bestPoster = img;
            }
          }
        } catch (_) {
          searchNetworkErr = true;
        }
      }

      if (doubanId.isEmpty) {
        return _ScrapeOutcome(meta: null, networkError: searchNetworkErr);
      }

      final referer = 'https://m.douban.com/movie/subject/$doubanId/';
      var detailErr = false;
      Map<String, dynamic>? detail = await _fetchDoubanDetail(
        kind,
        doubanId,
        referer,
      );
      if (detail == null) {
        final alt = kind == 'movie' ? 'tv' : 'movie';
        detail = await _fetchDoubanDetail(alt, doubanId, referer);
        if (detail != null) {
          kind = alt;
        } else {
          detailErr = true;
        }
      }

      var rating = 0.0;
      var overview = '';
      var year = bestYear;
      var genres = <String>[];
      var posterUrl = bestPoster;

      if (detail != null) {
        final ratingObj = detail['rating'];
        if (ratingObj is Map && ratingObj['value'] is num) {
          final v = (ratingObj['value'] as num).toDouble();
          if (v > 0.05) rating = v;
        }
        final intro = (detail['intro'] ?? '').toString();
        if (intro.trim().isNotEmpty) {
          overview = intro.replaceAll(RegExp(r'\s+'), ' ').trim();
        }
        final dy = (detail['year'] ?? '').toString().trim();
        if (dy.isNotEmpty) year = dy;
        final rawGenres = detail['genres'];
        if (rawGenres is List) {
          genres = rawGenres
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .take(4)
              .toList();
        }
        final detailPoster = _extractDoubanPoster(detail);
        if (detailPoster.isNotEmpty) posterUrl = detailPoster;
      }

      final photoRes = await _fetchDoubanLandscapeStill(
        kind: kind,
        id: doubanId,
        referer: referer,
      );
      final backdropUrl = photoRes.backdropUrl;

      final sanitizedPoster = PosterUrlSanitizer.sanitize(posterUrl);

      if (backdropUrl.isEmpty &&
          sanitizedPoster.isEmpty &&
          overview.isEmpty &&
          rating <= 0.05) {
        return _ScrapeOutcome(
          meta: null,
          networkError: detailErr || photoRes.networkError,
        );
      }

      return _ScrapeOutcome(
        meta: MediaMeta(
          cleanTitle: parsed.cleanTitle,
          doubanId: doubanId,
          backdropUrl: backdropUrl,
          posterUrl: sanitizedPoster,
          rating: rating,
          year: year,
          genres: genres,
          overview: overview,
          cachedAt: DateTime.now().millisecondsSinceEpoch,
          source: MediaMeta.sourceDouban,
        ),
      );
    } catch (_) {
      return const _ScrapeOutcome(meta: null, networkError: true);
    }
  }

  Future<Map<String, dynamic>?> _fetchDoubanDetail(
    String kind,
    String id,
    String referer,
  ) async {
    try {
      final url = 'https://m.douban.com/rexxar/api/v2/$kind/$id';
      final decoded = await _http.getJson(
        url,
        headers: {'Referer': referer},
        mobileUa: true,
        receiveTimeout: const Duration(seconds: 8),
      );
      if (decoded is! Map) return null;
      final obj = Map<String, dynamic>.from(decoded);
      if (obj.containsKey('code') && !obj.containsKey('id')) return null;
      return obj;
    } catch (_) {
      return null;
    }
  }

  Future<({String backdropUrl, bool networkError})> _fetchDoubanLandscapeStill({
    required String kind,
    required String id,
    required String referer,
  }) async {
    Future<dynamic> requestKind(String k) {
      return _http.getJson(
        'https://m.douban.com/rexxar/api/v2/$k/$id/photos?type=S&start=0&count=6',
        headers: {'Referer': referer},
        mobileUa: true,
        receiveTimeout: const Duration(seconds: 8),
      );
    }

    dynamic decoded;
    try {
      decoded = await requestKind(kind);
    } catch (_) {
      try {
        final alt = kind == 'movie' ? 'tv' : 'movie';
        decoded = await requestKind(alt);
      } catch (_) {
        return (backdropUrl: '', networkError: true);
      }
    }

    if (decoded is! Map) return (backdropUrl: '', networkError: false);
    final photos = decoded['photos'];
    if (photos is! List || photos.isEmpty) {
      return (backdropUrl: '', networkError: false);
    }

    final bestUrl = pickBestLandscapePhotoUrl(photos);
    return (backdropUrl: bestUrl, networkError: false);
  }

  /// Selects the best 16:9 high-resolution landscape still (`width > height`)
  /// from a Douban Rexxar `photos` list. Exposed for unit testing.
  static String pickBestLandscapePhotoUrl(List<dynamic> photos) {
    var bestUrl = '';
    var bestScore = -1.0;

    // Fallback if no photo meets MIN_BACKDROP_WIDTH but a landscape photo exists.
    var fallbackUrl = '';
    var fallbackWidth = 0;

    for (final raw in photos) {
      if (raw is! Map) continue;
      final image = raw['image'];
      if (image is! Map) continue;
      final candidate = image['large'] is Map
          ? Map<String, dynamic>.from(image['large'] as Map)
          : (image['normal'] is Map
              ? Map<String, dynamic>.from(image['normal'] as Map)
              : null);
      if (candidate == null) continue;

      final url = (candidate['url'] ?? '').toString().trim();
      var w = _toInt(candidate['width']);
      var h = _toInt(candidate['height']);
      if (w <= 0) w = _toInt(raw['width']);
      if (h <= 0) h = _toInt(raw['height']);

      if (url.isEmpty || w <= h || h <= 0) continue;

      if (w > fallbackWidth) {
        fallbackWidth = w;
        fallbackUrl = url;
      }

      if (w < _minBackdropWidth) continue;
      final ratio = w / h;
      if (ratio < 1.30 || ratio > 2.60) continue;

      final ratioPenalty = (ratio - 1.777).abs();
      final widthBonus = (w > 1920 ? 1920 : w) / 1000.0;
      final score = 10.0 - ratioPenalty * 4.0 + widthBonus;
      if (score > bestScore) {
        bestScore = score;
        bestUrl = url;
      }
    }

    return bestUrl.isNotEmpty ? bestUrl : fallbackUrl;
  }

  // ---------------------------------------------------------------------------
  // Optional TMDB Enhancement (1080p Backdrop + Transparent ClearLogo)
  // ---------------------------------------------------------------------------

  Future<_ScrapeOutcome> _scrapeTmdb(ParsedTitle parsed, String token) async {
    try {
      final q = Uri.encodeQueryComponent(parsed.cleanTitle);
      final isBearer = token.length > 40 || token.contains('.');
      final authSuffix =
          isBearer ? '' : '&api_key=${Uri.encodeQueryComponent(token)}';
      final headers = <String, String>{
        if (isBearer) 'Authorization': 'Bearer $token',
      };

      final searchUrl =
          'https://api.tmdb.org/3/search/multi?language=zh-CN&include_adult=false&query=$q$authSuffix';
      final searchData = await _http.getJson(
        searchUrl,
        headers: headers,
        receiveTimeout: const Duration(seconds: 8),
      );
      if (searchData is! Map) return const _ScrapeOutcome();
      final results = searchData['results'];
      if (results is! List || results.isEmpty) return const _ScrapeOutcome();

      final best = _pickBestTmdb(results, parsed);
      if (best == null) return const _ScrapeOutcome();

      final mediaType = (best['media_type'] ?? '').toString();
      if (mediaType != 'movie' && mediaType != 'tv') {
        return const _ScrapeOutcome();
      }
      final id = _toInt(best['id']);
      if (id <= 0) return const _ScrapeOutcome();

      final detailUrl =
          'https://api.tmdb.org/3/$mediaType/$id?language=zh-CN&append_to_response=images&include_image_language=zh,en,null$authSuffix';
      final detail = await _http.getJson(
        detailUrl,
        headers: headers,
        receiveTimeout: const Duration(seconds: 8),
      );
      if (detail is! Map) return const _ScrapeOutcome();

      final overview = (detail['overview'] ?? '').toString().trim();
      final rating = detail['vote_average'] is num
          ? (detail['vote_average'] as num).toDouble()
          : 0.0;
      final dateField = mediaType == 'movie' ? 'release_date' : 'first_air_date';
      final dateStr = (detail[dateField] ?? '').toString();
      final year = dateStr.length >= 4 ? dateStr.substring(0, 4) : parsed.year;

      final genres = <String>[];
      if (detail['genres'] is List) {
        for (final g in detail['genres'] as List) {
          if (g is Map) {
            final name = (g['name'] ?? '').toString().trim();
            if (name.isNotEmpty) genres.add(name);
          }
        }
      }

      var backdropUrl = '';
      final backdropPath = (detail['backdrop_path'] ?? '').toString().trim();
      if (backdropPath.isNotEmpty) {
        backdropUrl = 'https://image.tmdb.org/t/p/w1280$backdropPath';
      }

      var posterUrl = '';
      final posterPath = (detail['poster_path'] ?? '').toString().trim();
      if (posterPath.isNotEmpty) {
        posterUrl = 'https://image.tmdb.org/t/p/w500$posterPath';
      }

      var clearLogoUrl = '';
      final images = detail['images'];
      if (images is Map && images['logos'] is List) {
        final logoPath = _pickBestTmdbLogo(images['logos'] as List);
        if (logoPath.isNotEmpty) {
          clearLogoUrl = 'https://image.tmdb.org/t/p/w500$logoPath';
        }
      }

      return _ScrapeOutcome(
        meta: MediaMeta(
          cleanTitle: parsed.cleanTitle,
          backdropUrl: backdropUrl,
          posterUrl: posterUrl,
          rating: rating,
          year: year,
          genres: genres.take(4).toList(),
          overview: overview,
          clearLogoUrl: clearLogoUrl,
          cachedAt: DateTime.now().millisecondsSinceEpoch,
          source: MediaMeta.sourceTmdb,
        ),
      );
    } catch (_) {
      return const _ScrapeOutcome(meta: null, networkError: true);
    }
  }

  // ---------------------------------------------------------------------------
  // Candidate Scoring & Helpers
  // ---------------------------------------------------------------------------

  Map<String, dynamic>? _pickBestDoubanRexxar(
    List<dynamic> items,
    ParsedTitle parsed,
  ) {
    final targetNorm = TitleCleaner.normalizeKey(parsed.cleanTitle);
    Map<String, dynamic>? best;
    var bestScore = -9999;

    for (final el in items) {
      if (el is! Map) continue;
      if ((el['layout'] ?? '').toString() != 'subject') continue;
      final targetType = (el['target_type'] ?? '').toString().toLowerCase();
      if (targetType != 'movie' && targetType != 'tv') continue;
      final target = el['target'];
      if (target is! Map) continue;

      final title = (target['title'] ?? '').toString();
      final subTitle = (target['card_subtitle'] ?? '').toString();
      final year = (target['year'] ?? '').toString();
      var score = _scoreCandidate(targetNorm, parsed.year, title, subTitle, year);
      if (parsed.season.isNotEmpty && title.contains(parsed.season)) {
        score += 18;
      }
      if (score > bestScore) {
        bestScore = score;
        best = Map<String, dynamic>.from(target)..['_kind'] = targetType;
      }
    }
    return bestScore > 0 ? best : null;
  }

  Map<String, dynamic>? _pickBestDoubanSuggest(
    List<dynamic> items,
    ParsedTitle parsed,
  ) {
    final targetNorm = TitleCleaner.normalizeKey(parsed.cleanTitle);
    Map<String, dynamic>? best;
    var bestScore = -9999;

    for (final el in items) {
      if (el is! Map) continue;
      final type = (el['type'] ?? '').toString().toLowerCase();
      if (type != 'movie' && type != 'tv') continue;
      final title = (el['title'] ?? '').toString();
      final subTitle = (el['sub_title'] ?? '').toString();
      final year = (el['year'] ?? '').toString();
      var score = _scoreCandidate(targetNorm, parsed.year, title, subTitle, year);
      if (parsed.season.isNotEmpty && title.contains(parsed.season)) {
        score += 18;
      }
      if (score > bestScore) {
        bestScore = score;
        best = Map<String, dynamic>.from(el);
      }
    }
    return bestScore > 0 ? best : null;
  }

  Map<String, dynamic>? _pickBestTmdb(
    List<dynamic> results,
    ParsedTitle parsed,
  ) {
    final targetNorm = TitleCleaner.normalizeKey(parsed.cleanTitle);
    Map<String, dynamic>? best;
    var bestScore = -9999;

    for (final el in results) {
      if (el is! Map) continue;
      final mt = (el['media_type'] ?? '').toString();
      if (mt != 'movie' && mt != 'tv') continue;
      final title = (el[mt == 'movie' ? 'title' : 'name'] ?? '').toString();
      final orig =
          (el[mt == 'movie' ? 'original_title' : 'original_name'] ?? '')
              .toString();
      final date =
          (el[mt == 'movie' ? 'release_date' : 'first_air_date'] ?? '')
              .toString();
      final y = date.length >= 4 ? date.substring(0, 4) : '';
      var score = _scoreCandidate(targetNorm, parsed.year, title, orig, y);
      if ((el['backdrop_path'] ?? '').toString().isNotEmpty) score += 10;
      if (score > bestScore) {
        bestScore = score;
        best = Map<String, dynamic>.from(el);
      }
    }
    return bestScore > 0 ? best : null;
  }

  String _pickBestTmdbLogo(List<dynamic> logos) {
    var fallback = '';
    for (final el in logos) {
      if (el is! Map) continue;
      final path = (el['file_path'] ?? '').toString().trim();
      if (path.isEmpty || path.endsWith('.svg')) continue;
      final lang = (el['iso_639_1'] ?? '').toString();
      if (lang == 'zh') return path;
      if (fallback.isEmpty && (lang == 'en' || lang.isEmpty)) {
        fallback = path;
      }
    }
    return fallback;
  }

  int _scoreCandidate(
    String targetNorm,
    String targetYear,
    String title,
    String altTitle,
    String candYear,
  ) {
    final normTitle = TitleCleaner.normalizeKey(title);
    final normAlt = TitleCleaner.normalizeKey(altTitle);
    var score = 0;
    if (targetNorm == normTitle || targetNorm == normAlt) {
      score += 100;
    } else if (normTitle.isNotEmpty &&
        (normTitle.startsWith(targetNorm) || targetNorm.startsWith(normTitle))) {
      score += 65;
    } else if (normTitle.isNotEmpty &&
        (normTitle.contains(targetNorm) || targetNorm.contains(normTitle))) {
      score += 40;
    } else if (normAlt.isNotEmpty &&
        (normAlt.contains(targetNorm) || targetNorm.contains(normAlt))) {
      score += 30;
    } else {
      return -100;
    }

    if (targetYear.isNotEmpty && candYear.isNotEmpty) {
      if (targetYear == candYear) {
        score += 30;
      } else {
        final y1 = int.tryParse(targetYear);
        final y2 = int.tryParse(candYear);
        if (y1 != null && y2 != null) {
          final diff = (y1 - y2).abs();
          if (diff == 1) {
            score += 10;
          } else if (diff >= 3) {
            score -= 20;
          }
        }
      }
    }
    return score;
  }

  String _extractDoubanPoster(Map<String, dynamic> obj) {
    final coverUrl = (obj['cover_url'] ?? '').toString().trim();
    if (coverUrl.isNotEmpty) return coverUrl;
    final pic = obj['pic'];
    if (pic is Map) {
      final large = (pic['large'] ?? '').toString().trim();
      if (large.isNotEmpty) return large;
      final normal = (pic['normal'] ?? '').toString().trim();
      if (normal.isNotEmpty) return normal;
    }
    return '';
  }

  MediaMeta? _lruGet(String key) {
    final value = _memLru.remove(key);
    if (value != null) {
      _memLru[key] = value;
    }
    return value;
  }

  void _lruPut(String key, MediaMeta value) {
    _memLru.remove(key);
    _memLru[key] = value;
    while (_memLru.length > memoryCacheCapacity) {
      _memLru.remove(_memLru.keys.first);
    }
  }

  static int _toInt(dynamic value) {
    if (value is num) return value.toInt();
    return int.tryParse((value ?? '').toString()) ?? 0;
  }
}
