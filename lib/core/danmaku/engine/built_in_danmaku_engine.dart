import 'dart:collection';

import '../danmaku_matcher.dart';
import '../danmaku_models.dart';
import 'danmaku_source_base.dart';
import 'sources/aggregator_sources.dart';
import 'sources/anime_sources.dart';
import 'sources/bilibili_source.dart';
import 'sources/domestic_other_sources.dart';
import 'sources/hanjutv_source.dart';
import 'sources/iqiyi_source.dart';
import 'sources/mango_source.dart';
import 'sources/renren_source.dart';
import 'sources/specialty_sources.dart';
import 'sources/tencent_source.dart';
import 'sources/youku_source.dart';

class _CachedSearchBatch {
  const _CachedSearchBatch({
    required this.animes,
    required this.expiresAtMs,
  });

  final List<DanmakuAnime> animes;
  final int expiresAtMs;
}

/// Pure-Dart native Danmaku aggregation & scraping engine integrating all
/// platforms from `danmu_api` directly inside Kineo with zero external server
/// dependency.
///
/// Includes bounded concurrent source fan-out, in-flight request coalescing,
/// short-TTL search deduplication (eliminating triple-search fan-out during
/// multi-stage auto-match), cancellation propagation, and strictly bounded LRU
/// memory caches.
class BuiltInDanmakuEngine {
  BuiltInDanmakuEngine({
    Map<String, BuiltInDanmakuSource>? customSources,
    BuiltInDanmakuSource? thirdPartyFallback,
  }) : _fallbackSource = thirdPartyFallback ?? OtherFallbackDanmakuSource() {
    if (customSources != null) {
      _sources.addAll(customSources);
    } else {
      _registerDefaultSources();
    }
  }

  static const int _maxCachedAnimes = 128;
  static const int _maxCachedEpisodes = 5000;
  static const int _maxCachedSearches = 32;
  static const int _searchCacheTtlMs = 5 * 60 * 1000;
  static const int _maxConcurrentSources = 6;
  static const Duration _perSourceSearchTimeout = Duration(seconds: 18);

  static final RegExp _yearRe = RegExp(r'\b((?:19|20)\d{2})\b');
  static final RegExp _seRe = RegExp(
    r'S(\d{1,2})\s*[.\-_ ]?\s*E(?:P)?(\d{1,4})',
    caseSensitive: false,
  );
  static final RegExp _cnEpRe = RegExp(r'第\s*(\d{1,4})\s*[集话話期]');
  static final RegExp _epOnlyRe = RegExp(
    r'(?:^|[\s._\-])E[P]?\s*(\d{1,4})(?:\b|$)',
    caseSensitive: false,
  );
  static final RegExp _wsRe = RegExp(r'\s+');

  final Map<String, BuiltInDanmakuSource> _sources = {};
  final BuiltInDanmakuSource _fallbackSource;

  final LinkedHashMap<int, BuiltInAnimeEntry> _animeCache = LinkedHashMap();
  final LinkedHashMap<int, BuiltInEpisodeLink> _episodeCache = LinkedHashMap();
  final LinkedHashMap<String, _CachedSearchBatch> _searchCache =
      LinkedHashMap();

  final Map<String, Future<List<DanmakuAnime>>> _inFlightSearches = {};
  final Map<String, Future<List<DanmakuComment>>> _inFlightUrlFetches = {};

  void _registerDefaultSources() {
    final tencent = TencentDanmakuSource();
    final iqiyi = IqiyiDanmakuSource();
    final youku = YoukuDanmakuSource();
    final mango = MangoDanmakuSource();
    final bilibili = BilibiliDanmakuSource();
    final migu = MiguDanmakuSource();
    final douban = DoubanDanmakuSource(
      tencent: tencent,
      iqiyi: iqiyi,
      youku: youku,
      bilibili: bilibili,
      migu: migu,
    );
    final tmdb = TmdbDanmakuSource(douban: douban);
    final dandan = DandanDanmakuSource(
      relatedUrlFetcher: (url, ctx) => fetchCommentsByUrl(url, ctx),
    );
    final all = <BuiltInDanmakuSource>[
      // Aggregators
      douban,
      Kan360DanmakuSource(),
      tmdb,
      VodDanmakuSource(),
      // Domestic Official
      tencent,
      iqiyi,
      youku,
      mango,
      bilibili,
      migu,
      SohuDanmakuSource(),
      LeshiDanmakuSource(),
      XiguaDanmakuSource(),
      HongguoDanmakuSource(),
      // Overseas / Drama
      RenrenDanmakuSource(),
      HanjutvDanmakuSource(),
      MaiduiduiDanmakuSource(),
      AiyifanDanmakuSource(),
      // Anime
      dandan,
      BahamutDanmakuSource(),
      AnimekoDanmakuSource(),
      LanercDanmakuSource(),
      FiveDmDanmakuSource(),
    ];
    for (final s in all) {
      _sources[s.key] = s;
    }
  }

