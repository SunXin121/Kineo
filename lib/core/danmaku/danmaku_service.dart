import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import '../utils/traditional_simplified.dart';
import 'danmaku_matcher.dart';
import 'danmaku_models.dart';

class _CompiledFilterRule {
  const _CompiledFilterRule({
    this.substringLower,
    this.regex,
  });

  final String? substringLower;
  final RegExp? regex;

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

/// Complete Danmaku service ported from `moontv-desktop` (`src-tauri/src/danmaku.rs`
/// & `src/lib/danmakuService.ts`):
/// - Built-in & custom DanDanPlay v2 REST APIs
/// - Dual XML/JSON comment parser + local XML file/text import
/// - Filter rules (substring + RegExp) + Traditional-to-Simplified conversion
/// - Uniform stride sampling + 3-tap smoothed density heatmap
/// - 2-tier caching (2-episode in-memory LRU + 24h disk cache)
/// - 3-stage auto-match pipeline with per-media selection memory
/// - Background next-episode preloading
class DanmakuService {
  DanmakuService({
    required this.storage,
    HttpClient? httpClient,
  }) : _http = httpClient ?? HttpClient();

  static const int _memEpisodeCacheCap = 2;
  static const Duration _remoteTimeout = Duration(seconds: 45);

  static final RegExp _xmlEntryRe = RegExp(
    r'''<d\s+[^>]*p=(?:"([^"]+)"|'([^']+)')[^>]*>(?:<!\[CDATA\[([\s\S]*?)\]\]>|([^<]*))</d>''',
    dotAll: true,
  );

  final StorageService storage;
  final HttpClient _http;
  final LinkedHashMap<int, List<DanmakuComment>> _memCache = LinkedHashMap();

  void clearMemoryCache() {
    _memCache.clear();
  }

  /// Resolves the active DanDanPlay v2 base URL matching `moontv-desktop`'s
  /// exact path-segment token rules.
  static String resolveBaseUrl(DanmakuSettings cfg) {
    if (cfg.sourceType == 'builtin') {
      return builtinDanmakuApiBase;
    }
    var base = cfg.apiBase.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      base = 'http://localhost:9321';
    }
    final token = cfg.apiToken.trim();
    if (token.isNotEmpty &&
        token != builtinDanmakuApiToken &&
        !base.endsWith('/$token')) {
      return '$base/$token';
    }
    return base;
  }

  DanmakuSettings get _effectiveSettings =>
      storage.isInitialized ? storage.getDanmakuSettings() : DanmakuSettings.defaults;

