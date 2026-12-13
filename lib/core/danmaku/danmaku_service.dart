import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import '../utils/traditional_simplified.dart';
import 'danmaku_matcher.dart';
import 'danmaku_models.dart';
import 'engine/built_in_danmaku_engine.dart';
import 'engine/danmaku_source_base.dart';

class _CompiledFilterRule {
  const _CompiledFilterRule({
    this.substringLower,
    this.regex,
  });

  final String? substringLower;
  final RegExp? regex;

  @pragma('vm:prefer-inline')
  bool matches(String text, String lower) {
    if (substringLower != null) return lower.contains(substringLower!);
    if (regex != null) return regex!.hasMatch(text);
    return false;
  }
}

class _ParsedComment {
  const _ParsedComment({
    required this.time,
    required this.mode,
    required this.colorRgb,
    required this.text,
  });

  final double time;
  final int mode;
  final int colorRgb;
  final String text;
}

typedef _UnifiedProcessResult = ({
  int totalCount,
  int filteredCount,
  int renderedCount,
  List<DanmakuRenderItem> renderItems,
  DanmakuHeatmapData heatmap,
});

/// Complete built-in Danmaku service (native Pure-Dart engine ported from
/// `danmu_api` + `moontv-desktop` rendering/caching pipeline):
/// - All 23 built-in searchable sources + third-party URL fallback (`other`)
/// - Dual XML/JSON comment parser + local XML file/text import
/// - Filter rules (substring + RegExp) + Traditional-to-Simplified conversion
/// - Uniform stride sampling + 3-tap smoothed density heatmap
/// - 2-tier caching (3-episode in-memory LRU + 24h disk cache) + in-flight coalescing
/// - 3-stage auto-match pipeline with per-media selection memory & CancelToken abort
/// - Background Isolate offloading for heavy XML/JSON payloads & bulk comment processing
class DanmakuService {
  DanmakuService({
    required this.storage,
    HttpClient? httpClient,
    BuiltInDanmakuEngine? engine,
  })  : _http = httpClient ?? HttpClient(),
        _engine = engine ?? BuiltInDanmakuEngine();

  static const int _memEpisodeCacheCap = 3;
  static const int _remoteUrlTableCap = 64;
  static const int _isolateXmlCharsThreshold = 32768; // 32 KB
  static const int _isolateCommentsThreshold = 1500;

  static final RegExp _xmlExtRe = RegExp(r'\.xml$', caseSensitive: false);
  static final RegExp _lineSplitRe = RegExp(r'\r?\n');
  static final RegExp _xmlEntityRe = RegExp(
    r'&(?:#x([0-9a-fA-F]+)|#(\d+)|(lt|gt|quot|apos|amp));',
  );
  static final RegExp _rgbColorRe = RegExp(
    r'rgb\s*\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*\)',
    caseSensitive: false,
  );

  final StorageService storage;
  final HttpClient _http;
  final BuiltInDanmakuEngine _engine;
  final LinkedHashMap<int, List<DanmakuComment>> _memCache = LinkedHashMap();
  final LinkedHashMap<int, String> _remoteUrlByEpisodeId = LinkedHashMap();
  final Map<int, Future<List<DanmakuComment>>> _inFlightEpisodeFetches = {};

  BuiltInDanmakuEngine get engine => _engine;

  void clearMemoryCache() {
    _memCache.clear();
  }

  void clearEngineCache() {
    _memCache.clear();
    _engine.clearCache();
  }

  BuiltInDanmakuContext _buildContext(
    DanmakuSettings cfg, {
    CancelToken? cancelToken,
    bool Function()? isCancelled,
  }) {
    return BuiltInDanmakuContext(
      http: _http,
      settings: cfg,
      tmdbToken: storage.isInitialized ? storage.tmdbToken : '',
      vodSites: storage.isInitialized ? storage.getSites() : const [],
      cancelToken: cancelToken,
      isCancelled: isCancelled,
    );
  }

  DanmakuSettings get _effectiveSettings => storage.isInitialized
      ? storage.getDanmakuSettings()
      : DanmakuSettings.defaults;