  /// All registered searchable source keys.
  Set<String> get registeredSourceKeys => Set.unmodifiable(_sources.keys);

  /// Clears the in-memory anime, episode link, and search result tables
  /// (e.g. after sourceOrder or cookie updates).
  void clearCache() {
    _animeCache.clear();
    _episodeCache.clear();
    _searchCache.clear();
  }

  BuiltInAnimeEntry? getCachedAnime(int animeId) => _animeCache[animeId];

  BuiltInEpisodeLink? getCachedEpisode(int episodeId) =>
      _episodeCache[episodeId];

  void _storeAnimeEntry(BuiltInAnimeEntry entry) {
    final id = entry.anime.animeId;
    _animeCache.remove(id);
    _animeCache[id] = entry;
    while (_animeCache.length > _maxCachedAnimes) {
      _animeCache.remove(_animeCache.keys.first);
    }
    for (var i = 0; i < entry.episodes.length; i++) {
      _storeEpisodeLink(entry.episodes[i]);
    }
  }

  void _storeEpisodeLink(BuiltInEpisodeLink link) {
    _episodeCache.remove(link.episodeId);
    _episodeCache[link.episodeId] = link;
    while (_episodeCache.length > _maxCachedEpisodes) {
      _episodeCache.remove(_episodeCache.keys.first);
    }
  }

  void _storeSearchBatch(String cacheKey, List<DanmakuAnime> animes) {
    _searchCache.remove(cacheKey);
    _searchCache[cacheKey] = _CachedSearchBatch(
      animes: animes,
      expiresAtMs: DateTime.now().millisecondsSinceEpoch + _searchCacheTtlMs,
    );
    while (_searchCache.length > _maxCachedSearches) {
      _searchCache.remove(_searchCache.keys.first);
    }
  }

  /// Resolves a platform hint or episode URL/ID into one of the registered
  /// source keys (`tencent`, `iqiyi`, `youku`, `imgo`, `bilibili`, `renren`, …).
  static String? resolveSourceKeyForUrl(
    String urlOrId, {
    String? platformHint,
  }) {
    final raw = urlOrId.trim();
    final lower = raw.toLowerCase();

    // 1. Native source-prefixed IDs
    if (lower.startsWith('renren:')) return 'renren';
    if (lower.startsWith('hanjutv:') ||
        lower.startsWith('hxq:') ||
        lower.startsWith('tv:') ||
        lower.startsWith('merge:')) {
      return 'hanjutv';
    }
    if (lower.startsWith('bahamut:')) return 'bahamut';
    if (lower.startsWith('dandan:')) return 'dandan';
    if (lower.startsWith('animeko:')) return 'animeko';
    if (lower.startsWith('lanerc:')) return 'lanerc';
    if (lower.startsWith('5dm:')) return '5dm';
    if (lower.startsWith('hongguo:')) return 'hongguo';

    // 2. Domain-based URL matching
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final host = Uri.tryParse(raw)?.host.toLowerCase() ?? '';
      if (host.contains('qq.com')) return 'tencent';
      if (host.contains('iqiyi.com') ||
          host == 'iq.com' ||
          host.endsWith('.iq.com')) {
        return 'iqiyi';
      }
      if (host.contains('youku.com')) return 'youku';
      if (host.contains('mgtv.com')) return 'imgo';
      if (host.contains('bilibili.com') || host.contains('b23.tv')) {
        return 'bilibili';
      }
      if (host.contains('miguvideo.com')) return 'migu';
      if (host.contains('sohu.com')) return 'sohu';
      if (host.contains('le.com') || host.contains('letv.com')) return 'leshi';
      if (host.contains('ixigua.com') || host.contains('douyin.com')) {
        return 'xigua';
      }
      if (host.contains('mddcloud.com.cn')) return 'maiduidui';
      if (host.contains('yfsp.tv')) return 'aiyifan';
      if (host.contains('5dm.dev')) return '5dm';
      if (host.contains('hongguoduanju.com')) return 'hongguo';
      if (host.contains('gamer.com.tw')) return 'bahamut';
    }

