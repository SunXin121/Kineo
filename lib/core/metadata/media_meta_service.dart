import 'dart:async';
import 'dart:collection';

import 'package:html/parser.dart' as html_parser;

import '../models/media_meta.dart';
import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import '../utils/poster_url_sanitizer.dart';
import '../utils/title_cleaner.dart';

class _TimedCacheEntry<T> {
  const _TimedCacheEntry(this.value, this.expiresAtMs);

  final T value;
  final int expiresAtMs;

  bool get isFresh => DateTime.now().millisecondsSinceEpoch < expiresAtMs;
}

class _ScrapeOutcome {
  const _ScrapeOutcome({this.meta, this.networkError = false});

  final MediaMeta? meta;
  final bool networkError;
}

class _ScrapeSemaphore {
  _ScrapeSemaphore(this.maxConcurrent);

  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() task) async {
    if (_active >= maxConcurrent) {
      final gate = Completer<void>();
      _waiters.addLast(gate);
      await gate.future;
    }
    _active++;
    try {
      return await task();
    } finally {
      _active--;
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      }
    }
  }
}

/// Keyless Douban mobile Rexxar high-res landscape still scraper + optional
/// TMDB backdrop/ClearLogo enhancer, with in-memory LRU, in-flight deduplication,
/// bounded scrape concurrency, 30-day disk cache, and negative caching.
class MediaMetaService {
  MediaMetaService({
    required this.storage,
    HttpClient? httpClient,
    this.memoryCacheCapacity = 256,
    int maxConcurrentScrapes = 4,
  })  : _http = httpClient ?? HttpClient(),
        _scrapeSemaphore = _ScrapeSemaphore(maxConcurrentScrapes.clamp(1, 12));

  static const int _minBackdropWidth = 780;
  static const int _maxDoubanIdCache = 512;
  static const int _maxCommentsCache = 64;
  static const int _maxRecsCache = 64;

  static final RegExp _multiSpaceRe = RegExp(r'\s+');
  static final RegExp _firstDigitsRe = RegExp(r'(\d+)');
  static final RegExp _starClassRe = RegExp(r'allstar(\d)0');
  static final RegExp _commentsTotalRe =
      RegExp(r'(?:全部\s*(\d+)\s*条|看过\s*\((\d+)\))');
  static final RegExp _subjectIdRe = RegExp(r'subject/(\d+)');

  final StorageService storage;
  final HttpClient _http;
  final int memoryCacheCapacity;
  final _ScrapeSemaphore _scrapeSemaphore;

  final LinkedHashMap<String, MediaMeta> _memLru = LinkedHashMap();
  final Map<String, Future<MediaMeta?>> _inflight = {};
  final LinkedHashMap<String, _TimedCacheEntry<String>> _doubanIdCache =
      LinkedHashMap();
  final Map<String, Future<String?>> _doubanIdInflight = {};
  final LinkedHashMap<String, _TimedCacheEntry<DoubanCommentsPage>>
      _commentsCache = LinkedHashMap();
  final Map<String, Future<DoubanCommentsPage>> _commentsInflight = {};
  final LinkedHashMap<String, _TimedCacheEntry<SmartRecommendationsResult>>
      _recsCache = LinkedHashMap();
  final Map<String, Future<SmartRecommendationsResult>> _recsInflight = {};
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
    _doubanIdCache.clear();
    _commentsCache.clear();
    _recsCache.clear();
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

    await _scrapeSemaphore.run(() async {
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
    });