  Future<List<DanmakuAnime>> searchAnime(
    String keyword, {
    DanmakuSettings? settingsOverride,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final cfg = settingsOverride ?? _effectiveSettings;
    final base = resolveBaseUrl(cfg);
    final url =
        '$base/api/v2/search/anime?keyword=${Uri.encodeQueryComponent(kw)}';
    final data = await _http.getJson(url, receiveTimeout: _remoteTimeout);
    if (data is! Map) return const [];
    final rawList = data['animes'];
    if (rawList is! List) return const [];
    final out = <DanmakuAnime>[];
    for (final item in rawList) {
      if (item is Map) {
        final parsed = DanmakuAnime.fromJson(Map<String, dynamic>.from(item));
        if (parsed.animeId != 0 && parsed.animeTitle.trim().isNotEmpty) {
          out.add(parsed);
        }
      }
    }
    return out;
  }

  Future<List<DanmakuMatchItem>> matchByFileName(
    String fileName, {
    DanmakuSettings? settingsOverride,
  }) async {
    final trimmed = fileName.trim();
    if (trimmed.isEmpty) return const [];
    final cfg = settingsOverride ?? _effectiveSettings;
    final base = resolveBaseUrl(cfg);
    final url = '$base/api/v2/match';
    final data = await _http.postJson(
      url,
      data: {'fileName': trimmed},
      receiveTimeout: _remoteTimeout,
    );
    if (data is! Map) return const [];
    final rawList = data['matches'];
    if (rawList is! List) return const [];
    final out = <DanmakuMatchItem>[];
    for (final item in rawList) {
      if (item is Map) {
        final parsed =
            DanmakuMatchItem.fromJson(Map<String, dynamic>.from(item));
        if (parsed.episodeId != 0) {
          out.add(parsed);
        }
      }
    }
    return out;
  }

  Future<({String animeTitle, List<DanmakuEpisode> episodes})> getEpisodes(
    int animeId, {
    DanmakuSettings? settingsOverride,
  }) async {
    if (animeId <= 0) {
      return (animeTitle: '', episodes: const <DanmakuEpisode>[]);
    }
    final cfg = settingsOverride ?? _effectiveSettings;
    final base = resolveBaseUrl(cfg);
    final url = '$base/api/v2/bangumi/$animeId';
    final data = await _http.getJson(url, receiveTimeout: _remoteTimeout);
    if (data is! Map) {
      return (animeTitle: '', episodes: const <DanmakuEpisode>[]);
    }
    final bangumi = data['bangumi'] is Map
        ? Map<String, dynamic>.from(data['bangumi'] as Map)
        : Map<String, dynamic>.from(data);
    final animeTitle = (bangumi['animeTitle'] ?? '').toString();
    final rawEps = bangumi['episodes'];
    final episodes = <DanmakuEpisode>[];
    if (rawEps is List) {
      for (final item in rawEps) {
        if (item is Map) {
          final parsed =
              DanmakuEpisode.fromJson(Map<String, dynamic>.from(item));
          if (parsed.episodeId != 0) {
            episodes.add(parsed);
          }
        }
      }
    }
    return (animeTitle: animeTitle, episodes: episodes);
  }

  Future<String> testConnection(DanmakuSettings cfg) async {
    final results = await searchAnime('三体', settingsOverride: cfg);
    return '弹幕源连接正常（测试搜索返回 ${results.length} 条结果）';
  }

  Future<({List<DanmakuComment> comments, bool fromCache})> _fetchRawComments(
    int episodeId, {
    bool forceRefresh = false,
    DanmakuSettings? settingsOverride,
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
      // Negative IDs are local XML imports; cannot re-fetch remotely.
      return (comments: const <DanmakuComment>[], fromCache: true);
    }

    final cfg = settingsOverride ?? _effectiveSettings;
    final base = resolveBaseUrl(cfg);
    final url = '$base/api/v2/comment/$episodeId?format=xml';
    final text = await _http.getText(
      url,
      headers: const {'Accept': 'application/xml, text/xml, application/json'},
      receiveTimeout: _remoteTimeout,
    );

    final comments = parseCommentsPayload(text);
    if (comments.isNotEmpty) {
      _putMemCache(episodeId, comments);
      if (storage.isInitialized) {
        await storage.writeDanmakuCache(episodeId, comments);
      }
    }
    return (comments: comments, fromCache: false);
  }

  void _putMemCache(int episodeId, List<DanmakuComment> comments) {
    _memCache.remove(episodeId);
    _memCache[episodeId] = comments;
    while (_memCache.length > _memEpisodeCacheCap) {
      _memCache.remove(_memCache.keys.first);
    }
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
  }) async {
    final cfg = settingsOverride ?? _effectiveSettings;
    final rules =
        storage.isInitialized ? storage.getDanmakuFilters() : const <DanmakuFilterRule>[];
    final fetched = await _fetchRawComments(
      episodeId,
      forceRefresh: forceRefresh,
      settingsOverride: cfg,
    );

    final summary = summarizeComments(fetched.comments, cfg, rules);
    final renderItems = buildRenderItems(
      fetched.comments,
      rules: rules,
      toSimplified: cfg.traditionalToSimplified,
      maxCount: cfg.maxCount,
    );
    final heatmap = computeHeatmapBuckets(
      fetched.comments,
      timeShiftSec: cfg.timeShiftSec,
      durationHintSec: durationHintSec,
      bucketCount: 120,
    );

    if (storage.isInitialized &&
        mediaKey != null &&
        mediaKey.trim().isNotEmpty &&
        animeId != null &&
        animeId > 0) {
      await storage.saveDanmakuMemory(
        DanmakuMemoryRecord(
          mediaKey: mediaKey.trim(),
          animeId: animeId,
          animeTitle: animeTitle,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }

    return DanmakuLoadResult(
      info: DanmakuLoadedInfo(
        episodeId: episodeId,
        animeId: animeId,
        animeTitle: animeTitle,
        episodeTitle: episodeTitle,
        totalCount: summary.totalCount,
        filteredCount: summary.filteredCount,
        renderedCount: summary.renderedCount,
        fromCache: fetched.fromCache,
      ),
      items: renderItems,
      heatmap: heatmap,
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
        (storage.isInitialized ? await storage.readDanmakuCache(episodeId) : null);
    if (comments == null) return null;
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
      xmlText = _decodeBytesAuto(bytes);
      final name = file.uri.pathSegments.isNotEmpty
          ? file.uri.pathSegments.last
          : '本地弹幕';
      defaultLabel = name.replaceFirst(RegExp(r'\.xml$', caseSensitive: false), '');
    } else if (rawXml != null && rawXml.trim().isNotEmpty) {
      xmlText = rawXml;
    } else {
      throw const FormatException('请提供有效的本地 XML 文件或弹幕 XML 内容');
    }

    final comments = parseXmlDanmaku(xmlText);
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
    final rules =
        storage.isInitialized ? storage.getDanmakuFilters() : const <DanmakuFilterRule>[];
    final summary = summarizeComments(comments, cfg, rules);
    final renderItems = buildRenderItems(
      comments,
      rules: rules,
      toSimplified: cfg.traditionalToSimplified,
      maxCount: cfg.maxCount,
    );
    final heatmap = computeHeatmapBuckets(
      comments,
      timeShiftSec: cfg.timeShiftSec,
      durationHintSec: durationHintSec,
      bucketCount: 120,
    );

    return DanmakuLoadResult(
      info: DanmakuLoadedInfo(
        episodeId: syntheticId,
        animeId: null,
        animeTitle: '本地 XML',
        episodeTitle: epTitle,
        totalCount: summary.totalCount,
        filteredCount: summary.filteredCount,
        renderedCount: summary.renderedCount,
        fromCache: false,
      ),
      items: renderItems,
      heatmap: heatmap,
    );
  }

  /// Canonical 3-stage auto-match pipeline ported from `moontv-desktop`:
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
    bool Function()? isStale,
    DanmakuSettings? settingsOverride,
  }) async {
    bool cancelled() => isStale?.call() ?? false;
    final cfg = settingsOverride ?? _effectiveSettings;

    // Stage 1: Remembered anime selection
    if (storage.isInitialized && mediaKey != null && mediaKey.trim().isNotEmpty) {
      final memory = storage.getDanmakuMemory(mediaKey.trim());
      if (memory != null && memory.animeId > 0) {
        try {
          final epResp = await getEpisodes(
            memory.animeId,
            settingsOverride: cfg,
          );
          if (cancelled()) {
            return const DanmakuAutoMatchOutcome(kind: DanmakuAutoMatchKind.empty);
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
    for (final name in candidates) {
      if (cancelled()) {
        return const DanmakuAutoMatchOutcome(kind: DanmakuAutoMatchKind.empty);
      }
      try {
        final matches = await matchByFileName(name, settingsOverride: cfg);
        if (cancelled()) {
          return const DanmakuAutoMatchOutcome(kind: DanmakuAutoMatchKind.empty);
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

    try {
      final animes = await searchAnime(query, settingsOverride: cfg);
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
      final epResp = await getEpisodes(
        targetAnime.animeId,
        settingsOverride: cfg,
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
      return DanmakuAutoMatchOutcome(
        kind: DanmakuAutoMatchKind.empty,
        message: '自动匹配失败：${formatError(e)}',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Parsers, Filter Engine, Heatmap & Import/Export Helpers
  // ---------------------------------------------------------------------------

  static List<DanmakuComment> parseCommentsPayload(String text) {
    final trimmed = text.trimLeft();
    if (trimmed.isEmpty) return const [];
    if (trimmed.startsWith('{')) {
      try {
        final decoded = HttpClient.decodeLenientJson(trimmed);
        if (decoded is Map && decoded['comments'] is List) {
          final out = <DanmakuComment>[];
          for (final item in decoded['comments'] as List) {
            if (item is Map) {
              final c =
                  DanmakuComment.fromJson(Map<String, dynamic>.from(item));
              if (c.p.isNotEmpty && c.m.trim().isNotEmpty) {
                out.add(c);
              }
            }
          }
          return out;
        }
      } catch (_) {
        // Fall through to XML parser.
      }
    }
    return parseXmlDanmaku(text);
  }

  static List<DanmakuComment> parseXmlDanmaku(String xml) {
    final out = <DanmakuComment>[];
    for (final m in _xmlEntryRe.allMatches(xml)) {
      final p = (m.group(1) ?? m.group(2) ?? '').trim();
      if (p.isEmpty) continue;
      final cdata = m.group(3);
      final plain = m.group(4);
      final rawMsg = cdata ?? _unescapeXml(plain ?? '');
      final msg = rawMsg.trim();
      if (msg.isEmpty) continue;
      final parts = p.split(',');
      final cid = parts.length > 7 ? (int.tryParse(parts[7].trim()) ?? 0) : 0;
      out.add(DanmakuComment(p: p, m: msg, cid: cid));
    }
    return out;
  }

  static String _unescapeXml(String input) {
    return input
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
  }

  /// Parses DanDanPlay 4-field (`time,mode,color,userId`) and Bilibili 8-field
  /// (`time,mode,size,color,ts,pool,userHash,dmid`) `p` attribute strings.
  static ({double time, int mode, int colorRgb})? parsePAttr(
    String p, {
    double shiftSec = 0.0,
  }) {
    final parts = p.split(',');
    if (parts.length < 4) return null;
    final rawTime = double.tryParse(parts[0].trim());
    if (rawTime == null) return null;
    final time = rawTime + shiftSec;
    if (!time.isFinite || time < 0.0) return null;

    final mode = int.tryParse(parts[1].trim()) ?? 1;
    int colorRgb = 0xFFFFFF;
    if (parts.length >= 5) {
      colorRgb = int.tryParse(parts[3].trim()) ?? 0xFFFFFF;
    } else {
      final f2 = int.tryParse(parts[2].trim());
      final f3 = int.tryParse(parts[3].trim());
      if (f2 != null && f2 > 100) {
        colorRgb = f2;
      } else if (f3 != null) {
        colorRgb = f3;
      }
    }
    return (time: time, mode: mode, colorRgb: colorRgb & 0x00FFFFFF);
  }

  static List<_CompiledFilterRule> _compileRules(List<DanmakuFilterRule> rules) {
    final out = <_CompiledFilterRule>[];
    for (final r in rules) {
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
    final parsed = <_ParsedComment>[];

    for (final c in comments) {
      final pInfo = parsePAttr(c.p, shiftSec: timeShiftSec);
      if (pInfo == null) continue;
      var text = c.m.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
      if (text.isEmpty) continue;
      if (toSimplified) {
        text = TraditionalSimplifiedConverter.toSimplified(text);
      }
      if (pInfo.mode == 4 && blockBottom) continue;
      if (pInfo.mode == 5 && blockTop) continue;
      if (pInfo.mode >= 1 && pInfo.mode <= 3 && blockScroll) continue;
      if (blockColor && pInfo.colorRgb != 0xFFFFFF) continue;

      if (compiled.isNotEmpty) {
        final lower = text.toLowerCase();
        var blocked = false;
        for (final rule in compiled) {
          if (rule.matches(text, lower)) {
            blocked = true;
            break;
          }
        }
        if (blocked) continue;
      }

      parsed.add(
        _ParsedComment(
          time: pInfo.time,
          mode: pInfo.mode,
          colorRgb: pInfo.colorRgb,
          text: text,
        ),
      );
    }

    parsed.sort((a, b) => a.time.compareTo(b.time));
    final afterFilter = parsed.length;
    final limit = maxCount.clamp(100, 30000);
    if (parsed.length > limit) {
      final step = parsed.length / limit;
      final sampled = <_ParsedComment>[];
      for (var i = 0; i < limit; i++) {
        final idx = (i * step).floor();
        if (idx < parsed.length) {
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
    final res = _filterAndSample(
      comments: comments,
      timeShiftSec: cfg.timeShiftSec,
      toSimplified: cfg.traditionalToSimplified,
      blockScroll: cfg.blockScroll,
      blockTop: cfg.blockTop,
      blockBottom: cfg.blockBottom,
      blockColor: cfg.blockColor,
      maxCount: cfg.maxCount,
      rules: rules,
    );
    return (
      totalCount: comments.length,
      filteredCount: res.afterFilter,
      renderedCount: res.sampled.length,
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
      for (final pc in res.sampled)
        DanmakuRenderItem(
          t: pc.time,
          m: pc.mode,
          c: pc.colorRgb,
          s: pc.text,
        ),
    ];
  }

  /// Computes normalized 3-tap smoothed density buckets (`0.0..1.0`) for
  /// `DanmakuHeatmap`.
  static DanmakuHeatmapData computeHeatmapBuckets(
    List<DanmakuComment> comments, {
    double timeShiftSec = 0.0,
    double? durationHintSec,
    int bucketCount = 120,
  }) {
    final n = bucketCount.clamp(24, 360);
    final times = <double>[];
    var maxTime = 0.0;
    for (final c in comments) {
      final comma = c.p.indexOf(',');
      final first = comma >= 0 ? c.p.substring(0, comma) : c.p;
      final t = double.tryParse(first.trim());
      if (t == null) continue;
      final shifted = t + timeShiftSec;
      if (shifted.isFinite && shifted >= 0.0) {
        if (shifted > maxTime) maxTime = shifted;
        times.add(shifted);
      }
    }

    final duration =
        (durationHintSec != null && durationHintSec.isFinite && durationHintSec > 1.0)
            ? durationHintSec
            : (maxTime > 1.0 ? maxTime : 1.0);

    if (times.isEmpty) {
      return DanmakuHeatmapData(
        buckets: List<double>.filled(n, 0.0),
        rawCounts: List<int>.filled(n, 0),
        maxCount: 0,
        durationSec: duration,
      );
    }

    final counts = List<int>.filled(n, 0);
    for (final t in times) {
      if (t > duration) continue;
      final idx = ((t / duration) * n).floor().clamp(0, n - 1);
      counts[idx]++;
    }

    var maxCount = 0;
    for (final c in counts) {
      if (c > maxCount) maxCount = c;
    }
    final denom = (maxCount > 0 ? maxCount : 1).toDouble();
    final buckets = List<double>.filled(n, 0.0);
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

  /// Exports filter rules as pretty JSON compatible with `moontv-desktop`.
  static String exportFilterRulesJson(List<DanmakuFilterRule> rules) {
    final encoder = const JsonEncoder.withIndent('  ');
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

    for (final rawLine in trimmed.split(RegExp(r'\r?\n'))) {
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
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final codeUnits = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        codeUnits.add(bytes[i] | (bytes[i + 1] << 8));
      }
      return String.fromCharCodes(codeUnits);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final codeUnits = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        codeUnits.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(codeUnits);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static int _fnv1a64(String input) {
    var hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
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
