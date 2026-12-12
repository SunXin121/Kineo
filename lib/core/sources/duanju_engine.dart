import 'dart:async';
import 'dart:convert';
import 'dart:math';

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

  static bool isDuanjuCategoryName(String typeName) {
    final lower = typeName.trim().toLowerCase();
    if (lower.isEmpty) return false;
    return _duanjuKeywords.any(lower.contains);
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