    final hitMeta = scraped;
    if (hitMeta == null) {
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

    final finalMeta = hitMeta.copyWith(
      cleanTitle: parsed.cleanTitle,
      cachedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _lruPut(parsed.cacheKey, finalMeta);
    await storage.writeMediaMeta(parsed.cacheKey, finalMeta);
    return finalMeta;
  }

  // ---------------------------------------------------------------------------
  // Keyless Douban Mobile Rexxar Pipeline (Kineo)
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

      // Fetch detail & landscape stills concurrently to cut Douban cold latency by ~40%.
      final detailFuture = () async {
        var d = await _fetchDoubanDetail(kind, doubanId, referer);
        if (d == null) {
          final alt = kind == 'movie' ? 'tv' : 'movie';
          d = await _fetchDoubanDetail(alt, doubanId, referer);
          if (d != null) {
            kind = alt;
          } else {
            detailErr = true;
          }
        }
        return d;
      }();
      final photoFuture = _fetchDoubanLandscapeStill(
        kind: kind,
        id: doubanId,
        referer: referer,
      );

      final detail = await detailFuture;
      final photoRes = await photoFuture;

      var rating = 0.0;
      var voteCount = 0;
      var runtimeMinutes = 0;
      var overview = '';
      var year = bestYear;
      var area = '';
      var director = '';
      var actor = '';
      var genres = <String>[];
      var posterUrl = bestPoster;

      if (detail != null) {
        final ratingObj = detail['rating'];
        if (ratingObj is Map) {
          if (ratingObj['value'] is num) {
            final v = (ratingObj['value'] as num).toDouble();
            if (v > 0.05) rating = v;
          }
          voteCount = _toInt(ratingObj['count']);
        }
        final intro = (detail['intro'] ?? '').toString();
        if (intro.trim().isNotEmpty) {
          overview = intro.replaceAll(_multiSpaceRe, ' ').trim();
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
        final rawCountries = detail['countries'];
        if (rawCountries is List) {
          area = rawCountries
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .take(3)
              .join(' / ');
        }
        final rawDurations = detail['durations'];
        if (rawDurations is List && rawDurations.isNotEmpty) {
          final m = _firstDigitsRe.firstMatch(rawDurations.first.toString());
          if (m != null) {
            runtimeMinutes = int.tryParse(m.group(1)!) ?? 0;
          }
        }
        director = _extractPeopleNames(detail['directors'], limit: 3);
        actor = _extractPeopleNames(detail['actors'], limit: 6);
        final detailPoster = _extractDoubanPoster(detail);
        if (detailPoster.isNotEmpty) posterUrl = detailPoster;
      }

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
          mediaType: kind,
          backdropUrl: backdropUrl,
          posterUrl: sanitizedPoster,
          rating: rating,
          voteCount: voteCount,
          runtimeMinutes: runtimeMinutes,
          year: year,
          area: area,
          director: director,
          actor: actor,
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
          'https://api.tmdb.org/3/$mediaType/$id?language=zh-CN&append_to_response=images,credits&include_image_language=zh,en,null$authSuffix';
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
      final voteCount = _toInt(detail['vote_count']);
      var runtimeMinutes = _toInt(detail['runtime']);
      if (runtimeMinutes <= 0 && detail['episode_run_time'] is List) {
        final ert = detail['episode_run_time'] as List;
        if (ert.isNotEmpty) runtimeMinutes = _toInt(ert.first);
      }
      final status = (detail['status'] ?? '').toString().trim();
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

      var area = '';
      if (detail['production_countries'] is List) {
        final names = <String>[];
        for (final c in detail['production_countries'] as List) {
          if (c is Map) {
            final n = (c['name'] ?? c['iso_3166_1'] ?? '').toString().trim();
            if (n.isNotEmpty) names.add(n);
          }
        }
        area = names.take(3).join(' / ');
      } else if (detail['origin_country'] is List) {
        area = (detail['origin_country'] as List)
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .take(3)
            .join(' / ');
      }

      var director = '';
      var actor = '';
      final credits = detail['credits'];
      if (credits is Map) {
        if (credits['crew'] is List) {
          final dirs = <String>[];
          for (final c in credits['crew'] as List) {
            if (c is Map &&
                (c['job'] ?? '').toString().toLowerCase() == 'director') {
              final n = (c['name'] ?? '').toString().trim();
              if (n.isNotEmpty && !dirs.contains(n)) dirs.add(n);
            }
          }
          director = dirs.take(3).join(' / ');
        }
        if (credits['cast'] is List) {
          actor = _extractPeopleNames(credits['cast'], limit: 6);
        }
      }
      if (director.isEmpty && detail['created_by'] is List) {
        director = _extractPeopleNames(detail['created_by'], limit: 3);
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
          tmdbId: id,
          mediaType: mediaType,
          backdropUrl: backdropUrl,
          posterUrl: posterUrl,
          rating: rating,
          voteCount: voteCount,
          runtimeMinutes: runtimeMinutes,
          year: year,
          area: area,
          director: director,
          actor: actor,
          status: status,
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

  static final RegExp _tinyDoubanHeightRe = RegExp(
    r'/h/(\d{1,3})(?:/|$)',
    caseSensitive: false,
  );

  static bool _isTinyDoubanThumb(String url) {
    final lower = url.toLowerCase();
    if (!lower.contains('imageview2')) return false;
    final m = _tinyDoubanHeightRe.firstMatch(lower);
    if (m == null) return false;
    final h = int.tryParse(m.group(1)!) ?? 999;
    return h > 0 && h <= 240;
  }

  String _extractDoubanPoster(Map<String, dynamic> obj) {
    final cover = obj['cover'];
    if (cover is Map) {
      final image = cover['image'];
      if (image is Map) {
        final large = image['large'];
        if (large is Map) {
          final url = (large['url'] ?? '').toString().trim();
          if (url.isNotEmpty) return url;
        }
        final normal = image['normal'];
        if (normal is Map) {
          final url = (normal['url'] ?? '').toString().trim();
          if (url.isNotEmpty) return url;
        }
      }
    }
    final pic = obj['pic'];
    if (pic is Map) {
      final large = (pic['large'] ?? '').toString().trim();
      if (large.isNotEmpty) return large;
      final normal = (pic['normal'] ?? '').toString().trim();
      if (normal.isNotEmpty) return normal;
    }
    final coverUrl = (obj['cover_url'] ?? '').toString().trim();
    if (coverUrl.isNotEmpty && !_isTinyDoubanThumb(coverUrl)) {
      return coverUrl;
    }
    if (cover is Map) {
      final url = (cover['url'] ?? '').toString().trim();
      if (url.isNotEmpty && !_isTinyDoubanThumb(url)) return url;
    }
    return coverUrl;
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

  // ---------------------------------------------------------------------------
  // Douban Short Comments & Multi-Source Smart Recommendations (moontv parity)
  // ---------------------------------------------------------------------------

  void _putTimedLru<V>(
    LinkedHashMap<String, _TimedCacheEntry<V>> map,
    String key,
    _TimedCacheEntry<V> entry,
    int maxCapacity,
  ) {
    map.remove(key);
    map[key] = entry;
    while (map.length > maxCapacity) {
      map.remove(map.keys.first);
    }
  }

  /// Resolves a Douban subject ID from a clean/raw title with in-memory LRU
  /// caching and in-flight request deduplication.
  Future<String?> resolveDoubanId(
    String rawTitle, {
    String rawYear = '',
  }) async {
    final parsed = TitleCleaner.parse(rawTitle, rawYear);
    if (parsed.cleanTitle.isEmpty) return null;

    final memMeta = _lruGet(parsed.cacheKey);
    if (memMeta != null &&
        !memMeta.isMiss &&
        memMeta.doubanId.trim().isNotEmpty) {
      return memMeta.doubanId.trim();
    }

    final cached = _doubanIdCache[parsed.cacheKey];
    if (cached != null && cached.isFresh) {
      return cached.value.isEmpty ? null : cached.value;
    }

    final existing = _doubanIdInflight[parsed.cacheKey];
    if (existing != null) return existing;

    final future = () async {
      final encodedQ = Uri.encodeQueryComponent(parsed.cleanTitle);
      var doubanId = '';

      try {
        final decoded = await _http.getJson(
          'https://m.douban.com/rexxar/api/v2/search/weixin?q=$encodedQ&start=0&count=3',
          headers: const {'Referer': 'https://m.douban.com/'},
          mobileUa: true,
          receiveTimeout: const Duration(seconds: 8),
        );
        if (decoded is Map && decoded['items'] is List) {
          final best = _pickBestDoubanRexxar(decoded['items'] as List, parsed);
          if (best != null) {
            doubanId = (best['id'] ?? '').toString().trim();
          }
        }
      } catch (_) {}

      if (doubanId.isEmpty) {
        try {
          final decoded = await _http.getJson(
            'https://movie.douban.com/j/subject_suggest?q=$encodedQ',
            headers: const {'Referer': 'https://movie.douban.com/'},
            mobileUa: true,
            receiveTimeout: const Duration(seconds: 8),
          );
          if (decoded is List && decoded.isNotEmpty) {
            final best = _pickBestDoubanSuggest(decoded, parsed);
            if (best != null) {
              doubanId = (best['id'] ?? '').toString().trim();
            }
          }
        } catch (_) {}
      }

      _putTimedLru(
        _doubanIdCache,
        parsed.cacheKey,
        _TimedCacheEntry(
          doubanId,
          DateTime.now().millisecondsSinceEpoch +
              Duration(minutes: doubanId.isEmpty ? 5 : 30).inMilliseconds,
        ),
        _maxDoubanIdCache,
      );
      return doubanId.isEmpty ? null : doubanId;
    }();

    _doubanIdInflight[parsed.cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_doubanIdInflight[parsed.cacheKey], future)) {
        _doubanIdInflight.remove(parsed.cacheKey);
      }
    }
  }

  /// Fetches paginated Douban short comments using mobile Rexxar `interests`
  /// JSON API first and falling back to desktop `comments` HTML when needed.
  Future<DoubanCommentsPage> fetchDoubanComments({
    String? doubanId,
    required String title,
    String rawYear = '',
    String mediaType = 'movie',
    int start = 0,
    int limit = 20,
    String sort = 'hot', // 'hot' | 'time'
  }) async {
    var cleanId = (doubanId ?? '').trim();
    if (cleanId.isEmpty) {
      cleanId = (await resolveDoubanId(title, rawYear: rawYear)) ?? '';
    }
    if (cleanId.isEmpty) {
      throw const FormatException('未自动匹配到豆瓣条目');
    }

    final safeLimit = limit.clamp(1, 50);
    final safeStart = start < 0 ? 0 : start;
    final orderBy = sort == 'time' ? 'time' : 'hot';
    final htmlSort = sort == 'time' ? 'time' : 'new_score';
    final cacheKey = 'cmt:$cleanId:$safeStart:$safeLimit:$orderBy';

    final cached = _commentsCache[cacheKey];
    if (cached != null && cached.isFresh) {
      return cached.value;
    }

    final inflight = _commentsInflight[cacheKey];
    if (inflight != null) return inflight;

    final future = () async {
      final kinds =
          mediaType == 'tv' ? const ['tv', 'movie'] : const ['movie', 'tv'];
      final referer = 'https://m.douban.com/movie/subject/$cleanId/';
      Object? lastError;

      for (final kind in kinds) {
        final apiUrl =
            'https://m.douban.com/rexxar/api/v2/$kind/$cleanId/interests'
            '?start=$safeStart&count=$safeLimit&order_by=$orderBy&status=done&for_mobile=1';
        try {
          final decoded = await _http.getJson(
            apiUrl,
            headers: {'Referer': referer},
            mobileUa: true,
            receiveTimeout: const Duration(seconds: 9),
          );
          final parsed = parseDoubanRexxarInterests(
            decoded,
            start: safeStart,
            limit: safeLimit,
            doubanId: cleanId,
            channel: 'rexxar:$kind',
          );
          if (parsed != null &&
              (parsed.comments.isNotEmpty || parsed.total > 0)) {
            _putTimedLru(
              _commentsCache,
              cacheKey,
              _TimedCacheEntry(
                parsed,
                DateTime.now().millisecondsSinceEpoch +
                    const Duration(minutes: 10).inMilliseconds,
              ),
              _maxCommentsCache,
            );
            return parsed;
          }
        } catch (e) {
          lastError = e;
        }
      }

      // Fallback: desktop comments HTML (never bypasses anti-bot/CAPTCHA walls)
      try {
        final htmlUrl =
            'https://movie.douban.com/subject/$cleanId/comments'
            '?start=$safeStart&limit=$safeLimit&status=P&sort=$htmlSort';
        final html = await _http.getText(
          htmlUrl,
          headers: {'Referer': 'https://movie.douban.com/subject/$cleanId/'},
          mobileUa: false,
          receiveTimeout: const Duration(seconds: 9),
        );
        final parsed = parseDoubanCommentsHtml(
          html,
          start: safeStart,
          limit: safeLimit,
          doubanId: cleanId,
          channel: 'html',
        );
        if (parsed.comments.isNotEmpty || parsed.total > 0) {
          _putTimedLru(
            _commentsCache,
            cacheKey,
            _TimedCacheEntry(
              parsed,
              DateTime.now().millisecondsSinceEpoch +
                  const Duration(minutes: 10).inMilliseconds,
            ),
            _maxCommentsCache,
          );
          return parsed;
        }
      } catch (e) {
        lastError ??= e;
      }

      if (lastError != null) {
        throw const FormatException('获取豆瓣短评失败（可能触发频控或网络超时）');
      }
      return DoubanCommentsPage(
        comments: const [],
        total: 0,
        start: safeStart,
        limit: safeLimit,
        hasMore: false,
        doubanId: cleanId,
      );
    }();

    _commentsInflight[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_commentsInflight[cacheKey], future)) {
        _commentsInflight.remove(cacheKey);
      }
    }
  }