  Future<List<DanmakuAnime>> searchAnime(
    String keyword, {
    DanmakuSettings? settingsOverride,
    int? targetSeason,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final cfg = settingsOverride ?? _effectiveSettings;
    return _engine.searchAnime(
      kw,
      _buildContext(cfg),
      targetSeason: targetSeason,
    );
  }

  Future<List<DanmakuMatchItem>> matchByFileName(
    String fileName, {
    DanmakuSettings? settingsOverride,
  }) async {
    final trimmed = fileName.trim();
    if (trimmed.isEmpty) return const [];
    final cfg = settingsOverride ?? _effectiveSettings;
    return _engine.matchByFileName(trimmed, _buildContext(cfg));
  }

  Future<({String animeTitle, List<DanmakuEpisode> episodes})> getEpisodes(
    int animeId, {
    DanmakuSettings? settingsOverride,
    String? fallbackSource,
    String? fallbackBangumiId,
    String? fallbackAnimeTitle,
  }) async {
    if (animeId <= 0) {
      return (animeTitle: '', episodes: const <DanmakuEpisode>[]);
    }
    final cfg = settingsOverride ?? _effectiveSettings;
    return _engine.getEpisodes(
      animeId,
      _buildContext(cfg),
      fallbackSource: fallbackSource,
      fallbackBangumiId: fallbackBangumiId,
      fallbackAnimeTitle: fallbackAnimeTitle,
    );
  }

  Future<List<DanmakuComment>> fetchCommentsByUrl(
    String url, {
    DanmakuSettings? settingsOverride,
  }) async {
    final cfg = settingsOverride ?? _effectiveSettings;
    return _engine.fetchCommentsByUrl(url, _buildContext(cfg));
  }

  Future<({List<DanmakuComment> comments, bool fromCache})> _fetchRawComments(
    int episodeId, {
    bool forceRefresh = false,
    DanmakuSettings? settingsOverride,
    CancelToken? cancelToken,
    bool Function()? isCancelled,
  }) async {
    if (!forceRefresh) {
      final mem = _memCache.remove(episodeId);
      if (mem != null) {
        _memCache[episodeId] = mem;
        return (comments: mem, fromCache: true);
      }
      if (storage.isInitialized) {
        final disk = await storage.readDanmakuCache(episodeId);
        if (disk != null) {
          _putMemCache(episodeId, disk);
          return (comments: disk, fromCache: true);
        }
      }
    }

    if (episodeId < 0) {
      final remoteUrl = _remoteUrlByEpisodeId[episodeId];
      if (remoteUrl != null && remoteUrl.isNotEmpty) {
        return _fetchRemoteUrlComments(
          remoteUrl,
          forceRefresh: forceRefresh,
          cancelToken: cancelToken,
          isCancelled: isCancelled,
        );
      }
      // Negative IDs without a registered remote URL are local XML imports.
      return (comments: const <DanmakuComment>[], fromCache: true);
    }

    final canShareInFlight =
        !forceRefresh && cancelToken == null && isCancelled == null;
    if (canShareInFlight) {
      final inflight = _inFlightEpisodeFetches[episodeId];
      if (inflight != null) {
        final shared = await inflight;
        return (comments: shared, fromCache: false);
      }
    }

    final cfg = settingsOverride ?? _effectiveSettings;
    Future<List<DanmakuComment>> doRemoteFetch() async {
      final comments = await _engine.fetchComments(
        episodeId,
        _buildContext(
          cfg,
          cancelToken: cancelToken,
          isCancelled: isCancelled,
        ),
      );
      if (comments.isNotEmpty) {
        _putMemCache(episodeId, comments);
        if (storage.isInitialized) {
          await storage.writeDanmakuCache(episodeId, comments);
        }
      }
      return comments;
    }

    if (!canShareInFlight) {
      final comments = await doRemoteFetch();
      return (comments: comments, fromCache: false);
    }

    final future = doRemoteFetch();
    _inFlightEpisodeFetches[episodeId] = future;
    try {
      final comments = await future;
      return (comments: comments, fromCache: false);
    } finally {
      if (identical(_inFlightEpisodeFetches[episodeId], future)) {
        _inFlightEpisodeFetches.remove(episodeId);
      }
    }
  }

  void _putMemCache(int episodeId, List<DanmakuComment> comments) {
    _memCache.remove(episodeId);
    _memCache[episodeId] = comments;
    while (_memCache.length > _memEpisodeCacheCap) {
      _memCache.remove(_memCache.keys.first);
    }
  }

  void _rememberRemoteUrl(int episodeId, String url) {
    _remoteUrlByEpisodeId.remove(episodeId);
    _remoteUrlByEpisodeId[episodeId] = url;
    while (_remoteUrlByEpisodeId.length > _remoteUrlTableCap) {
      _remoteUrlByEpisodeId.remove(_remoteUrlByEpisodeId.keys.first);
    }
  }

  /// Whether [episodeId] can be re-fetched remotely (built-in engine episodes
  /// or registered remote source danmaku URLs; excludes local XML imports).
  bool canForceRefreshEpisode(int episodeId) =>
      episodeId > 0 || _remoteUrlByEpisodeId.containsKey(episodeId);

  /// Deterministic synthetic negative episode ID for a remote source-provided
  /// danmaku URL (disjoint from positive engine IDs and `-100M..-999M` local
  /// XML import IDs).
  static int remoteUrlEpisodeId(String url) {
    final hash = _fnv1a64('remote_url|${url.trim()}');
    return -((hash % 899999999) + 1000000000);
  }

  Future<({List<DanmakuComment> comments, bool fromCache})>
      _fetchRemoteUrlComments(
    String rawUrl, {
    bool forceRefresh = false,
    CancelToken? cancelToken,
    bool Function()? isCancelled,
  }) async {
    final url = rawUrl.trim();
    if (!(url.startsWith('http://') || url.startsWith('https://'))) {
      return (comments: const <DanmakuComment>[], fromCache: false);
    }
    final episodeId = remoteUrlEpisodeId(url);
    _rememberRemoteUrl(episodeId, url);

    if (!forceRefresh) {
      final mem = _memCache.remove(episodeId);
      if (mem != null) {
        _memCache[episodeId] = mem;
        return (comments: mem, fromCache: true);
      }
      if (storage.isInitialized) {
        final disk = await storage.readDanmakuCache(episodeId);
        if (disk != null) {
          _putMemCache(episodeId, disk);
          return (comments: disk, fromCache: true);
        }
      }
    }

    final canShareInFlight =
        !forceRefresh && cancelToken == null && isCancelled == null;
    if (canShareInFlight) {
      final inflight = _inFlightEpisodeFetches[episodeId];
      if (inflight != null) {
        final shared = await inflight;
        return (comments: shared, fromCache: false);
      }
    }

    Future<List<DanmakuComment>> doRemoteFetch() async {
      if (isCancelled?.call() ?? false) return const <DanmakuComment>[];
      final rawText = await _http.getText(
        url,
        headers: const {
          'Accept': 'application/xml, text/xml, application/json, text/plain, */*',
        },
        receiveTimeout: const Duration(seconds: 15),
        cancelToken: cancelToken,
      );
      if (isCancelled?.call() ?? false) return const <DanmakuComment>[];
      if (rawText.trim().isEmpty) return const <DanmakuComment>[];

      final comments = await parseCommentsPayloadAsync(rawText);
      if (isCancelled?.call() ?? false) return const <DanmakuComment>[];
      if (comments.isNotEmpty) {
        _putMemCache(episodeId, comments);
        if (storage.isInitialized) {
          await storage.writeDanmakuCache(episodeId, comments);
        }
      }
      return comments;
    }

    if (!canShareInFlight) {
      final comments = await doRemoteFetch();
      return (comments: comments, fromCache: false);
    }

    final future = doRemoteFetch();
    _inFlightEpisodeFetches[episodeId] = future;
    try {
      final comments = await future;
      return (comments: comments, fromCache: false);
    } finally {
      if (identical(_inFlightEpisodeFetches[episodeId], future)) {
        _inFlightEpisodeFetches.remove(episodeId);
      }
    }
  }

  /// Loads danmaku directly from a source-provided HTTP(S) endpoint supporting
  /// Bilibili XML, DanDanPlay JSON, and DPlayer/ArtPlayer JSON, reusing the
  /// standard 2-tier cache, filter rules, sampling, and density heatmap pipeline.
  Future<DanmakuLoadResult> loadFromRemoteUrl({
    required String url,
    String animeTitle = '站源弹幕',
    String episodeTitle = '',
    bool forceRefresh = false,
    double? durationHintSec,
    DanmakuSettings? settingsOverride,
    CancelToken? cancelToken,
    bool Function()? isCancelled,
  }) async {
    final trimmedUrl = url.trim();
    final episodeId = remoteUrlEpisodeId(trimmedUrl);
    final cfg = settingsOverride ?? _effectiveSettings;
    final rules = storage.isInitialized
        ? storage.getDanmakuFilters()
        : const <DanmakuFilterRule>[];

    final fetched = await _fetchRemoteUrlComments(
      trimmedUrl,
      forceRefresh: forceRefresh,
      cancelToken: cancelToken,
      isCancelled: isCancelled,
    );

    final processed = await _processEpisodeCommentsAsync(
      fetched.comments,
      cfg,
      rules,
      durationHintSec,
    );

    return DanmakuLoadResult(
      info: DanmakuLoadedInfo(
        episodeId: episodeId,
        animeId: null,
        animeTitle: animeTitle.trim().isNotEmpty ? animeTitle.trim() : '站源弹幕',
        episodeTitle: episodeTitle.trim(),
        totalCount: processed.totalCount,
        filteredCount: processed.filteredCount,
        renderedCount: processed.renderedCount,
        fromCache: fetched.fromCache,
      ),
      items: processed.renderItems,
      heatmap: processed.heatmap,
    );
  }

  /// Silently preloads the next episode's source-provided remote danmaku URL
  /// into memory and disk cache when `preloadNext` is enabled.
  Future<int> preloadRemoteUrl(
    String url, {
    DanmakuSettings? settingsOverride,
  }) async {
    final cfg = settingsOverride ?? _effectiveSettings;
    final trimmed = url.trim();
    if (!cfg.enabled ||
        !cfg.preloadNext ||
        !(trimmed.startsWith('http://') || trimmed.startsWith('https://'))) {
      return 0;
    }
    try {
      final res = await _fetchRemoteUrlComments(trimmed);
      return res.comments.length;
    } catch (_) {
      return 0;
    }
  }

  Future<_UnifiedProcessResult> _processEpisodeCommentsAsync(
    List<DanmakuComment> comments,
    DanmakuSettings cfg,
    List<DanmakuFilterRule> rules,
    double? durationHintSec,
  ) {
    if (comments.length >= _isolateCommentsThreshold) {
      return Isolate.run(
        () => _processCommentsUnified(
          comments: comments,
          cfg: cfg,
          rules: rules,
          durationHintSec: durationHintSec,
          bucketCount: 120,
        ),
      );
    }
    return Future<_UnifiedProcessResult>.value(
      _processCommentsUnified(
        comments: comments,
        cfg: cfg,
        rules: rules,
        durationHintSec: durationHintSec,
        bucketCount: 120,
      ),
    );
  }

  /// Loads an episode's danmaku, filters & samples it, computes its density
  /// heatmap, and optionally persists the anime selection in `danmaku_memory`.
  Future<DanmakuLoadResult> loadEpisode({
    required int episodeId,
    int? animeId,
    required String animeTitle,
    required String episodeTitle,
    bool forceRefresh = false,
    String? mediaKey,
    double? durationHintSec,
    DanmakuSettings? settingsOverride,
    CancelToken? cancelToken,
    bool Function()? isCancelled,
  }) async {
    final cfg = settingsOverride ?? _effectiveSettings;
    final rules = storage.isInitialized
        ? storage.getDanmakuFilters()
        : const <DanmakuFilterRule>[];
    final fetched = await _fetchRawComments(
      episodeId,
      forceRefresh: forceRefresh,
      settingsOverride: cfg,
      cancelToken: cancelToken,
      isCancelled: isCancelled,
    );

    final processed = await _processEpisodeCommentsAsync(
      fetched.comments,
      cfg,
      rules,
      durationHintSec,
    );

    if (storage.isInitialized &&
        mediaKey != null &&
        mediaKey.trim().isNotEmpty &&
        animeId != null &&
        animeId > 0) {
      final cachedAnime = _engine.getCachedAnime(animeId)?.anime;
      await storage.saveDanmakuMemory(
        DanmakuMemoryRecord(
          mediaKey: mediaKey.trim(),
          animeId: animeId,
          animeTitle: animeTitle,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          source: cachedAnime?.source ?? '',
          bangumiId: cachedAnime?.bangumiId ?? '',
        ),
      );
    }

    return DanmakuLoadResult(
      info: DanmakuLoadedInfo(
        episodeId: episodeId,
        animeId: animeId,
        animeTitle: animeTitle,
        episodeTitle: episodeTitle,
        totalCount: processed.totalCount,
        filteredCount: processed.filteredCount,
        renderedCount: processed.renderedCount,
        fromCache: fetched.fromCache,
      ),
      items: processed.renderItems,
      heatmap: processed.heatmap,
    );
  }

  /// Recomputes heatmap for a cached episode once the video duration becomes known.
  Future<DanmakuHeatmapData?> recomputeHeatmap(
    int episodeId, {
    double? durationHintSec,
    int bucketCount = 120,
    DanmakuSettings? settingsOverride,
  }) async {
    final cfg = settingsOverride ?? _effectiveSettings;
    final mem = _memCache[episodeId];
    final comments = mem ??
        (storage.isInitialized
            ? await storage.readDanmakuCache(episodeId)
            : null);
    if (comments == null) return null;
    if (comments.length >= _isolateCommentsThreshold) {
      final shift = cfg.timeShiftSec;
      return Isolate.run(
        () => computeHeatmapBuckets(
          comments,
          timeShiftSec: shift,
          durationHintSec: durationHintSec,
          bucketCount: bucketCount,
        ),
      );
    }
    return computeHeatmapBuckets(
      comments,
      timeShiftSec: cfg.timeShiftSec,
      durationHintSec: durationHintSec,
      bucketCount: bucketCount,
    );
  }

  /// Background next-episode preloading (silently populates cache if enabled).
  Future<int> preloadEpisode(
    int episodeId, {
    DanmakuSettings? settingsOverride,
  }) async {
    final cfg = settingsOverride ?? _effectiveSettings;
    if (!cfg.enabled || !cfg.preloadNext || episodeId <= 0) return 0;
    try {
      final res = await _fetchRawComments(episodeId, settingsOverride: cfg);
      return res.comments.length;
    } catch (_) {
      return 0;
    }
  }

  /// Imports local Bilibili/DanDanPlay XML from a file path or raw XML string
  /// using a negative FNV-1a synthetic episode ID so it never collides with
  /// remote DanDanPlay IDs.
  Future<DanmakuLoadResult> importLocalXml({
    String? filePath,
    String? rawXml,
    String? title,
    double? durationHintSec,
    DanmakuSettings? settingsOverride,
  }) async {
    String xmlText;
    String defaultLabel = '本地弹幕';

    if (filePath != null && filePath.trim().isNotEmpty) {
      final file = File(filePath.trim());
      if (!file.existsSync()) {
        throw const FormatException('所选 XML 文件不存在');
      }
      final bytes = await file.readAsBytes();
      xmlText = bytes.length >= _isolateXmlCharsThreshold
          ? await Isolate.run(() => _decodeBytesAuto(bytes))
          : _decodeBytesAuto(bytes);
      final name = file.uri.pathSegments.isNotEmpty
          ? file.uri.pathSegments.last
          : '本地弹幕';
      defaultLabel = name.replaceFirst(_xmlExtRe, '');
    } else if (rawXml != null && rawXml.trim().isNotEmpty) {
      xmlText = rawXml;
    } else {
      throw const FormatException('请提供有效的本地 XML 文件或弹幕 XML 内容');
    }

    final comments = xmlText.length >= _isolateXmlCharsThreshold
        ? await Isolate.run(() => parseXmlDanmaku(xmlText))
        : parseXmlDanmaku(xmlText);
    if (comments.isEmpty) {
      throw const FormatException('XML 中未解析到有效的 <d p="..."> 弹幕条目');
    }

    final epTitle =
        (title != null && title.trim().isNotEmpty) ? title.trim() : defaultLabel;
    final hash = _fnv1a64('$epTitle|${xmlText.length}');
    final syntheticId = -((hash % 899999999) + 100000000);

    _putMemCache(syntheticId, comments);
    if (storage.isInitialized) {
      await storage.writeDanmakuCache(syntheticId, comments);
    }

    final cfg = settingsOverride ?? _effectiveSettings;
    final rules = storage.isInitialized
        ? storage.getDanmakuFilters()
        : const <DanmakuFilterRule>[];
    final processed = await _processEpisodeCommentsAsync(
      comments,
      cfg,
      rules,
      durationHintSec,
    );

    return DanmakuLoadResult(
      info: DanmakuLoadedInfo(
        episodeId: syntheticId,
        animeId: null,
        animeTitle: '本地 XML',
        episodeTitle: epTitle,
        totalCount: processed.totalCount,
        filteredCount: processed.filteredCount,
        renderedCount: processed.renderedCount,
        fromCache: false,
      ),
      items: processed.renderItems,
      heatmap: processed.heatmap,
    );
  }

  /// Canonical auto-match pipeline:
  /// - Stage 0: Source-provided remote danmaku URL (per-episode `vod_danmaku_url`
  ///   or site-level `danmaku` template; supports Bilibili XML, DanDanPlay JSON,
  ///   and DPlayer JSON, falling through gracefully on empty/error)
  /// - Stage 1: Remembered selection in `danmaku_memory(mediaKey)`
  /// - Stage 2: Filename `/api/v2/match` over `buildMatchFileNames`
  /// - Stage 3: Keyword `/api/v2/search/anime` + `pickBestDanmakuAnime` +
  ///   `pickBestDanmakuEpisode`
  Future<DanmakuAutoMatchOutcome> autoMatchAndLoad({
    required String title,
    String fileName = '',
    String year = '',
    int episodeIndex = 0,
    int? episodeNumber,
    int? seasonNumber,
    int totalFiles = 1,
    String? mediaKey,
    double? durationHintSec,
    String sourceDanmakuUrl = '',
    String sourceDanmakuLabel = '',
    bool preferShortDramaSource = false,
    bool Function()? isStale,
    DanmakuSettings? settingsOverride,
  }) async {
    final cancelToken = CancelToken();
    bool cancelled() {
      final stale = isStale?.call() ?? false;
      if (stale && !cancelToken.isCancelled) {
        cancelToken.cancel('autoMatch superseded');
      }
      return stale;
    }

    final cfg = settingsOverride ?? _effectiveSettings;
    final matchCfg = (preferShortDramaSource &&
            !cfg.sourceOrder.contains('hongguo'))
        ? cfg.copyWith(sourceOrder: ['hongguo', ...cfg.sourceOrder])
        : cfg;
    BuiltInDanmakuContext makeCtx() => _buildContext(
          matchCfg,
          cancelToken: cancelToken,
          isCancelled: cancelled,
        );

    try {
      // Stage 0: Source-provided remote danmaku URL (unified VOD source contract)
      final remoteUrl = sourceDanmakuUrl.trim();
      if (remoteUrl.startsWith('http://') || remoteUrl.startsWith('https://')) {
        try {
          final loaded = await loadFromRemoteUrl(
            url: remoteUrl,
            animeTitle: sourceDanmakuLabel.trim().isNotEmpty
                ? sourceDanmakuLabel.trim()
                : '站源弹幕',
            episodeTitle: fileName.trim().isNotEmpty
                ? fileName.trim()
                : '第${episodeIndex + 1}集',
            durationHintSec: durationHintSec,
            settingsOverride: cfg,
            cancelToken: cancelToken,
            isCancelled: cancelled,
          );
          if (cancelled()) {
            return const DanmakuAutoMatchOutcome(
              kind: DanmakuAutoMatchKind.empty,
            );
          }
          if (loaded.info.totalCount > 0) {
            return DanmakuAutoMatchOutcome(
              kind: DanmakuAutoMatchKind.loaded,
              loaded: loaded,
            );
          }
        } catch (_) {
          if (cancelled()) {
            return const DanmakuAutoMatchOutcome(
              kind: DanmakuAutoMatchKind.empty,
            );
          }
          // Fall through cleanly to Stage 1–3 built-in engine matching.
        }
      }
      // Stage 1: Remembered anime selection
      if (storage.isInitialized &&
          mediaKey != null &&
          mediaKey.trim().isNotEmpty) {
        final memory = storage.getDanmakuMemory(mediaKey.trim());
        if (memory != null && memory.animeId > 0) {
          try {
            final epResp = await _engine.getEpisodes(
              memory.animeId,
              makeCtx(),
              fallbackSource: memory.source,
              fallbackBangumiId: memory.bangumiId,
              fallbackAnimeTitle: memory.animeTitle,
            );
            if (cancelled()) {
              return const DanmakuAutoMatchOutcome(
                kind: DanmakuAutoMatchKind.empty,
              );
            }
            final picked = DanmakuMatcher.pickBestDanmakuEpisode(
              epResp.episodes,
              episodeIndex: episodeIndex,
              episodeNumber: episodeNumber,
              totalFiles: totalFiles,
            );
            if (picked != null) {
              final loaded = await loadEpisode(
                episodeId: picked.episodeId,
                animeId: memory.animeId,
                animeTitle: epResp.animeTitle.isNotEmpty
                    ? epResp.animeTitle
                    : memory.animeTitle,
                episodeTitle: picked.episodeTitle,
                mediaKey: mediaKey,
                durationHintSec: durationHintSec,
                settingsOverride: cfg,
                cancelToken: cancelToken,
                isCancelled: cancelled,
              );
              if (cancelled()) {
                return const DanmakuAutoMatchOutcome(
                  kind: DanmakuAutoMatchKind.empty,
                );
              }
              return DanmakuAutoMatchOutcome(
                kind: DanmakuAutoMatchKind.loaded,
                loaded: loaded,
                episodes: epResp.episodes,
              );
            }
          } catch (_) {
            if (cancelled()) {
              return const DanmakuAutoMatchOutcome(
                kind: DanmakuAutoMatchKind.empty,
              );
            }
            // Fall through to Stage 2.
          }
        }
      }

      // Stage 2: Filename /api/v2/match
      final candidates = DanmakuMatcher.buildMatchFileNames(
        title: title,
        fileName: fileName,
        episodeIndex: episodeIndex,
        totalFiles: totalFiles,
        season: seasonNumber,
        episode: episodeNumber,
      );
      for (var i = 0; i < candidates.length; i++) {
        final name = candidates[i];
        if (cancelled()) {
          return const DanmakuAutoMatchOutcome(
            kind: DanmakuAutoMatchKind.empty,
          );
        }
        try {
          final matches = await _engine.matchByFileName(name, makeCtx());
          if (cancelled()) {
            return const DanmakuAutoMatchOutcome(
              kind: DanmakuAutoMatchKind.empty,
            );
          }
          if (matches.isNotEmpty) {
            final first = matches.first;
            final loaded = await loadEpisode(
              episodeId: first.episodeId,
              animeId: first.animeId > 0 ? first.animeId : null,
              animeTitle: first.animeTitle,
              episodeTitle: first.episodeTitle,
              mediaKey: mediaKey,
              durationHintSec: durationHintSec,
              settingsOverride: cfg,
              cancelToken: cancelToken,
              isCancelled: cancelled,
            );
            if (cancelled()) {
              return const DanmakuAutoMatchOutcome(
                kind: DanmakuAutoMatchKind.empty,
              );
            }
            return DanmakuAutoMatchOutcome(
              kind: DanmakuAutoMatchKind.loaded,
              loaded: loaded,
            );
          }
        } catch (_) {
          if (cancelled()) {
            return const DanmakuAutoMatchOutcome(
              kind: DanmakuAutoMatchKind.empty,
            );
          }
          // Try next candidate filename.
        }
      }

      // Stage 3: Keyword search fallback
      final cleanedTitle = DanmakuMatcher.cleanMediaTitle(title);
      final query = cleanedTitle.isNotEmpty ? cleanedTitle : title.trim();
      if (query.isEmpty) {
        return const DanmakuAutoMatchOutcome(
          kind: DanmakuAutoMatchKind.empty,
          message: '缺少片名，无法自动匹配弹幕',
        );
      }

      final animes = await _engine.searchAnime(
        query,
        makeCtx(),
        targetSeason: seasonNumber,
      );
      if (cancelled()) {
        return const DanmakuAutoMatchOutcome(kind: DanmakuAutoMatchKind.empty);
      }
      if (animes.isEmpty) {
        return const DanmakuAutoMatchOutcome(
          kind: DanmakuAutoMatchKind.empty,
          message: '未自动匹配到弹幕，请手动搜索番剧',
        );
      }

      final confident = DanmakuMatcher.pickBestDanmakuAnime(
        animes,
        title,
        year: year,
        totalFiles: totalFiles,
      );
      final targetAnime = confident ?? animes.first;
      final epResp = await _engine.getEpisodes(
        targetAnime.animeId,
        makeCtx(),
      );
      if (cancelled()) {
        return const DanmakuAutoMatchOutcome(kind: DanmakuAutoMatchKind.empty);
      }

      if (confident != null) {
        final pickedEp = DanmakuMatcher.pickBestDanmakuEpisode(
          epResp.episodes,
          episodeIndex: episodeIndex,
          episodeNumber: episodeNumber,
          totalFiles: totalFiles,
        );
        if (pickedEp != null) {
          final loaded = await loadEpisode(
            episodeId: pickedEp.episodeId,
            animeId: confident.animeId,
            animeTitle: epResp.animeTitle.isNotEmpty
                ? epResp.animeTitle
                : confident.animeTitle,
            episodeTitle: pickedEp.episodeTitle,
            mediaKey: mediaKey,
            durationHintSec: durationHintSec,
            settingsOverride: cfg,
            cancelToken: cancelToken,
            isCancelled: cancelled,
          );
          if (cancelled()) {
            return const DanmakuAutoMatchOutcome(
              kind: DanmakuAutoMatchKind.empty,
            );
          }
          return DanmakuAutoMatchOutcome(
            kind: DanmakuAutoMatchKind.loaded,
            loaded: loaded,
            animes: animes,
            selectedAnime: confident,
            episodes: epResp.episodes,
          );
        }
      }

      return DanmakuAutoMatchOutcome(
        kind: DanmakuAutoMatchKind.candidates,
        animes: animes,
        selectedAnime: targetAnime,
        episodes: epResp.episodes,
        message: '已找到候选番剧，请手动选择对应分集',
      );
    } catch (e) {
      if (cancelled()) {
        return const DanmakuAutoMatchOutcome(kind: DanmakuAutoMatchKind.empty);
      }
      return DanmakuAutoMatchOutcome(
        kind: DanmakuAutoMatchKind.empty,
        message: '自动匹配失败：${formatError(e)}',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Parsers, Filter Engine, Heatmap & Import/Export Helpers
  // ---------------------------------------------------------------------------

  static Future<List<DanmakuComment>> parseCommentsPayloadAsync(String text) {
    if (text.length >= _isolateXmlCharsThreshold) {
      return Isolate.run(() => parseCommentsPayload(text));
    }
    return Future<List<DanmakuComment>>.value(parseCommentsPayload(text));
  }

  static List<DanmakuComment> parseCommentsPayload(String text) {
    final trimmed = text.trimLeft();
    if (trimmed.isEmpty) return const [];
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final decoded = HttpClient.decodeLenientJson(trimmed);
        final parsedJson = _parseJsonComments(decoded);
        if (parsedJson != null) return parsedJson;
      } catch (_) {
        // Fall through to XML parser.
      }
    }
    return parseXmlDanmaku(text);
  }

  /// Parses DanDanPlay JSON (`{"comments": [{"p": ..., "m": ...}]}`),
  /// DPlayer/ArtPlayer JSON (`{"data": [[time, type, color, author, text]]}` or
  /// `{"danmuku": [...]}` / `{"danmaku": [...]}`), and top-level JSON arrays.
  static List<DanmakuComment>? _parseJsonComments(dynamic decoded) {
    if (decoded is Map) {
      if (decoded['comments'] is List) {
        return _parseJsonCommentList(decoded['comments'] as List);
      }
      for (final key in const ['data', 'danmuku', 'danmaku']) {
        final rawList = decoded[key];
        if (rawList is List) {
          return _parseJsonCommentList(rawList);
        }
      }
      return null;
    }
    if (decoded is List) {
      return _parseJsonCommentList(decoded);
    }
    return null;
  }

  static List<DanmakuComment> _parseJsonCommentList(List<dynamic> rawList) {
    final out = <DanmakuComment>[];
    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is Map) {
        final p = (item['p'] ?? '').toString();
        final m = (item['m'] ?? '').toString();
        if (p.isNotEmpty && m.trim().isNotEmpty) {
          final rawCid = item['cid'];
          final cid = rawCid is num ? rawCid.toInt() : 0;
          out.add(DanmakuComment(p: p, m: m, cid: cid));
          continue;
        }
        final text = (item['text'] ??
                item['content'] ??
                item['msg'] ??
                item['m'] ??
                '')
            .toString()
            .trim();
        if (text.isEmpty) continue;

        double? timeSec = _parseDynamicDouble(item['time'] ?? item['t']);
        if (timeSec == null) {
          final offsetMs = _parseDynamicDouble(
            item['offset_ms'] ?? item['offsetMs'] ?? item['offset_time_ms'],
          );
          if (offsetMs != null) {
            timeSec = offsetMs / 1000.0;
          }
        }
        if (timeSec == null || !timeSec.isFinite || timeSec < 0) continue;

        final mode = item.containsKey('mode')
            ? _normalizeDanmakuMode(item['mode'], isDplayerTuple: false)
            : _normalizeDanmakuMode(item['type'], isDplayerTuple: true);
        final color = _parseDanmakuColor(item['color']);
        final rawCid = item['cid'] ?? item['id'];
        final cid = rawCid is num
            ? rawCid.toInt()
            : (int.tryParse((rawCid ?? '').toString()) ?? 0);
        out.add(
          DanmakuComment(
            p: '${timeSec.toStringAsFixed(3)},$mode,25,$color,0,0,0,$cid',
            m: text,
            cid: cid,
          ),
        );
      } else if (item is List && item.length >= 5) {
        // Standard DPlayer / ArtPlayer tuple: [time, type, color, author, text]
        final timeSec = _parseDynamicDouble(item[0]);
        final text = (item[4] ?? '').toString().trim();
        if (timeSec == null || !timeSec.isFinite || timeSec < 0 || text.isEmpty) {
          continue;
        }
        final mode = _normalizeDanmakuMode(item[1], isDplayerTuple: true);
        final color = _parseDanmakuColor(item[2]);
        out.add(
          DanmakuComment(
            p: '${timeSec.toStringAsFixed(3)},$mode,25,$color,0,0,0,0',
            m: text,
          ),
        );
      }
    }
    return out;
  }