    // 3. Explicit platform hint mapping
    final hint = (platformHint ?? '').trim().toLowerCase();
    if (hint.isEmpty) return null;
    return switch (hint) {
      'qq' || 'tencent' => 'tencent',
      'qiyi' || 'iqiyi' => 'iqiyi',
      'youku' => 'youku',
      'imgo' || 'mgtv' || 'mango' => 'imgo',
      'bilibili' || 'bilibili1' => 'bilibili',
      'migu' => 'migu',
      'sohu' => 'sohu',
      'leshi' || 'letv' => 'leshi',
      'xigua' => 'xigua',
      'hongguo' => 'hongguo',
      'renren' => 'renren',
      'hanjutv' => 'hanjutv',
      'maiduidui' => 'maiduidui',
      'aiyifan' => 'aiyifan',
      'dandan' => 'dandan',
      'bahamut' => 'bahamut',
      'animeko' => 'animeko',
      'lanerc' => 'lanerc',
      '5dm' => '5dm',
      _ => null,
    };
  }

  /// Searches across enabled built-in sources (ordered by `ctx.settings.sourceOrder`)
  /// with bounded concurrency, in-flight request coalescing, and short-TTL result
  /// caching, returning the merged [DanmakuAnime] list in exact source priority order.
  Future<List<DanmakuAnime>> searchAnime(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async {
    final cleanKw = DanmakuSourceHelpers.sanitizeKeyword(keyword);
    if (cleanKw.isEmpty || ctx.cancelled) return const [];

    final order = ctx.settings.sourceOrder.isNotEmpty
        ? ctx.settings.sourceOrder
        : defaultDanmakuSourceOrder;

    final activeSources = <BuiltInDanmakuSource>[];
    final seenKeys = <String>{};
    for (var i = 0; i < order.length; i++) {
      final key = order[i];
      final src = _sources[key];
      if (src != null && seenKeys.add(key)) {
        activeSources.add(src);
      }
    }
    if (activeSources.isEmpty) return const [];

    final cacheKey =
        '${cleanKw.toLowerCase()}|${targetSeason ?? ''}|${activeSources.map((s) => s.key).join(',')}|'
        '${ctx.settings.bilibiliCookie.hashCode}:${ctx.settings.doubanCookie.hashCode}:'
        '${ctx.settings.dandanplayAccount}|${ctx.tmdbToken.isNotEmpty}|${ctx.vodSites.length}';

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cachedBatch = _searchCache.remove(cacheKey);
    if (cachedBatch != null) {
      if (nowMs < cachedBatch.expiresAtMs &&
          cachedBatch.animes.every((a) => _animeCache.containsKey(a.animeId))) {
        _searchCache[cacheKey] = cachedBatch;
        return cachedBatch.animes;
      }
    }

    // Coalesce identical concurrent searches when neither is attached to a
    // private cancellation scope.
    final canShareInFlight =
        ctx.cancelToken == null && ctx.isCancelled == null;
    if (canShareInFlight) {
      final inflight = _inFlightSearches[cacheKey];
      if (inflight != null) return inflight;
    }

    Future<List<DanmakuAnime>> executeSearch() async {
      final perSourceResults = List<List<BuiltInAnimeEntry>>.filled(
        activeSources.length,
        const <BuiltInAnimeEntry>[],
      );

      var nextIdx = 0;
      final workerCount = activeSources.length < _maxConcurrentSources
          ? activeSources.length
          : _maxConcurrentSources;

      Future<void> runWorker() async {
        while (!ctx.cancelled) {
          final idx = nextIdx++;
          if (idx >= activeSources.length) break;
          final src = activeSources[idx];
          try {
            perSourceResults[idx] = await src
                .searchAnimes(cleanKw, ctx, targetSeason: targetSeason)
                .timeout(_perSourceSearchTimeout);
          } catch (_) {
            perSourceResults[idx] = const <BuiltInAnimeEntry>[];
          }
        }
      }

      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => runWorker()),
      );

      if (ctx.cancelled) return const [];

      final merged = <DanmakuAnime>[];
      final seenAnimeIds = <int>{};
      for (var i = 0; i < perSourceResults.length; i++) {
        final batch = perSourceResults[i];
        for (var j = 0; j < batch.length; j++) {
          final entry = batch[j];
          if (entry.anime.animeId == 0 || entry.episodes.isEmpty) continue;
          if (seenAnimeIds.add(entry.anime.animeId)) {
            _storeAnimeEntry(entry);
            merged.add(entry.anime);
          }
        }
      }

      final result = List<DanmakuAnime>.unmodifiable(merged);
      if (result.isNotEmpty) {
        _storeSearchBatch(cacheKey, result);
      }
      return result;
    }

    if (!canShareInFlight) {
      return executeSearch();
    }

    final future = executeSearch();
    _inFlightSearches[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSearches[cacheKey], future)) {
        _inFlightSearches.remove(cacheKey);
      }
    }
  }

  /// Returns the cached episode list for [animeId], or attempts to re-fetch from
  /// [fallbackSource] + [fallbackBangumiId] if restoring a remembered anime
  /// across app restarts.
  Future<({String animeTitle, List<DanmakuEpisode> episodes})> getEpisodes(
    int animeId,
    BuiltInDanmakuContext ctx, {
    String? fallbackSource,
    String? fallbackBangumiId,
    String? fallbackAnimeTitle,
  }) async {
    final cached = _animeCache[animeId];
    if (cached != null) {
      for (var i = 0; i < cached.episodes.length; i++) {
        _storeEpisodeLink(cached.episodes[i]);
      }
      return (
        animeTitle: cached.anime.animeTitle,
        episodes: cached.episodes.map((e) => e.toDanmakuEpisode()).toList(),
      );
    }

    if (ctx.cancelled) {
      return (animeTitle: '', episodes: const <DanmakuEpisode>[]);
    }

    // Re-fetch from originating source when restored from persisted danmaku_memory
    final srcKey = (fallbackSource ?? '').trim();
    final bid = (fallbackBangumiId ?? '').trim();
    final src = _sources[srcKey];
    if (src != null && bid.isNotEmpty) {
      try {
        final links = await src
            .fetchEpisodesByBangumiId(bid, ctx)
            .timeout(_perSourceSearchTimeout);
        if (links.isNotEmpty) {
          final title = fallbackAnimeTitle ?? '';
          final entry = BuiltInAnimeEntry(
            anime: DanmakuAnime(
              animeId: animeId,
              animeTitle: title,
              episodeCount: links.length,
              source: srcKey,
              bangumiId: bid,
            ),
            episodes: links,
          );
          _storeAnimeEntry(entry);
          return (
            animeTitle: title,
            episodes: links.map((e) => e.toDanmakuEpisode()).toList(),
          );
        }
      } catch (_) {}
    }

    return (animeTitle: '', episodes: const <DanmakuEpisode>[]);
  }

  /// Fetches normalized danmaku comments for a cached [episodeId].
  Future<List<DanmakuComment>> fetchComments(
    int episodeId,
    BuiltInDanmakuContext ctx,
  ) async {
    final link = _episodeCache[episodeId];
    if (link == null) return const [];
    return fetchCommentsByUrl(link.url, ctx, platformHint: link.platform);
  }

  /// Directly scrapes danmaku comments for any official watch URL or source-native
  /// episode ID, with in-flight deduplication and optional third-party URL fallback.
  Future<List<DanmakuComment>> fetchCommentsByUrl(
    String urlOrId,
    BuiltInDanmakuContext ctx, {
    String? platformHint,
  }) async {
    final raw = urlOrId.trim();
    if (raw.isEmpty || ctx.cancelled) return const [];

    final canShareInFlight =
        ctx.cancelToken == null && ctx.isCancelled == null;
    final inflightKey =
        '$raw|${platformHint ?? ''}|${ctx.settings.enableThirdPartyFallback}';
    if (canShareInFlight) {
      final existing = _inFlightUrlFetches[inflightKey];
      if (existing != null) return existing;
    }

    Future<List<DanmakuComment>> doFetch() async {
      final sourceKey = resolveSourceKeyForUrl(raw, platformHint: platformHint);
      List<DanmakuComment> comments = const [];
      if (sourceKey != null) {
        final src = _sources[sourceKey];
        if (src != null) {
          try {
            comments = await src.fetchEpisodeDanmu(raw, ctx);
          } catch (_) {
            comments = const [];
          }
        }
      }

      if (comments.isEmpty &&
          !ctx.cancelled &&
          ctx.settings.enableThirdPartyFallback &&
          (raw.startsWith('http://') || raw.startsWith('https://'))) {
        try {
          comments = await _fallbackSource.fetchEpisodeDanmu(raw, ctx);
        } catch (_) {}
      }
      return comments;
    }

    if (!canShareInFlight) {
      return doFetch();
    }

    final future = doFetch();
    _inFlightUrlFetches[inflightKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightUrlFetches[inflightKey], future)) {
        _inFlightUrlFetches.remove(inflightKey);
      }
    }
  }

  /// Local native equivalent of DanDanPlay `/api/v2/match`: parses title,
  /// season, episode, and year from [fileName], runs [searchAnime], and picks
  /// the best matching anime + episode.
  Future<List<DanmakuMatchItem>> matchByFileName(
    String fileName,
    BuiltInDanmakuContext ctx,
  ) async {
    final trimmed = fileName.trim();
    if (trimmed.isEmpty || ctx.cancelled) return const [];

    final parsed = _parseFileName(trimmed);
    if (parsed.title.isEmpty) return const [];

    final animes = await searchAnime(
      parsed.title,
      ctx,
      targetSeason: parsed.season,
    );
    if (animes.isEmpty || ctx.cancelled) return const [];

    final bestAnime = DanmakuMatcher.pickBestDanmakuAnime(
      animes,
      parsed.title,
      year: parsed.year,
      totalFiles: parsed.episode != null ? 2 : 1,
    );
    if (bestAnime == null) return const [];

    final epResp = await getEpisodes(bestAnime.animeId, ctx);
    final bestEp = DanmakuMatcher.pickBestDanmakuEpisode(
      epResp.episodes,
      episodeIndex: (parsed.episode ?? 1) - 1,
      episodeNumber: parsed.episode,
      totalFiles: parsed.episode != null ? 2 : 1,
    );
    if (bestEp == null) return const [];

    return [
      DanmakuMatchItem(
        episodeId: bestEp.episodeId,
        animeId: bestAnime.animeId,
        animeTitle: bestAnime.animeTitle,
        episodeTitle: bestEp.episodeTitle,
        type: bestAnime.type,
        typeDescription: bestAnime.typeDescription,
      ),
    ];
  }

  static ({String title, int? season, int? episode, String year})
      _parseFileName(
    String fileName,
  ) {
    var working = fileName.trim();
    final yearMatch = _yearRe.firstMatch(working);
    final year = yearMatch?.group(1) ?? '';

    int? season;
    int? episode;

    final seMatch = _seRe.firstMatch(working);
    if (seMatch != null) {
      season = int.tryParse(seMatch.group(1)!);
      episode = int.tryParse(seMatch.group(2)!);
      working = working.replaceFirst(seMatch.group(0)!, ' ');
    } else {
      final cnEp = _cnEpRe.firstMatch(working);
      if (cnEp != null) {
        episode = int.tryParse(cnEp.group(1)!);
        working = working.replaceFirst(cnEp.group(0)!, ' ');
      } else {
        final epOnly = _epOnlyRe.firstMatch(working);
        if (epOnly != null) {
          episode = int.tryParse(epOnly.group(1)!);
          working = working.replaceFirst(epOnly.group(0)!, ' ');
        }
      }
      season ??= DanmakuSourceHelpers.extractExplicitSeason(working);
    }

    final cleanTitle = DanmakuMatcher.cleanMediaTitle(working)
        .replaceAll(_yearRe, ' ')
        .replaceAll(_wsRe, ' ')
        .trim();

    return (
      title: cleanTitle,
      season: season,
      episode: episode,
      year: year,
    );
  }
}
