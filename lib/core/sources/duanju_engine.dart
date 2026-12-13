import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';

import '../models/playback_models.dart';
import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../storage/storage_service.dart';
import 'cms_source_engine.dart';
import 'douban_discovery_engine.dart';
import 'pan_site_engine.dart';

/// Dedicated Short Drama (短剧源) engine operating strictly on user-configured
/// short-drama sources (`duanjuSources`) without scanning or aggregating regular
/// movie/TV VOD sites.
class DuanjuEngine {
  DuanjuEngine({
    required this.storage,
    required this.cmsEngine,
    required this.panSiteEngine,
  });

  final StorageService storage;
  final CmsSourceEngine cmsEngine;
  final PanSiteEngine panSiteEngine;

  final Map<String, HomePageData> _memHomes = {};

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

  static int _searchRelevanceScore(VodItem item, String lowerKeyword) {
    var score = 0;
    final titleLower = item.title.trim().toLowerCase();
    if (titleLower == lowerKeyword) {
      score += 40;
    } else if (titleLower.startsWith(lowerKeyword)) {
      score += 28;
    } else if (titleLower.contains(lowerKeyword)) {
      score += 18;
    }
    if (isDuanjuVod(item)) {
      score += 8;
    }
    if (item.posterUrl.trim().isNotEmpty) {
      score += 4;
    }
    return score;
  }

  /// Loads categories and initial items for a single dedicated short-drama
  /// [source]. Uses in-memory cache for fast tab/source switching and falls
  /// back to persisted local snapshots if offline.
  Future<HomePageData> fetchSourceHome(
    SiteConfig source, {
    bool forceRefresh = false,
    bool allowNetwork = true,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (!forceRefresh) {
      final mem = _memHomes[source.key];
      if (mem != null && !mem.isEmpty) {
        return mem;
      }
    }

    if (!allowNetwork) {
      if (storage.isInitialized) {
        try {
          final snap = await storage.readHomeSnapshot(source.key);
          if (snap != null && !snap.isEmpty) {
            _memHomes[source.key] = snap;
            return snap;
          }
        } catch (_) {}
      }
      return const HomePageData();
    }

    try {
      final fresh = await (source.type == SiteType.panHtml
              ? panSiteEngine.fetchHome(source)
              : cmsEngine.fetchHome(source))
          .timeout(timeout);
      if (!fresh.isEmpty) {
        _memHomes[source.key] = fresh;
        if (storage.isInitialized) {
          unawaited(
            storage.writeHomeSnapshot(source.key, fresh).catchError((_) {}),
          );
        }
      }
      return fresh;
    } catch (_) {
      if (!forceRefresh && storage.isInitialized) {
        try {
          final snap = await storage.readHomeSnapshot(source.key);
          if (snap != null && !snap.isEmpty) {
            _memHomes[source.key] = snap;
            return snap;
          }
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Fetches paginated items for a single dedicated short-drama [source].
  /// When [typeId] is empty, fetches the source's unfiltered listing page
  /// (supported natively by CMS JSON/XML; for Pan HTML page 1 falls back to
  /// home items).
  Future<List<VodItem>> fetchPage(
    SiteConfig source,
    String typeId, {
    int page = 1,
  }) async {
    final cleanTypeId = typeId.trim();
    if (source.type == SiteType.panHtml) {
      if (cleanTypeId.isEmpty) {
        if (page > 1) return const [];
        final home = await fetchSourceHome(source);
        return home.items;
      }
      return panSiteEngine.fetchCategory(source, cleanTypeId, page: page);
    }
    return cmsEngine.fetchCategory(source, cleanTypeId, page: page);
  }

  /// Fetches short-drama recommendations exclusively from the configured
  /// [duanjuSources] (used for HomePage's 热门短剧 preview and PlayerPage's
  /// continuous binge queue).
  Future<List<VodItem>> fetchRecommends(
    List<SiteConfig> duanjuSources, {
    int limit = 24,
    int maxSources = 3,
    bool forceRefresh = false,
    bool allowNetworkProbe = true,
  }) async {
    final enabled = duanjuSources
        .where(
          (s) => s.enabled && !DoubanDiscoveryEngine.isDoubanSiteKey(s.key),
        )
        .take(maxSources)
        .toList();
    if (enabled.isEmpty) return const [];

    final pages = await Future.wait(
      enabled.map((src) async {
        try {
          final home = await fetchSourceHome(
            src,
            forceRefresh: forceRefresh,
            allowNetwork: allowNetworkProbe,
            timeout: const Duration(seconds: 8),
          );
          if (home.items.isNotEmpty) return home.items;
          if (home.categories.isNotEmpty && allowNetworkProbe) {
            return await fetchPage(
              src,
              home.categories.first.typeId,
              page: 1,
            ).timeout(const Duration(seconds: 8));
          }
          return const <VodItem>[];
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

  /// Concurrently searches the configured dedicated short-drama [sources] for
  /// [keyword] and streams per-source [SearchChunk]s as each source responds.
  Stream<SearchChunk> searchSources(
    List<SiteConfig> sources,
    String keyword, {
    int concurrency = 4,
    Duration perSiteTimeout = const Duration(seconds: 10),
  }) {
    final kw = keyword.trim();
    if (kw.isEmpty || sources.isEmpty) {
      return const Stream<SearchChunk>.empty();
    }

    final targets = <SiteConfig>[];
    final seenKeys = <String>{};
    for (final site in sources) {
      if (!site.enabled ||
          !site.searchable ||
          DoubanDiscoveryEngine.isDoubanSiteKey(site.key)) {
        continue;
      }
      if (seenKeys.add(site.key)) {
        targets.add(site);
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
          final site = targets[idx];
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
              if (seenVodKeys.add(item.vodKey)) {
                matched.add(item);
              }
            }
            matched.sort(
              (a, b) => _searchRelevanceScore(b, lowerKw)
                  .compareTo(_searchRelevanceScore(a, lowerKw)),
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

  void invalidateCache({String? siteKey}) {
    if (siteKey != null) {
      _memHomes.remove(siteKey);
    } else {
      _memHomes.clear();
    }
  }

  static String _normalizeDuanjuTitle(String raw) {
    return raw.trim().toLowerCase().replaceAll(_normTitleStripRe, '');
  }
}