  static double? _parseDynamicDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value == null) return null;
    return double.tryParse(value.toString().trim());
  }

  static int _normalizeDanmakuMode(
    dynamic raw, {
    required bool isDplayerTuple,
  }) {
    if (raw == null) return 1;
    if (raw is num) {
      final v = raw.toInt();
      if (v == 4 || v == 5) return v;
      if (isDplayerTuple) {
        if (v == 1) return 5; // DPlayer top
        if (v == 2) return 4; // DPlayer bottom
        return 1; // DPlayer 0 = right/scroll
      }
      return (v >= 1 && v <= 5) ? v : 1;
    }
    final s = raw.toString().trim().toLowerCase();
    if (s == 'top') return 5;
    if (s == 'bottom') return 4;
    if (s == 'right' || s == 'scroll' || s == 'roll') return 1;
    final parsed = int.tryParse(s);
    if (parsed != null) {
      return _normalizeDanmakuMode(parsed, isDplayerTuple: isDplayerTuple);
    }
    return 1;
  }

  static int _parseDanmakuColor(dynamic raw) {
    if (raw == null) return 0xFFFFFF;
    if (raw is num) return raw.toInt() & 0x00FFFFFF;
    final s = raw.toString().trim();
    if (s.isEmpty) return 0xFFFFFF;
    if (s.startsWith('#')) {
      final hex = s.substring(1);
      if (hex.length == 3) {
        final expanded = '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}';
        final parsed = int.tryParse(expanded, radix: 16);
        if (parsed != null) return parsed & 0x00FFFFFF;
      } else if (hex.length == 6 || hex.length == 8) {
        final rgbHex = hex.length == 8 ? hex.substring(2) : hex;
        final parsed = int.tryParse(rgbHex, radix: 16);
        if (parsed != null) return parsed & 0x00FFFFFF;
      }
    }
    final rgbMatch = _rgbColorRe.firstMatch(s);
    if (rgbMatch != null) {
      final r = (int.tryParse(rgbMatch.group(1)!) ?? 255).clamp(0, 255);
      final g = (int.tryParse(rgbMatch.group(2)!) ?? 255).clamp(0, 255);
      final b = (int.tryParse(rgbMatch.group(3)!) ?? 255).clamp(0, 255);
      return (r << 16) | (g << 8) | b;
    }
    final asInt = int.tryParse(s);
    if (asInt != null) return asInt & 0x00FFFFFF;
    if (s.length == 6) {
      final asHex = int.tryParse(s, radix: 16);
      if (asHex != null) return asHex & 0x00FFFFFF;
    }
    return 0xFFFFFF;
  }

  static int _extractEighthFieldInt(String p) {
    var commaCount = 0;
    var start7 = -1;
    var end7 = p.length;
    for (var i = 0; i < p.length; i++) {
      if (p.codeUnitAt(i) == 0x2C /* , */) {
        commaCount++;
        if (commaCount == 7) {
          start7 = i + 1;
        } else if (commaCount == 8) {
          end7 = i;
          break;
        }
      }
    }
    if (start7 < 0 || start7 >= end7) return 0;
    return _parseIntSlice(p, start7, end7) ?? 0;
  }

  /// Linear O(N) index-scanning XML `<d p="...">...</d>` parser (zero regex
  /// backtracking, zero `p.split(',')` allocations, fast-pathed entity decode).
  static List<DanmakuComment> parseXmlDanmaku(String xml) {
    final len = xml.length;
    if (len < 10) return const [];
    final out = <DanmakuComment>[];
    final internPool = <String, String>{};
    const maxIntern = 2048;

    var pos = 0;
    while (pos < len) {
      final dIdx = xml.indexOf('<d', pos);
      if (dIdx < 0 || dIdx + 4 >= len) break;

      final afterD = xml.codeUnitAt(dIdx + 2);
      if (afterD > 0x20) {
        // E.g. <data> or <duration>, not a <d ...> tag.
        pos = dIdx + 2;
        continue;
      }

      // Scan attributes inside <d ...> to extract p="..." or p='...' and find '>'.
      var cursor = dIdx + 3;
      String? pAttr;
      var tagClose = -1;

      while (cursor < len) {
        final cu = xml.codeUnitAt(cursor);
        if (cu == 0x3E /* > */) {
          tagClose = cursor;
          break;
        }
        if (cu == 0x22 /* " */ || cu == 0x27 /* ' */) {
          final closeQ = xml.indexOf(String.fromCharCode(cu), cursor + 1);
          if (closeQ < 0) {
            cursor = len;
            break;
          }
          cursor = closeQ + 1;
          continue;
        }
        if ((cu == 0x70 /* p */ || cu == 0x50 /* P */) && pAttr == null) {
          final prevCu = xml.codeUnitAt(cursor - 1);
          if (prevCu <= 0x20) {
            var eq = cursor + 1;
            while (eq < len && xml.codeUnitAt(eq) <= 0x20) {
              eq++;
            }
            if (eq < len && xml.codeUnitAt(eq) == 0x3D /* = */) {
              var qPos = eq + 1;
              while (qPos < len && xml.codeUnitAt(qPos) <= 0x20) {
                qPos++;
              }
              if (qPos < len) {
                final qChar = xml.codeUnitAt(qPos);
                if (qChar == 0x22 /* " */ || qChar == 0x27 /* ' */) {
                  final endQ = xml.indexOf(
                    qChar == 0x22 ? '"' : "'",
                    qPos + 1,
                  );
                  if (endQ < 0) {
                    cursor = len;
                    break;
                  }
                  pAttr = xml.substring(qPos + 1, endQ).trim();
                  cursor = endQ + 1;
                  continue;
                }
              }
            }
          }
        }
        cursor++;
      }

      if (tagClose < 0) break;
      pos = tagClose + 1;
      if (pAttr == null ||
          pAttr.isEmpty ||
          xml.codeUnitAt(tagClose - 1) == 0x2F /* / */) {
        continue;
      }

      String rawMsg;
      if (xml.startsWith('<![CDATA[', pos)) {
        final cdataEnd = xml.indexOf(']]>', pos + 9);
        if (cdataEnd < 0) break;
        final closeD = xml.indexOf('</d>', cdataEnd + 3);
        if (closeD < 0) break;
        rawMsg = xml.substring(pos + 9, cdataEnd);
        pos = closeD + 4;
      } else {
        final closeD = xml.indexOf('</d>', pos);
        if (closeD < 0) break;
        final plain = xml.substring(pos, closeD);
        rawMsg = plain.contains('&') ? _unescapeXml(plain) : plain;
        pos = closeD + 4;
      }

      final msg = rawMsg.trim();
      if (msg.isEmpty) continue;

      final canon = internPool[msg];
      final String finalMsg;
      if (canon != null) {
        finalMsg = canon;
      } else {
        finalMsg = msg;
        if (internPool.length < maxIntern) {
          internPool[msg] = msg;
        }
      }

      final cid = _extractEighthFieldInt(pAttr);
      out.add(DanmakuComment(p: pAttr, m: finalMsg, cid: cid));
    }
    return out;
  }

  static String _unescapeXml(String input) {
    if (!input.contains('&')) return input;
    return input.replaceAllMapped(_xmlEntityRe, (m) {
      final hex = m.group(1);
      if (hex != null) {
        final code = int.tryParse(hex, radix: 16);
        if (code != null &&
            code >= 0x09 &&
            code <= 0x10FFFF &&
            (code < 0xD800 || code > 0xDFFF)) {
          return String.fromCharCode(code);
        }
        return m.group(0)!;
      }
      final dec = m.group(2);
      if (dec != null) {
        final code = int.tryParse(dec);
        if (code != null &&
            code >= 0x09 &&
            code <= 0x10FFFF &&
            (code < 0xD800 || code > 0xDFFF)) {
          return String.fromCharCode(code);
        }
        return m.group(0)!;
      }
      return switch (m.group(3)) {
        'lt' => '<',
        'gt' => '>',
        'quot' => '"',
        'apos' => "'",
        'amp' => '&',
        _ => m.group(0)!,
      };
    });
  }

  @pragma('vm:prefer-inline')
  static int? _parseIntSlice(String s, int start, int end) {
    var i = start;
    var stop = end;
    while (i < stop && s.codeUnitAt(i) <= 0x20) {
      i++;
    }
    while (stop > i && s.codeUnitAt(stop - 1) <= 0x20) {
      stop--;
    }
    if (i >= stop) return null;

    var neg = false;
    final first = s.codeUnitAt(i);
    if (first == 0x2D /* - */) {
      neg = true;
      i++;
    } else if (first == 0x2B /* + */) {
      i++;
    }
    if (i >= stop) return null;

    var acc = 0;
    for (; i < stop; i++) {
      final d = s.codeUnitAt(i) - 0x30;
      if (d < 0 || d > 9) return null;
      acc = acc * 10 + d;
    }
    return neg ? -acc : acc;
  }

  @pragma('vm:prefer-inline')
  static double? _parseDoubleSlice(String s, int start, int end) {
    var i = start;
    var stop = end;
    while (i < stop && s.codeUnitAt(i) <= 0x20) {
      i++;
    }
    while (stop > i && s.codeUnitAt(stop - 1) <= 0x20) {
      stop--;
    }
    if (i >= stop) return null;

    var neg = false;
    final first = s.codeUnitAt(i);
    if (first == 0x2D /* - */) {
      neg = true;
      i++;
    } else if (first == 0x2B /* + */) {
      i++;
    }
    if (i >= stop) return null;

    var intPart = 0;
    var hasDigits = false;
    while (i < stop) {
      final cu = s.codeUnitAt(i);
      if (cu >= 0x30 && cu <= 0x39) {
        intPart = intPart * 10 + (cu - 0x30);
        hasDigits = true;
        i++;
      } else {
        break;
      }
    }

    var fracPart = 0.0;
    if (i < stop && s.codeUnitAt(i) == 0x2E /* . */) {
      i++;
      var scale = 0.1;
      while (i < stop) {
        final cu = s.codeUnitAt(i);
        if (cu >= 0x30 && cu <= 0x39) {
          fracPart += (cu - 0x30) * scale;
          scale *= 0.1;
          hasDigits = true;
          i++;
        } else {
          break;
        }
      }
    }

    if (i < stop) {
      return double.tryParse(s.substring(start, end).trim());
    }
    if (!hasDigits) return null;
    final val = intPart + fracPart;
    return neg ? -val : val;
  }

  static ({double rawTime, int mode, int colorRgb})? _parseRawPAttr(String p) {
    final c1 = p.indexOf(',');
    if (c1 < 0) return null;
    final c2 = p.indexOf(',', c1 + 1);
    if (c2 < 0) return null;
    final c3 = p.indexOf(',', c2 + 1);
    if (c3 < 0) return null;

    final rawTime = _parseDoubleSlice(p, 0, c1);
    if (rawTime == null || !rawTime.isFinite) return null;

    final mode = _parseIntSlice(p, c1 + 1, c2) ?? 1;
    final c4 = p.indexOf(',', c3 + 1);

    int colorRgb = 0xFFFFFF;
    if (c4 >= 0) {
      colorRgb = _parseIntSlice(p, c3 + 1, c4) ?? 0xFFFFFF;
    } else {
      final f2 = _parseIntSlice(p, c2 + 1, c3);
      if (f2 != null && f2 > 100) {
        colorRgb = f2;
      } else {
        final f3 = _parseIntSlice(p, c3 + 1, p.length);
        if (f3 != null) colorRgb = f3;
      }
    }
    return (rawTime: rawTime, mode: mode, colorRgb: colorRgb & 0x00FFFFFF);
  }

  /// Parses DanDanPlay 4-field (`time,mode,color,userId`) and Bilibili 8-field
  /// (`time,mode,size,color,ts,pool,userHash,dmid`) `p` attribute strings
  /// without allocating intermediate split lists.
  static ({double time, int mode, int colorRgb})? parsePAttr(
    String p, {
    double shiftSec = 0.0,
  }) {
    final raw = _parseRawPAttr(p);
    if (raw == null) return null;
    final time = raw.rawTime + shiftSec;
    if (!time.isFinite || time < 0.0) return null;
    return (time: time, mode: raw.mode, colorRgb: raw.colorRgb);
  }

  static List<_CompiledFilterRule> _compileRules(
    List<DanmakuFilterRule> rules,
  ) {
    if (rules.isEmpty) return const [];
    final out = <_CompiledFilterRule>[];
    for (var i = 0; i < rules.length; i++) {
      final r = rules[i];
      if (!r.enabled) continue;
      final pat = r.pattern.trim();
      if (pat.isEmpty) continue;
      if (r.isRegex) {
        try {
          out.add(_CompiledFilterRule(regex: RegExp(pat)));
        } catch (_) {
          // Skip malformed regex safely.
        }
      } else {
        out.add(_CompiledFilterRule(substringLower: pat.toLowerCase()));
      }
    }
    return out;
  }

  static String _cleanCommentLine(String raw) {
    if (!raw.contains('\n') && !raw.contains('\r')) {
      return raw.trim();
    }
    return raw.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
  }

  /// Unified single-pass pipeline computing `summary` counts, `renderItems`,
  /// and `heatmap` buckets in ONE scan over [comments] instead of three.
  static _UnifiedProcessResult _processCommentsUnified({
    required List<DanmakuComment> comments,
    required DanmakuSettings cfg,
    required List<DanmakuFilterRule> rules,
    required double? durationHintSec,
    required int bucketCount,
  }) {
    final totalCount = comments.length;
    final nBuckets = bucketCount.clamp(24, 360);
    if (totalCount == 0) {
      final emptyDuration = (durationHintSec != null &&
              durationHintSec.isFinite &&
              durationHintSec > 1.0)
          ? durationHintSec
          : 1.0;
      return (
        totalCount: 0,
        filteredCount: 0,
        renderedCount: 0,
        renderItems: const <DanmakuRenderItem>[],
        heatmap: DanmakuHeatmapData(
          buckets: Float64List(nBuckets),
          rawCounts: Uint32List(nBuckets),
          maxCount: 0,
          durationSec: emptyDuration,
        ),
      );
    }

    final compiled = _compileRules(rules);
    final hasRules = compiled.isNotEmpty;
    final toSimp = cfg.traditionalToSimplified;
    final shift = cfg.timeShiftSec;
    final blockTop = cfg.blockTop;
    final blockBottom = cfg.blockBottom;
    final blockScroll = cfg.blockScroll;
    final blockColor = cfg.blockColor;
    final limit = cfg.maxCount.clamp(100, 30000);

    final heatmapTimes = Float64List(totalCount);
    var heatmapTimeLen = 0;
    var maxShiftedTime = 0.0;

    final unshiftedParsed = <_ParsedComment>[];
    var isUnshiftedSorted = true;
    var prevUnshiftedT = -1.0;
    var summaryFilteredCount = 0;

    final internPool = <String, String>{};
    const maxIntern = 2048;

    for (var i = 0; i < totalCount; i++) {
      final c = comments[i];
      final rawP = _parseRawPAttr(c.p);
      if (rawP == null) continue;

      final rawTime = rawP.rawTime;
      final shifted = rawTime + shift;
      final validShifted = shifted.isFinite && shifted >= 0.0;
      if (validShifted) {
        if (shifted > maxShiftedTime) maxShiftedTime = shifted;
        heatmapTimes[heatmapTimeLen++] = shifted;
      }

      final validRaw = rawTime >= 0.0;
      if (!validRaw && !validShifted) continue;

      var text = _cleanCommentLine(c.m);
      if (text.isEmpty) continue;
      if (toSimp) {
        text = TraditionalSimplifiedConverter.toSimplified(text);
      }

      if (hasRules) {
        final lower = text.toLowerCase();
        var blocked = false;
        for (var r = 0; r < compiled.length; r++) {
          if (compiled[r].matches(text, lower)) {
            blocked = true;
            break;
          }
        }
        if (blocked) continue;
      }

      final canon = internPool[text];
      if (canon != null) {
        text = canon;
      } else if (internPool.length < maxIntern) {
        internPool[text] = text;
      }

      final mode = rawP.mode;
      final rgb = rawP.colorRgb;

      if (validShifted) {
        final blockedByStyle = (mode == 4 && blockBottom) ||
            (mode == 5 && blockTop) ||
            (mode >= 1 && mode <= 3 && blockScroll) ||
            (blockColor && rgb != 0xFFFFFF);
        if (!blockedByStyle) {
          summaryFilteredCount++;
        }
      }

      if (validRaw) {
        if (rawTime < prevUnshiftedT) {
          isUnshiftedSorted = false;
        }
        prevUnshiftedT = rawTime;
        unshiftedParsed.add(
          _ParsedComment(
            time: rawTime,
            mode: mode,
            colorRgb: rgb,
            text: text,
          ),
        );
      }
    }

    if (!isUnshiftedSorted) {
      unshiftedParsed.sort((a, b) => a.time.compareTo(b.time));
    }

    final List<DanmakuRenderItem> renderItems;
    if (unshiftedParsed.length > limit) {
      final step = unshiftedParsed.length / limit;
      renderItems = List<DanmakuRenderItem>.generate(limit, (i) {
        final idx = (i * step).floor();
        final pc = unshiftedParsed[
            idx < unshiftedParsed.length ? idx : unshiftedParsed.length - 1];
        return DanmakuRenderItem(
          t: pc.time,
          m: pc.mode,
          c: pc.colorRgb,
          s: pc.text,
        );
      }, growable: false);
    } else {
      renderItems = [
        for (var i = 0; i < unshiftedParsed.length; i++)
          DanmakuRenderItem(
            t: unshiftedParsed[i].time,
            m: unshiftedParsed[i].mode,
            c: unshiftedParsed[i].colorRgb,
            s: unshiftedParsed[i].text,
          ),
      ];
    }

    final heatmap = _buildHeatmapFromTimes(
      heatmapTimes,
      heatmapTimeLen,
      maxShiftedTime,
      durationHintSec,
      nBuckets,
    );

    final summaryRenderedCount =
        summaryFilteredCount > limit ? limit : summaryFilteredCount;

    return (
      totalCount: totalCount,
      filteredCount: summaryFilteredCount,
      renderedCount: summaryRenderedCount,
      renderItems: renderItems,
      heatmap: heatmap,
    );
  }

  static ({List<_ParsedComment> sampled, int afterFilter}) _filterAndSample({
    required List<DanmakuComment> comments,
    required double timeShiftSec,
    required bool toSimplified,
    required bool blockScroll,
    required bool blockTop,
    required bool blockBottom,
    required bool blockColor,
    required int maxCount,
    required List<DanmakuFilterRule> rules,
  }) {
    final compiled = _compileRules(rules);
    final hasRules = compiled.isNotEmpty;
    final parsed = <_ParsedComment>[];
    var isSorted = true;
    var prevT = -1.0;

    final internPool = <String, String>{};
    const maxIntern = 2048;

    for (var i = 0; i < comments.length; i++) {
      final c = comments[i];
      final pInfo = parsePAttr(c.p, shiftSec: timeShiftSec);
      if (pInfo == null) continue;
      if (pInfo.mode == 4 && blockBottom) continue;
      if (pInfo.mode == 5 && blockTop) continue;
      if (pInfo.mode >= 1 && pInfo.mode <= 3 && blockScroll) continue;
      if (blockColor && pInfo.colorRgb != 0xFFFFFF) continue;

      var text = _cleanCommentLine(c.m);
      if (text.isEmpty) continue;
      if (toSimplified) {
        text = TraditionalSimplifiedConverter.toSimplified(text);
      }

      if (hasRules) {
        final lower = text.toLowerCase();
        var blocked = false;
        for (var r = 0; r < compiled.length; r++) {
          if (compiled[r].matches(text, lower)) {
            blocked = true;
            break;
          }
        }
        if (blocked) continue;
      }

      final canon = internPool[text];
      if (canon != null) {
        text = canon;
      } else if (internPool.length < maxIntern) {
        internPool[text] = text;
      }

      if (pInfo.time < prevT) isSorted = false;
      prevT = pInfo.time;
      parsed.add(
        _ParsedComment(
          time: pInfo.time,
          mode: pInfo.mode,
          colorRgb: pInfo.colorRgb,
          text: text,
        ),
      );
    }

    if (!isSorted) {
      parsed.sort((a, b) => a.time.compareTo(b.time));
    }
    final afterFilter = parsed.length;
    final limit = maxCount.clamp(100, 30000);
    if (afterFilter > limit) {
      final step = afterFilter / limit;
      final sampled = <_ParsedComment>[];
      for (var i = 0; i < limit; i++) {
        final idx = (i * step).floor();
        if (idx < afterFilter) {
          sampled.add(parsed[idx]);
        }
      }
      return (sampled: sampled, afterFilter: afterFilter);
    }
    return (sampled: parsed, afterFilter: afterFilter);
  }

  static ({int totalCount, int filteredCount, int renderedCount})
      summarizeComments(
    List<DanmakuComment> comments,
    DanmakuSettings cfg,
    List<DanmakuFilterRule> rules,
  ) {
    final compiled = _compileRules(rules);
    final hasRules = compiled.isNotEmpty;
    final shift = cfg.timeShiftSec;
    final toSimp = cfg.traditionalToSimplified;
    final blockBottom = cfg.blockBottom;
    final blockTop = cfg.blockTop;
    final blockScroll = cfg.blockScroll;
    final blockColor = cfg.blockColor;

    var afterFilter = 0;
    for (var i = 0; i < comments.length; i++) {
      final c = comments[i];
      final pInfo = parsePAttr(c.p, shiftSec: shift);
      if (pInfo == null) continue;
      if (pInfo.mode == 4 && blockBottom) continue;
      if (pInfo.mode == 5 && blockTop) continue;
      if (pInfo.mode >= 1 && pInfo.mode <= 3 && blockScroll) continue;
      if (blockColor && pInfo.colorRgb != 0xFFFFFF) continue;

      var text = _cleanCommentLine(c.m);
      if (text.isEmpty) continue;
      if (hasRules) {
        if (toSimp) {
          text = TraditionalSimplifiedConverter.toSimplified(text);
        }
        final lower = text.toLowerCase();
        var blocked = false;
        for (var r = 0; r < compiled.length; r++) {
          if (compiled[r].matches(text, lower)) {
            blocked = true;
            break;
          }
        }
        if (blocked) continue;
      }
      afterFilter++;
    }

    final limit = cfg.maxCount.clamp(100, 30000);
    return (
      totalCount: comments.length,
      filteredCount: afterFilter,
      renderedCount: afterFilter > limit ? limit : afterFilter,
    );
  }

  /// Builds render items without applying mode/color/timeShift filters so
  /// toggling those controls in the player applies instantaneously on Canvas.
  static List<DanmakuRenderItem> buildRenderItems(
    List<DanmakuComment> comments, {
    required List<DanmakuFilterRule> rules,
    required bool toSimplified,
    required int maxCount,
  }) {
    final res = _filterAndSample(
      comments: comments,
      timeShiftSec: 0.0,
      toSimplified: toSimplified,
      blockScroll: false,
      blockTop: false,
      blockBottom: false,
      blockColor: false,
      maxCount: maxCount,
      rules: rules,
    );
    return [
      for (var i = 0; i < res.sampled.length; i++)
        DanmakuRenderItem(
          t: res.sampled[i].time,
          m: res.sampled[i].mode,
          c: res.sampled[i].colorRgb,
          s: res.sampled[i].text,
        ),
    ];
  }

  static DanmakuHeatmapData _buildHeatmapFromTimes(
    Float64List times,
    int timeLen,
    double maxTime,
    double? durationHintSec,
    int n,
  ) {
    final duration = (durationHintSec != null &&
            durationHintSec.isFinite &&
            durationHintSec > 1.0)
        ? durationHintSec
        : (maxTime > 1.0 ? maxTime : 1.0);

    if (timeLen == 0) {
      return DanmakuHeatmapData(
        buckets: Float64List(n),
        rawCounts: Uint32List(n),
        maxCount: 0,
        durationSec: duration,
      );
    }

    final counts = Uint32List(n);
    final invDurationScale = n / duration;
    for (var i = 0; i < timeLen; i++) {
      final t = times[i];
      if (t > duration) continue;
      var idx = (t * invDurationScale).floor();
      if (idx < 0) {
        idx = 0;
      } else if (idx >= n) {
        idx = n - 1;
      }
      counts[idx]++;
    }

    var maxCount = 0;
    for (var i = 0; i < n; i++) {
      final c = counts[i];
      if (c > maxCount) maxCount = c;
    }

    final denom = (maxCount > 0 ? maxCount : 1).toDouble();
    final buckets = Float64List(n);
    for (var i = 0; i < n; i++) {
      final prev = (i > 0 ? counts[i - 1] : counts[i]).toDouble();
      final cur = counts[i].toDouble();
      final next = (i + 1 < n ? counts[i + 1] : counts[i]).toDouble();
      final smooth = (prev * 0.2 + cur * 0.6 + next * 0.2) / denom;
      buckets[i] = (smooth * 1000).round() / 1000.0;
    }

    return DanmakuHeatmapData(
      buckets: buckets,
      rawCounts: counts,
      maxCount: maxCount,
      durationSec: duration,
    );
  }

  /// Computes normalized 3-tap smoothed density buckets (`0.0..1.0`) for
  /// `DanmakuHeatmap` using unboxed typed arrays and zero-substring parsing.
  static DanmakuHeatmapData computeHeatmapBuckets(
    List<DanmakuComment> comments, {
    double timeShiftSec = 0.0,
    double? durationHintSec,
    int bucketCount = 120,
  }) {
    final n = bucketCount.clamp(24, 360);
    final times = Float64List(comments.length);
    var timeLen = 0;
    var maxTime = 0.0;

    for (var i = 0; i < comments.length; i++) {
      final comma = comments[i].p.indexOf(',');
      final end = comma >= 0 ? comma : comments[i].p.length;
      final t = _parseDoubleSlice(comments[i].p, 0, end);
      if (t == null) continue;
      final shifted = t + timeShiftSec;
      if (shifted.isFinite && shifted >= 0.0) {
        if (shifted > maxTime) maxTime = shifted;
        times[timeLen++] = shifted;
      }
    }

    return _buildHeatmapFromTimes(
      times,
      timeLen,
      maxTime,
      durationHintSec,
      n,
    );
  }

  /// Exports filter rules as pretty JSON compatible with `moontv-desktop`.
  static String exportFilterRulesJson(List<DanmakuFilterRule> rules) {
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(rules.map((r) => r.toJson()).toList());
  }

  /// Parses imported filter rules from JSON array OR newline plain text
  /// (`#` comments skipped; `/pattern/` >= 3 chars treated as regex).
  static List<({String pattern, bool isRegex, bool enabled, String note})>
      parseImportedFilterRules(String payload) {
    final trimmed = payload.trim();
    if (trimmed.isEmpty) return const [];

    final out = <({String pattern, bool isRegex, bool enabled, String note})>[];
    if (trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final r =
                  DanmakuFilterRule.fromJson(Map<String, dynamic>.from(item));
              final pat = r.pattern.trim();
              if (pat.isEmpty) continue;
              if (r.isRegex) {
                try {
                  RegExp(pat);
                } catch (_) {
                  continue;
                }
              }
              out.add((
                pattern: pat,
                isRegex: r.isRegex,
                enabled: r.enabled,
                note: r.note,
              ));
            }
          }
          return out;
        }
      } catch (_) {
        // Fallback to plain-text parsing.
      }
    }

    for (final rawLine in trimmed.split(_lineSplitRe)) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (line.length >= 3 && line.startsWith('/') && line.endsWith('/')) {
        final pat = line.substring(1, line.length - 1).trim();
        if (pat.isEmpty) continue;
        try {
          RegExp(pat);
          out.add((pattern: pat, isRegex: true, enabled: true, note: ''));
        } catch (_) {
          // Skip invalid regex.
        }
      } else {
        out.add((pattern: line, isRegex: false, enabled: true, note: ''));
      }
    }
    return out;
  }

  static String _decodeBytesAuto(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      final view = bytes is Uint8List
          ? Uint8List.sublistView(bytes, 3)
          : bytes.sublist(3);
      return utf8.decode(view, allowMalformed: true);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final unitCount = (bytes.length - 2) >> 1;
      final codeUnits = Uint16List(unitCount);
      for (var i = 0; i < unitCount; i++) {
        final off = 2 + i * 2;
        codeUnits[i] = bytes[off] | (bytes[off + 1] << 8);
      }
      return String.fromCharCodes(codeUnits);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final unitCount = (bytes.length - 2) >> 1;
      final codeUnits = Uint16List(unitCount);
      for (var i = 0; i < unitCount; i++) {
        final off = 2 + i * 2;
        codeUnits[i] = (bytes[off] << 8) | bytes[off + 1];
      }
      return String.fromCharCodes(codeUnits);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static int _fnv1a64(String input) {
    var hash = 0x811c9dc5;
    for (var i = 0; i < input.length; i++) {
      hash ^= input.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash.abs();
  }

  static String formatError(Object error) {
    if (error is DioException) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return '弹幕接口请求超时';
      }
      final status = error.response?.statusCode;
      if (status != null) {
        return '弹幕接口返回异常 (HTTP $status)';
      }
      return '弹幕网络连接失败';
    }
    return error.toString().replaceFirst('FormatException: ', '');
  }
}