  /// Fetches multi-source smart recommendations (`mixed` | `douban` | `tmdb`)
  /// with deduplication and 20-minute in-memory TTL caching.
  Future<SmartRecommendationsResult> fetchSmartRecommendations({
    required String title,
    String? doubanId,
    int? tmdbId,
    String mediaType = 'movie',
    String year = '',
    String mode = 'mixed',
  }) async {
    final effMode = switch (mode.trim().toLowerCase()) {
      'douban' => 'douban',
      'tmdb' => 'tmdb',
      _ => 'mixed',
    };
    final cleanTitle = TitleCleaner.cleanTitle(title);
    if (cleanTitle.isEmpty &&
        (doubanId == null || doubanId.trim().isEmpty) &&
        tmdbId == null) {
      return SmartRecommendationsResult(mode: effMode, items: const []);
    }

    final cacheKey =
        '$effMode|${doubanId ?? ''}|${tmdbId ?? ''}|$mediaType|$cleanTitle';
    final cached = _recsCache[cacheKey];
    if (cached != null && cached.isFresh) {
      return cached.value;
    }

    final existing = _recsInflight[cacheKey];
    if (existing != null) return existing;

    final future = () async {
      final resolvedSources = <String>[];
      final items = <SmartRecommendationItem>[];
      final seenTitles = <String>{};

      void pushUnique(SmartRecommendationItem item) {
        final key = TitleCleaner.normalizeKey(item.title);
        if (key.isEmpty || !seenTitles.add(key)) return;
        items.add(item);
      }

      final wantDouban = effMode == 'douban' || effMode == 'mixed';
      final wantTmdb = effMode == 'tmdb' || effMode == 'mixed';
      final tmdbToken = storage.isInitialized ? storage.tmdbToken.trim() : '';

      if (wantDouban) {
        var effDoubanId = (doubanId ?? '').trim();
        if (effDoubanId.isEmpty && cleanTitle.isNotEmpty) {
          effDoubanId =
              (await resolveDoubanId(cleanTitle, rawYear: year)) ?? '';
        }
        if (effDoubanId.isNotEmpty) {
          final drecs = await _fetchDoubanRecommendations(
            effDoubanId,
            mediaType: mediaType,
          );
          if (drecs.isNotEmpty) {
            resolvedSources.add('douban');
            for (final r in drecs) {
              pushUnique(r);
            }
          }
        }
      }

      if (wantTmdb && tmdbToken.isNotEmpty) {
        final pair = await _resolveTmdbPair(
          tmdbToken: tmdbToken,
          tmdbId: tmdbId,
          mediaType: mediaType,
          rawTitle: cleanTitle,
          year: year,
        );
        if (pair != null) {
          final trecs = await _fetchTmdbRecommendations(
            tmdbToken: tmdbToken,
            mediaType: pair.mediaType,
            tmdbId: pair.id,
          );
          if (trecs.isNotEmpty) {
            resolvedSources.add('tmdb');
            for (final r in trecs) {
              pushUnique(r);
            }
          }
        }
      }

      final result = SmartRecommendationsResult(
        mode: effMode,
        items: items.take(24).toList(),
        resolvedSources: resolvedSources,
      );
      if (result.items.isNotEmpty) {
        _putTimedLru(
          _recsCache,
          cacheKey,
          _TimedCacheEntry(
            result,
            DateTime.now().millisecondsSinceEpoch +
                const Duration(minutes: 20).inMilliseconds,
          ),
          _maxRecsCache,
        );
      }
      return result;
    }();

    _recsInflight[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_recsInflight[cacheKey], future)) {
        _recsInflight.remove(cacheKey);
      }
    }
  }

  Future<List<SmartRecommendationItem>> _fetchDoubanRecommendations(
    String doubanId, {
    String mediaType = 'movie',
  }) async {
    final kinds =
        mediaType == 'tv' ? const ['tv', 'movie'] : const ['movie', 'tv'];
    final referer = 'https://m.douban.com/movie/subject/$doubanId/';
    for (final kind in kinds) {
      try {
        final decoded = await _http.getJson(
          'https://m.douban.com/rexxar/api/v2/$kind/$doubanId/recommendations',
          headers: {'Referer': referer},
          mobileUa: true,
          receiveTimeout: const Duration(seconds: 8),
        );
        final items = parseDoubanRexxarRecommendations(
          decoded,
          defaultMediaType: kind,
        );
        if (items.isNotEmpty) return items;
      } catch (_) {}
    }

    // HTML fallback
    try {
      final html = await _http.getText(
        'https://movie.douban.com/subject/$doubanId/',
        headers: {'Referer': 'https://movie.douban.com/'},
        mobileUa: false,
        receiveTimeout: const Duration(seconds: 8),
      );
      return parseDoubanRecommendationsHtml(html);
    } catch (_) {
      return const [];
    }
  }

  Future<({String mediaType, int id})?> _resolveTmdbPair({
    required String tmdbToken,
    int? tmdbId,
    required String mediaType,
    required String rawTitle,
    required String year,
  }) async {
    if (tmdbId != null && tmdbId > 0) {
      final mt = mediaType == 'tv' ? 'tv' : 'movie';
      return (mediaType: mt, id: tmdbId);
    }
    if (rawTitle.isEmpty) return null;
    try {
      final parsed = TitleCleaner.parse(rawTitle, year);
      final isBearer = tmdbToken.length > 40 || tmdbToken.contains('.');
      final authSuffix =
          isBearer ? '' : '&api_key=${Uri.encodeQueryComponent(tmdbToken)}';
      final headers = <String, String>{
        if (isBearer) 'Authorization': 'Bearer $tmdbToken',
      };
      final q = Uri.encodeQueryComponent(parsed.cleanTitle);
      final searchData = await _http.getJson(
        'https://api.tmdb.org/3/search/multi?language=zh-CN&include_adult=false&query=$q$authSuffix',
        headers: headers,
        receiveTimeout: const Duration(seconds: 8),
      );
      if (searchData is! Map || searchData['results'] is! List) return null;
      final best = _pickBestTmdb(searchData['results'] as List, parsed);
      if (best == null) return null;
      final mt = (best['media_type'] ?? '').toString();
      final id = _toInt(best['id']);
      if ((mt != 'movie' && mt != 'tv') || id <= 0) return null;
      return (mediaType: mt, id: id);
    } catch (_) {
      return null;
    }
  }

  Future<List<SmartRecommendationItem>> _fetchTmdbRecommendations({
    required String tmdbToken,
    required String mediaType,
    required int tmdbId,
  }) async {
    try {
      final isBearer = tmdbToken.length > 40 || tmdbToken.contains('.');
      final authSuffix =
          isBearer ? '' : '&api_key=${Uri.encodeQueryComponent(tmdbToken)}';
      final headers = <String, String>{
        if (isBearer) 'Authorization': 'Bearer $tmdbToken',
      };
      final decoded = await _http.getJson(
        'https://api.tmdb.org/3/$mediaType/$tmdbId/recommendations?language=zh-CN&page=1$authSuffix',
        headers: headers,
        receiveTimeout: const Duration(seconds: 8),
      );
      return parseTmdbRecommendations(decoded, defaultMediaType: mediaType);
    } catch (_) {
      return const [];
    }
  }

  /// Pure parser for Douban Rexxar `/interests` JSON response.
  static DoubanCommentsPage? parseDoubanRexxarInterests(
    dynamic data, {
    required int start,
    required int limit,
    String doubanId = '',
    String channel = 'rexxar',
  }) {
    if (data is! Map) return null;
    final raw = data['interests'];
    if (raw is! List) return null;
    final total = _toInt(data['total']);
    final comments = <DoubanComment>[];

    for (final it in raw) {
      if (it is! Map) continue;
      final content = (it['comment'] ?? '').toString().trim();
      if (content.isEmpty) continue;
      final id = (it['id'] ?? '').toString().trim();
      final user = it['user'];
      var userName = '豆瓣用户';
      var userAvatar = '';
      if (user is Map) {
        final name = (user['name'] ?? '').toString().trim();
        if (name.isNotEmpty) userName = name;
        userAvatar = _normalizeHttpsUrl((user['avatar'] ?? '').toString());
      }
      int? rating;
      final ratingObj = it['rating'];
      if (ratingObj is Map && ratingObj['value'] is num) {
        final v = (ratingObj['value'] as num).round().clamp(1, 5);
        rating = v;
      }
      final time = (it['create_time'] ?? '').toString().trim();
      final votes = _toInt(it['vote_count']);
      comments.add(
        DoubanComment(
          id: id.isNotEmpty ? id : 'cmt_${comments.length}_$start',
          userName: userName,
          userAvatar: userAvatar,
          rating: rating,
          content: content,
          time: time,
          votes: votes,
        ),
      );
    }

    final hasMore =
        total > 0 ? (start + comments.length < total) : comments.length >= limit;
    return DoubanCommentsPage(
      comments: comments,
      total: total,
      start: start,
      limit: limit,
      hasMore: hasMore,
      channel: channel,
      doubanId: doubanId,
    );
  }

  /// Pure parser for Douban desktop `/subject/{id}/comments` HTML fallback.
  static DoubanCommentsPage parseDoubanCommentsHtml(
    String html, {
    required int start,
    required int limit,
    String doubanId = '',
    String channel = 'html',
  }) {
    final doc = html_parser.parse(html);
    final items = doc.querySelectorAll('.comment-item');
    final comments = <DoubanComment>[];

    for (final item in items) {
      final content = (item.querySelector('.short')?.text ?? '').trim();
      if (content.isEmpty) continue;
      final id = (item.attributes['data-cid'] ?? '').trim();
      final userName =
          (item.querySelector('.avatar a')?.attributes['title'] ??
                  item.querySelector('.comment-info a')?.text ??
                  '豆瓣用户')
              .trim();
      final userAvatar = _normalizeHttpsUrl(
        item.querySelector('.avatar img')?.attributes['src'] ?? '',
      );
      int? rating;
      final ratingClass =
          item.querySelector('.rating')?.attributes['class'] ?? '';
      final starMatch = _starClassRe.firstMatch(ratingClass);
      if (starMatch != null) {
        rating = int.tryParse(starMatch.group(1)!)?.clamp(1, 5);
      }
      final time =
          (item.querySelector('.comment-info .comment-time')?.text ?? '')
              .trim();
      final votesText =
          (item.querySelector('.votes.vote-count, .votes')?.text ?? '').trim();
      final votes = int.tryParse(votesText) ?? 0;

      comments.add(
        DoubanComment(
          id: id.isNotEmpty ? id : 'html_${comments.length}_$start',
          userName: userName.isNotEmpty ? userName : '豆瓣用户',
          userAvatar: userAvatar,
          rating: rating,
          content: content,
          time: time,
          votes: votes,
        ),
      );
    }

    var total = 0;
    final totalMatch = _commentsTotalRe.firstMatch(html);
    if (totalMatch != null) {
      total =
          int.tryParse(totalMatch.group(1) ?? totalMatch.group(2) ?? '') ?? 0;
    }

    final hasMore =
        total > 0 ? (start + comments.length < total) : comments.length >= limit;
    return DoubanCommentsPage(
      comments: comments,
      total: total,
      start: start,
      limit: limit,
      hasMore: hasMore,
      channel: channel,
      doubanId: doubanId,
    );
  }

  /// Pure parser for Douban Rexxar `/recommendations` JSON payload.
  static List<SmartRecommendationItem> parseDoubanRexxarRecommendations(
    dynamic data, {
    String defaultMediaType = 'movie',
  }) {
    final List<dynamic>? list = data is List
        ? data
        : (data is Map && data['items'] is List
            ? data['items'] as List<dynamic>
            : null);
    if (list == null || list.isEmpty) return const [];

    final out = <SmartRecommendationItem>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final id = (raw['id'] ?? '').toString().trim();
      final title = (raw['title'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty) continue;
      var poster = '';
      if (raw['pic'] is Map) {
        final pic = raw['pic'] as Map;
        poster = (pic['large'] ?? pic['normal'] ?? '').toString().trim();
      }
      if (poster.isEmpty) {
        poster = (raw['cover_url'] ?? '').toString().trim();
      }
      poster = PosterUrlSanitizer.sanitize(_normalizeHttpsUrl(poster));

      var rating = 0.0;
      if (raw['rating'] is Map && (raw['rating'] as Map)['value'] is num) {
        rating = ((raw['rating'] as Map)['value'] as num).toDouble();
      }
      final year = (raw['year'] ?? '').toString().trim();
      final rawType = (raw['type'] ?? '').toString().trim();
      final mt =
          (rawType == 'movie' || rawType == 'tv') ? rawType : defaultMediaType;

      out.add(
        SmartRecommendationItem(
          title: title,
          posterUrl: poster,
          rating: rating > 0.05 ? rating : 0.0,
          year: year,
          mediaType: mt,
          source: 'douban',
          doubanId: id,
        ),
      );
    }
    return out;
  }

  /// Pure parser for Douban desktop `.recommendations-bd dl` HTML fallback.
  static List<SmartRecommendationItem> parseDoubanRecommendationsHtml(
    String html,
  ) {
    final doc = html_parser.parse(html);
    final dls = doc.querySelectorAll('.recommendations-bd dl');
    final out = <SmartRecommendationItem>[];

    for (final dl in dls) {
      final link = dl.querySelector('dt a');
      if (link == null) continue;
      final href = link.attributes['href'] ?? '';
      final idMatch = _subjectIdRe.firstMatch(href);
      if (idMatch == null) continue;
      final id = idMatch.group(1)!;
      final title = (dl.querySelector('dd a')?.text ?? '').trim();
      if (title.isEmpty) continue;
      final poster = PosterUrlSanitizer.sanitize(
        _normalizeHttpsUrl(link.querySelector('img')?.attributes['src'] ?? ''),
      );
      final rateText = (dl.querySelector('dd .subject-rate')?.text ?? '').trim();
      final rating = double.tryParse(rateText) ?? 0.0;

      out.add(
        SmartRecommendationItem(
          title: title,
          posterUrl: poster,
          rating: rating > 0.05 ? rating : 0.0,
          mediaType: 'movie',
          source: 'douban',
          doubanId: id,
        ),
      );
    }
    return out;
  }

  /// Pure parser for TMDB `/{movie|tv}/{id}/recommendations` JSON response.
  static List<SmartRecommendationItem> parseTmdbRecommendations(
    dynamic data, {
    String defaultMediaType = 'movie',
  }) {
    if (data is! Map || data['results'] is! List) return const [];
    final out = <SmartRecommendationItem>[];
    for (final raw in data['results'] as List) {
      if (raw is! Map) continue;
      final id = _toInt(raw['id']);
      if (id <= 0) continue;
      final rawType = (raw['media_type'] ?? '').toString().trim();
      final mt =
          (rawType == 'movie' || rawType == 'tv') ? rawType : defaultMediaType;
      final title = (raw['title'] ?? raw['name'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      final posterPath = (raw['poster_path'] ?? '').toString().trim();
      final poster =
          posterPath.isNotEmpty ? 'https://image.tmdb.org/t/p/w342$posterPath' : '';
      final rating = raw['vote_average'] is num
          ? (raw['vote_average'] as num).toDouble()
          : 0.0;
      final dateStr =
          (raw['release_date'] ?? raw['first_air_date'] ?? '').toString();
      final year = dateStr.length >= 4 ? dateStr.substring(0, 4) : '';

      out.add(
        SmartRecommendationItem(
          title: title,
          posterUrl: poster,
          rating: rating > 0.05 ? rating : 0.0,
          year: year,
          mediaType: mt,
          source: 'tmdb',
          tmdbId: id,
        ),
      );
    }
    return out;
  }

  static String _extractPeopleNames(dynamic rawList, {int limit = 5}) {
    if (rawList is! List) return '';
    final names = <String>[];
    for (final item in rawList) {
      String name = '';
      if (item is Map) {
        name = (item['name'] ?? '').toString().trim();
      } else {
        name = item.toString().trim();
      }
      if (name.isNotEmpty && !names.contains(name)) {
        names.add(name);
        if (names.length >= limit) break;
      }
    }
    return names.join(' / ');
  }

  static String _normalizeHttpsUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    if (trimmed.startsWith('http://')) {
      return 'https://${trimmed.substring(7)}';
    }
    return trimmed;
  }

  static int _toInt(dynamic value) {
    if (value is num) return value.toInt();
    return int.tryParse((value ?? '').toString()) ?? 0;
  }
}
