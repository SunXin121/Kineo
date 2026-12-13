import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

import '../models/playback_models.dart';
import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../storage/storage_service.dart';
import 'cms_source_engine.dart';
import 'douban_discovery_engine.dart';
import 'pan_site_engine.dart';

/// Metadata for a discovered site exposing a Short Drama (短剧) category.
class DuanjuSourceInfo {
  const DuanjuSourceInfo({
    required this.siteKey,
    required this.siteName,
    required this.siteType,
    required this.typeId,
    required this.typeName,
    this.subCategories = const [],
  });

  final String siteKey;
  final String siteName;
  final SiteType siteType;
  final String typeId;
  final String typeName;
  final List<VodCategory> subCategories;

  bool get isPanSite => siteType == SiteType.panHtml;

  Map<String, dynamic> toJson() => {
        'siteKey': siteKey,
        'siteName': siteName,
        'siteType': siteType.toJsonValue(),
        'typeId': typeId,
        'typeName': typeName,
        if (subCategories.isNotEmpty)
          'subCategories': subCategories.map((c) => c.toJson()).toList(),
      };

  factory DuanjuSourceInfo.fromJson(Map<String, dynamic> json) {
    final subs = <VodCategory>[];
    if (json['subCategories'] is List) {
      for (final item in json['subCategories'] as List) {
        if (item is Map) {
          subs.add(VodCategory.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return DuanjuSourceInfo(
      siteKey: (json['siteKey'] ?? '').toString(),
      siteName: (json['siteName'] ?? '').toString(),
      siteType: SiteType.fromJsonValue(json['siteType']?.toString()),
      typeId: (json['typeId'] ?? '').toString(),
      typeName: (json['typeName'] ?? '').toString(),
      subCategories: subs,
    );
  }
}

/// Short Drama (短剧) auto-discovery and aggregation engine.
/// Probes enabled CMS and Pan HTML sites concurrently to discover short-drama
/// categories, caches discovered sources locally, and aggregates deduplicated
/// recommendations + paginated feeds.
class DuanjuEngine {
  DuanjuEngine({
    required this.storage,
    required this.cmsEngine,
    required this.panSiteEngine,
  });

  final StorageService storage;
  final CmsSourceEngine cmsEngine;
  final PanSiteEngine panSiteEngine;

  List<DuanjuSourceInfo>? _memDetected;
  Future<List<DuanjuSourceInfo>>? _inFlightDetect;

  static final RegExp _normTitleStripRe =
      RegExp(r'[\s\-_·•《》【】\[\]\(\)（）]+');

  static const List<String> _duanjuKeywords = [
    '短剧',
    '短视频',
    '微短剧',
    '爽剧',
    '微剧',
    '竖屏剧',
    '热剧',
  ];

  static const List<String> _explicitVodDuanjuMarkers = [
    '短剧',
    '微短剧',
    '竖屏剧',
    '竖屏短剧',
    '爽剧',
    '全集短剧',
  ];

  static const List<String> _nonDuanjuCategoryMarkers = [
    '电影',
    '动作片',
    '喜剧片',
    '爱情片',
    '科幻片',
    '恐怖片',
    '剧情片',
    '战争片',
    '记录片',
    '纪录片',
    '动画片',
    '悬疑片',
    '犯罪片',
    '奇幻片',
    '灾难片',
    '惊悚片',
    '理论片',
    '伦理片',
    '电视剧',
    '连续剧',
    '国产剧',
    '大陆剧',
    '内地剧',
    '欧美剧',
    '美剧',
    '韩剧',
    '韩国剧',
    '日剧',
    '日本剧',
    '港剧',
    '香港剧',
    '台剧',
    '台湾剧',
    '泰剧',
    '泰国剧',
    '海外剧',
    '日韩剧',
    '港台剧',
    '综艺',
    '动漫',
    '动画',
    '番剧',
    '少儿',
    '纪录',
    '体育',
    '赛事',
    '伦理',
    '福利',
    '解说',
    '预告',
    '演唱会',
    '音乐',
  ];

  static bool isDuanjuCategoryName(String typeName) {
    final lower = typeName.trim().toLowerCase();
    if (lower.isEmpty) return false;
    return _duanjuKeywords.any(lower.contains);
  }

  static bool isLikelyNonDuanjuCategoryName(String typeName) {
    final lower = typeName.trim().toLowerCase();
    if (lower.isEmpty || isDuanjuCategoryName(lower)) return false;
    return _nonDuanjuCategoryMarkers.any(lower.contains);
  }

  /// Heuristic identifying whether [item] is a Short Drama (短剧) based on its
  /// category name or explicit short-drama markers in title / remarks.
  static bool isDuanjuVod(VodItem item) {
    if (isDuanjuCategoryName(item.typeName)) return true;
    final title = item.title.trim().toLowerCase();
    final remarks = item.remarks.trim().toLowerCase();
    for (final marker in _explicitVodDuanjuMarkers) {
      if (title.contains(marker) || remarks.contains(marker)) {
        return true;
      }
    }
    return false;
  }

  /// Returns true when a remote search result [item] from [source] should be
  /// kept in Short Drama search results (keeps explicit short-drama matches,
  /// matching source categories, dedicated short-drama sites, and untyped Pan
  /// HTML cards while excluding movie/TV/variety/anime results on mixed sites).
  static bool isDuanjuSearchMatch(VodItem item, DuanjuSourceInfo source) {
    if (isDuanjuVod(item)) return true;

    final itemType = item.typeName.trim().toLowerCase();
    if (itemType.isNotEmpty) {
      if (source.typeName.trim().toLowerCase() == itemType) return true;
      for (final sub in source.subCategories) {
        if (sub.typeName.trim().toLowerCase() == itemType) return true;
      }
    }

    if (isDuanjuCategoryName(source.siteName)) {
      return !isLikelyNonDuanjuCategoryName(item.typeName);
    }

    if (itemType.isEmpty) {
      return true;
    }

    return !isLikelyNonDuanjuCategoryName(item.typeName);
  }

  static int _duanjuMatchScore(
    VodItem item,
    DuanjuSourceInfo source,
    String lowerKeyword,
  ) {
    var score = 0;
    if (isDuanjuVod(item)) {
      score += 40;
    } else if (item.typeName.trim().isNotEmpty &&
        (item.typeName.trim().toLowerCase() ==
                source.typeName.trim().toLowerCase() ||
            source.subCategories.any(
              (c) =>
                  c.typeName.trim().toLowerCase() ==
                  item.typeName.trim().toLowerCase(),
            ))) {
      score += 35;
    } else if (isDuanjuCategoryName(source.siteName)) {
      score += 25;
    }

    final titleLower = item.title.trim().toLowerCase();
    if (titleLower == lowerKeyword) {
      score += 30;
    } else if (titleLower.startsWith(lowerKeyword)) {
      score += 20;
    } else if (titleLower.contains(lowerKeyword)) {
      score += 12;
    }
    if (item.posterUrl.trim().isNotEmpty) {
      score += 4;
    }
    return score;
  }

  /// Auto-detects enabled sites in [sites] that expose a short-drama category.
  /// Reuses persisted cache when available unless [forceRefresh] is true.
  /// When [allowNetworkProbe] is false, only checks cached sources and local
  /// home snapshots without firing live HTTP requests (safe for cold-boot UI).
  Future<List<DuanjuSourceInfo>> detectSources(
    List<SiteConfig> sites, {
    bool forceRefresh = false,
    bool allowNetworkProbe = true,
    int concurrency = 6,
    Duration perSiteTimeout = const Duration(seconds: 6),
  }) async {
    final enabledSites = sites
        .where(
          (s) => s.enabled && !DoubanDiscoveryEngine.isDoubanSiteKey(s.key),
        )
        .toList();
    if (enabledSites.isEmpty) {
      _memDetected = const [];
      return const [];
    }

    final enabledByKey = {for (final s in enabledSites) s.key: s};

    if (!forceRefresh) {
      final cached = _readCachedSources(enabledByKey);
      if (cached != null) {
        _memDetected = cached;
        return cached;
      }
      if (allowNetworkProbe && _inFlightDetect != null) {
        return _inFlightDetect!;
      }
    }

    Future<List<DuanjuSourceInfo>> runProbe() async {
      final detected = <DuanjuSourceInfo>[];
      var cursor = 0;

      Future<void> worker() async {
        while (true) {
          final idx = cursor++;
          if (idx >= enabledSites.length) return;
          final site = enabledSites[idx];
          final found = await _probeSingleSite(
            site,
            forceRefresh: forceRefresh,
            allowNetworkProbe: allowNetworkProbe,
            timeout: perSiteTimeout,
          );
          if (found != null) {
            detected.add(found);
          }
        }
      }

      final workerCount = min(concurrency.clamp(1, 8), enabledSites.length);
      await Future.wait(List.generate(workerCount, (_) => worker()));

      // Preserve user's site ordering.
      final orderIndex = {
        for (var i = 0; i < enabledSites.length; i++) enabledSites[i].key: i,
      };
      detected.sort(
        (a, b) => (orderIndex[a.siteKey] ?? 9999)
            .compareTo(orderIndex[b.siteKey] ?? 9999),
      );

      final result = List<DuanjuSourceInfo>.unmodifiable(detected);
      if (allowNetworkProbe || detected.isNotEmpty) {
        _memDetected = result;
        if (storage.isInitialized) {
          await storage.saveDuanjuSourcesCacheRaw(
            jsonEncode(detected.map((d) => d.toJson()).toList()),
          );
        }
      }
      return result;
    }

    if (!forceRefresh && allowNetworkProbe) {
      late final Future<List<DuanjuSourceInfo>> task;
      task = runProbe().whenComplete(() {
        if (identical(_inFlightDetect, task)) {
          _inFlightDetect = null;
        }
      });
      _inFlightDetect = task;
      return task;
    }
    return runProbe();
  }

  /// Fetches aggregated, title-deduplicated short-drama recommendations from
  /// the top [maxSources] detected sources.
  Future<List<VodItem>> fetchRecommends(
    List<SiteConfig> sites, {
    int limit = 24,
    int maxSources = 4,
    bool forceRefresh = false,
    bool allowNetworkProbe = true,
  }) async {
    final sources = await detectSources(
      sites,
      forceRefresh: forceRefresh,
      allowNetworkProbe: allowNetworkProbe,
    );
    if (sources.isEmpty) return const [];

    final siteMap = {for (final s in sites) s.key: s};
    final top = sources.take(maxSources).toList();

    final pages = await Future.wait(
      top.map((src) async {
        final site = siteMap[src.siteKey];
        if (site == null) return const <VodItem>[];
        try {
          return await fetchPage(site, src.typeId, page: 1)
              .timeout(const Duration(seconds: 8));
        } catch (_) {
          return const <VodItem>[];
        }
      }),
    );

    final out = <VodItem>[];
    final indexByTitle = <String, int>{};

    for (final list in pages) {
      for (final item in list) {
        final normTitle = _normalizeDuanjuTitle(item.title);
        if (normTitle.isEmpty) continue;
        final existingIdx = indexByTitle[normTitle];
        if (existingIdx == null) {
          indexByTitle[normTitle] = out.length;
          out.add(item);
          if (out.length >= limit) return out;
        } else if (out[existingIdx].posterUrl.isEmpty &&
            item.posterUrl.isNotEmpty) {
          out[existingIdx] = item;
        }
      }
    }
    return out;
  }

  Future<List<VodItem>> fetchPage(
    SiteConfig site,
    String typeId, {
    int page = 1,
  }) {
    if (site.type == SiteType.panHtml) {
      return panSiteEngine.fetchCategory(site, typeId, page: page);
    }
    return cmsEngine.fetchCategory(site, typeId, page: page);
  }

  /// Concurrently searches the discovered short-drama [sources] for [keyword]
  /// and streams per-source [SearchChunk]s as each site responds.
  Stream<SearchChunk> searchSources(
    List<SiteConfig> sites,
    List<DuanjuSourceInfo> sources,
    String keyword, {
    int concurrency = 4,
    Duration perSiteTimeout = const Duration(seconds: 10),
  }) {
    final kw = keyword.trim();
    if (kw.isEmpty || sources.isEmpty) {
      return const Stream<SearchChunk>.empty();
    }

    final siteByKey = <String, SiteConfig>{
      for (final s in sites)
        if (s.enabled &&
            s.searchable &&
            !DoubanDiscoveryEngine.isDoubanSiteKey(s.key))
          s.key: s,
    };

    final targets = <({SiteConfig site, DuanjuSourceInfo source})>[];
    final seenKeys = <String>{};
    for (final src in sources) {
      if (!seenKeys.add(src.siteKey)) continue;
      final site = siteByKey[src.siteKey];
      if (site != null) {
        targets.add((site: site, source: src));
      }
    }

    if (targets.isEmpty) {
      return const Stream<SearchChunk>.empty();
    }

    final controller = StreamController<SearchChunk>();
    final cancelToken = CancelToken();
    var cancelled = false;
    controller.onCancel = () {
      cancelled = true;
      if (!cancelToken.isCancelled) {
        cancelToken.cancel('duanju_search_cancelled');
      }
    };

    () async {
      final lowerKw = kw.toLowerCase();
      var cursor = 0;
      final workerCount = min(concurrency.clamp(1, 6), targets.length);

      Future<void> worker() async {
        while (!cancelled) {
          final idx = cursor++;
          if (idx >= targets.length) return;
          final target = targets[idx];
          final site = target.site;
          final src = target.source;
          try {
            final rawItems = await (site.type == SiteType.panHtml
                    ? panSiteEngine.searchCancelable(
                        site,
                        kw,
                        cancelToken: cancelToken,
                      )
                    : cmsEngine.searchCancelable(
                        site,
                        kw,
                        cancelToken: cancelToken,
                      ))
                .timeout(perSiteTimeout);

            final seenVodKeys = <String>{};
            final matched = <VodItem>[];
            for (final item in rawItems) {
              if (!isDuanjuSearchMatch(item, src)) continue;
              if (seenVodKeys.add(item.vodKey)) {
                matched.add(item);
              }
            }
            matched.sort(
              (a, b) => _duanjuMatchScore(b, src, lowerKw)
                  .compareTo(_duanjuMatchScore(a, src, lowerKw)),
            );

            if (!cancelled && !controller.isClosed) {
              controller.add(
                SearchChunk(
                  siteKey: site.key,
                  siteName: site.name,
                  isPanSite: site.type == SiteType.panHtml,
                  items: matched,
                  completed: false,
                ),
              );
            }
          } catch (e) {
            if (!cancelled && !controller.isClosed) {
              controller.add(
                SearchChunk(
                  siteKey: site.key,
                  siteName: site.name,
                  isPanSite: site.type == SiteType.panHtml,
                  items: const [],
                  completed: false,
                  error: e.toString(),
                ),
              );
            }
          }
        }
      }

      await Future.wait(List.generate(workerCount, (_) => worker()));

      if (!cancelled && !controller.isClosed) {
        controller.add(
          const SearchChunk(
            siteKey: '',
            siteName: '',
            isPanSite: false,
            items: [],
            completed: true,
          ),
        );
        await controller.close();
      }
    }();

    return controller.stream;
  }

  void invalidateCache() {
    _memDetected = null;
  }

  List<DuanjuSourceInfo>? _readCachedSources(
    Map<String, SiteConfig> enabledByKey,
  ) {
    if (_memDetected != null) {
      final valid = _memDetected!
          .where((d) => enabledByKey.containsKey(d.siteKey) && d.typeId.isNotEmpty)
          .toList();
      if (valid.isNotEmpty) return valid;
    }

    if (!storage.isInitialized) return null;
    final raw = storage.getDuanjuSourcesCacheRaw();
    if (raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final parsed = decoded
          .whereType<Map>()
          .map((e) => DuanjuSourceInfo.fromJson(Map<String, dynamic>.from(e)))
          .where((d) => enabledByKey.containsKey(d.siteKey) && d.typeId.isNotEmpty)
          .toList();
      return parsed.isEmpty ? null : parsed;
    } catch (_) {
      return null;
    }
  }

  Future<DuanjuSourceInfo?> _probeSingleSite(
    SiteConfig site, {
    required bool forceRefresh,
    required bool allowNetworkProbe,
    required Duration timeout,
  }) async {
    List<VodCategory> categories = const [];

    if (!forceRefresh && storage.isInitialized) {
      try {
        final snap = await storage.readHomeSnapshot(site.key);
        if (snap != null && snap.categories.isNotEmpty) {
          categories = snap.categories;
        }
      } catch (_) {}
    }

    if (categories.isEmpty && allowNetworkProbe) {
      try {
        final home = site.type == SiteType.panHtml
            ? await panSiteEngine.fetchHome(site).timeout(timeout)
            : await cmsEngine.fetchHome(site).timeout(timeout);
        categories = home.categories;
      } catch (_) {
        return null;
      }
    }

    if (categories.isEmpty) return null;

    VodCategory? primary;
    for (final c in categories) {
      if (isDuanjuCategoryName(c.typeName)) {
        // Prefer exact/concise primary category like "短剧" or "热门短剧".
        if (primary == null ||
            c.typeName.trim() == '短剧' ||
            (c.typeName.length < primary.typeName.length &&
                primary.typeName.trim() != '短剧')) {
          primary = c;
        }
      }
    }
    if (primary == null || primary.typeId.isEmpty) return null;

    final subs = categories
        .where((c) => c.typeId != primary!.typeId && isDuanjuCategoryName(c.typeName))
        .toList();

    return DuanjuSourceInfo(
      siteKey: site.key,
      siteName: site.name,
      siteType: site.type,
      typeId: primary.typeId,
      typeName: primary.typeName,
      subCategories: subs,
    );
  }

  static String _normalizeDuanjuTitle(String raw) {
    return raw.trim().toLowerCase().replaceAll(_normTitleStripRe, '');
  }
}
