import 'dart:convert';

import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';

/// 100% open-source, keyless Douban Rexxar cinema discovery engine.
/// Supplies curated trending movie/TV/variety/anime/top-rated posters and
/// ratings directly from official `m.douban.com` subject collections so Kineo
/// renders a cinema-grade frontpage out of the box even before importing sites,
/// and queries live Rexxar `movie/recommend` / `tv/recommend` when filtered.
class DoubanDiscoveryEngine {
  DoubanDiscoveryEngine({HttpClient? httpClient})
      : _http = httpClient ?? HttpClient();

  static const String siteKey = 'douban_discovery';
  static const String siteName = '豆瓣热播';

  static const SiteConfig virtualSite = SiteConfig(
    key: siteKey,
    name: siteName,
    type: SiteType.cmsJson,
    apiUrl: 'https://m.douban.com/rexxar/api/v2/subject_collection',
    searchable: false,
    quickSearch: false,
    order: -100,
    enabled: true,
  );

  /// Live-verified Douban Rexxar collections (all HTTP 200 with full posters).
  static const List<VodCategory> defaultCategories = [
    VodCategory(typeId: 'movie_hot_gaia', typeName: '热播电影'),
    VodCategory(typeId: 'tv_hot', typeName: '热播剧集'),
    VodCategory(typeId: 'tv_variety_show', typeName: '热播综艺'),
    VodCategory(typeId: 'tv_animation', typeName: '热门动漫'),
    VodCategory(typeId: 'movie_top250', typeName: '豆瓣高分'),
    VodCategory(typeId: 'tv_chinese_best_weekly', typeName: '华语口碑'),
    VodCategory(typeId: 'tv_global_best_weekly', typeName: '全球口碑'),
  ];

  static const List<String> _moviePoolIds = [
    'movie_hot_gaia',
    'movie_top250',
    'movie_showing',
  ];

  static const List<String> _tvPoolIds = [
    'tv_hot',
    'tv_chinese_best_weekly',
    'tv_global_best_weekly',
  ];

  static final Map<String, String> _categoryNameById = {
    for (final c in defaultCategories) c.typeId: c.typeName,
  };

  final HttpClient _http;
  Future<HomePageData>? _inFlightHome;
  final Map<String, Future<List<VodItem>>> _inFlightCategory = {};
  final Map<String, Future<List<VodItem>>> _inFlightCollectionUrl = {};

  static bool isDoubanSiteKey(String key) => key.trim() == siteKey;

  static bool isMovieCollection(String collectionId) {
    final id = collectionId.trim();
    return id.isEmpty || id.startsWith('movie');
  }

  /// Maps channel/category + multi-dimensional filters to Douban Rexxar
  /// `/recommend` query URL (`kind` = `movie` | `tv`, `selected_categories`,
  /// `tags`, `sort`). When [kindOverride] is specified (e.g. `'movie'` or `'tv'`
  /// under the `全部` channel), collection-specific locks are bypassed.
  static String buildRecommendUrl(
    String collectionId, {
    int page = 1,
    int pageSize = 20,
    required BrowseFilterSelection filters,
    String? kindOverride,
  }) {
    final safeId = collectionId.trim().isEmpty
        ? defaultCategories.first.typeId
        : collectionId.trim();
    final channel = filters.channel.trim();
    final selectedCategories = <String, String>{};
    final tags = <String>[];

    late final String kind;
    var applyChineseCollectionArea = false;
    if (kindOverride != null && kindOverride.isNotEmpty) {
      kind = kindOverride;
    } else if (channel.isNotEmpty) {
      switch (channel) {
        case 'movie':
          kind = 'movie';
        case 'variety':
          kind = 'tv';
          selectedCategories['形式'] = '综艺';
          tags.add('综艺');
        case 'anime':
          kind = 'tv';
          selectedCategories['形式'] = '动画';
          tags.add('动画');
        case 'tv':
        default:
          kind = 'tv';
      }
    } else {
      kind = isMovieCollection(safeId) ? 'movie' : 'tv';
      if (safeId == 'tv_variety_show') {
        selectedCategories['形式'] = '综艺';
        tags.add('综艺');
      } else if (safeId == 'tv_animation') {
        selectedCategories['形式'] = '动画';
        tags.add('动画');
      } else if (safeId == 'tv_chinese_best_weekly') {
        applyChineseCollectionArea = true;
      }
    }

    final safePage = page < 1 ? 1 : page;
    final start = (safePage - 1) * pageSize;

    if (filters.genreClass.isNotEmpty) {
      selectedCategories['类型'] = filters.genreClass;
      if (!tags.contains(filters.genreClass)) tags.add(filters.genreClass);
    }

    var effectiveArea = filters.area;
    if (effectiveArea.isEmpty && applyChineseCollectionArea) {
      effectiveArea = '华语';
    }
    if (effectiveArea.isNotEmpty) {
      selectedCategories['地区'] = effectiveArea;
      if (!tags.contains(effectiveArea)) tags.add(effectiveArea);
    }

    if (filters.year.isNotEmpty) {
      tags.add(filters.year);
    }

    final sortCode = switch (filters.sortBy) {
      'time' => 'R',
      'hits' => 'U',
      'score' => 'S',
      _ => 'T',
    };

    final query = <String, String>{
      'refresh': '0',
      'start': '$start',
      'count': '$pageSize',
      'selected_categories': jsonEncode(selectedCategories),
      'uncollect': 'false',
      'tags': tags.join(','),
      if (sortCode != 'T') 'sort': sortCode,
    };

    return Uri.https(
      'm.douban.com',
      '/rexxar/api/v2/$kind/recommend',
      query,
    ).toString();
  }

  /// Fetches the discovery homepage by interleaving hot movies and hot TV shows
  /// alongside the full curated category strip.
  Future<HomePageData> fetchHome() {
    final pending = _inFlightHome;
    if (pending != null) return pending;
    late final Future<HomePageData> task;
    task = _fetchHomeInternal().whenComplete(() {
      if (identical(_inFlightHome, task)) {
        _inFlightHome = null;
      }
    });
    _inFlightHome = task;
    return task;
  }

  Future<HomePageData> _fetchHomeInternal() async {
    final results = await Future.wait<List<VodItem>>([
      fetchCategory('movie_hot_gaia', page: 1, pageSize: 18)
          .catchError((_) => const <VodItem>[]),
      fetchCategory('tv_hot', page: 1, pageSize: 12)
          .catchError((_) => const <VodItem>[]),
    ]);

    final movies = results[0];
    final shows = results[1];
    final combined = <VodItem>[];
    final seenIds = <String>{};

    final maxLen = movies.length > shows.length ? movies.length : shows.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < movies.length && seenIds.add(movies[i].id)) {
        combined.add(movies[i]);
      }
      if (i < shows.length && seenIds.add(shows[i].id)) {
        combined.add(shows[i]);
      }
    }

    return HomePageData(
      categories: defaultCategories,
      items: combined,
    );
  }

  /// Fetches a paginated Douban Rexxar subject collection. When [filters] are
  /// active, prioritizes live Rexxar `movie/recommend` / `tv/recommend` for rich
  /// 200-500+ title pools, falling back seamlessly to concurrent multi-collection
  /// pool aggregation if the recommend endpoint is unreachable or empty.
  Future<List<VodItem>> fetchCategory(
    String collectionId, {
    int page = 1,
    int pageSize = 20,
    BrowseFilterSelection? filters,
  }) {
    final safeId = collectionId.trim().isEmpty
        ? defaultCategories.first.typeId
        : collectionId.trim();
    final filterKey = (filters == null || filters.isEmpty)
        ? ''
        : '${filters.channel}|${filters.sortBy}|${filters.genreClass}|${filters.area}|${filters.year}';
    final inflightKey = '$safeId|$page|$pageSize|$filterKey';
    final pending = _inFlightCategory[inflightKey];
    if (pending != null) return pending;

    late final Future<List<VodItem>> task;
    task = _fetchCategoryInternal(
      safeId,
      page: page,
      pageSize: pageSize,
      filters: filters,
    ).whenComplete(() {
      if (identical(_inFlightCategory[inflightKey], task)) {
        _inFlightCategory.remove(inflightKey);
      }
    });
    _inFlightCategory[inflightKey] = task;
    return task;
  }

  Future<List<VodItem>> _fetchCategoryInternal(
    String safeId, {
    required int page,
    required int pageSize,
    BrowseFilterSelection? filters,
  }) async {
    final categoryName = _categoryNameById[safeId] ?? '';

    Future<List<VodItem>> fetchCollectionPage(String cid, int p) {
      final safePage = p < 1 ? 1 : p;
      final start = (safePage - 1) * pageSize;
      final url =
          'https://m.douban.com/rexxar/api/v2/subject_collection/'
          '${Uri.encodeComponent(cid)}/items?start=$start&count=$pageSize';
      final existing = _inFlightCollectionUrl[url];
      if (existing != null) return existing;
      late final Future<List<VodItem>> req;
      req = () async {
        final decoded = await _http.getJson(
          url,
          headers: const {'Referer': 'https://m.douban.com/'},
          mobileUa: true,
          receiveTimeout: const Duration(seconds: 10),
        );
        final label = _categoryNameById[cid] ?? categoryName;
        return parseCollectionItems(decoded, categoryName: label);
      }().whenComplete(() {
        if (identical(_inFlightCollectionUrl[url], req)) {
          _inFlightCollectionUrl.remove(url);
        }
      });
      _inFlightCollectionUrl[url] = req;
      return req;
    }

    if (filters == null || filters.isEmpty) {
      return fetchCollectionPage(safeId, page);
    }

    Future<List<VodItem>> fetchRecommend({
      String? kindOverride,
      String recLabel = '',
    }) async {
      final recUrl = buildRecommendUrl(
        safeId,
        page: page,
        pageSize: pageSize,
        filters: filters,
        kindOverride: kindOverride,
      );
      final decoded = await _http.getJson(
        recUrl,
        headers: const {'Referer': 'https://movie.douban.com/explore'},
        mobileUa: false,
        receiveTimeout: const Duration(seconds: 10),
      );
      return parseRecommendItems(
        decoded,
        categoryName: recLabel.isNotEmpty ? recLabel : categoryName,
      );
    }

    final channel = filters.channel.trim();
    // 1. Primary: live Douban Rexxar native multi-dimensional recommend API.
    if (channel.isEmpty) {
      // "全部" channel concurrently fetches both movie/recommend & tv/recommend
      // and interleaves them into a unified cross-channel discovery pool.
      try {
        final batches = await Future.wait<List<VodItem>>([
          fetchRecommend(kindOverride: 'movie', recLabel: '电影')
              .catchError((_) => const <VodItem>[]),
          fetchRecommend(kindOverride: 'tv', recLabel: '剧集')
              .catchError((_) => const <VodItem>[]),
        ]);
        final movies = batches[0];
        final shows = batches[1];
        final combined = <VodItem>[];
        final seenRec = <String>{};
        final maxLen =
            movies.length > shows.length ? movies.length : shows.length;
        for (var i = 0; i < maxLen; i++) {
          if (i < movies.length && seenRec.add(movies[i].id)) {
            combined.add(movies[i]);
          }
          if (i < shows.length && seenRec.add(shows[i].id)) {
            combined.add(shows[i]);
          }
        }
        if (combined.isNotEmpty) {
          if (filters.sortBy == 'score' || filters.sortBy == 'time') {
            combined.sort(
              (a, b) =>
                  BrowseFilterSelection.compareForSort(a, b, filters.sortBy),
            );
          }
          return combined;
        }
      } catch (_) {}
    } else {
      final channelLabel = switch (channel) {
        'movie' => '电影',
        'tv' => '电视剧',
        'variety' => '综艺',
        'anime' => '动漫',
        _ => categoryName,
      };
      try {
        final recItems = await fetchRecommend(recLabel: channelLabel);
        if (recItems.isNotEmpty) {
          if (filters.sortBy == 'score') {
            recItems.sort(
              (a, b) => BrowseFilterSelection.compareForSort(a, b, 'score'),
            );
          }
          return recItems;
        }
      } catch (_) {}
    }

    // 2. Fallback: aggregate concurrently across collection pool on page 1.
    if (page > 1) return const [];
    final poolSourceIds = switch (channel) {
      'movie' => _moviePoolIds,
      'tv' => _tvPoolIds,
      'variety' => const ['tv_variety_show'],
      'anime' => const ['tv_animation'],
      _ => isMovieCollection(safeId)
          ? [..._moviePoolIds, ..._tvPoolIds]
          : [..._tvPoolIds, ..._moviePoolIds],
    };
    final poolIds = <String>[
      if (channel.isEmpty || poolSourceIds.contains(safeId)) safeId,
      for (final cid in poolSourceIds)
        if (cid != safeId) cid,
    ];

    final batches = await Future.wait<List<VodItem>>(
      poolIds.map(
        (cid) => fetchCollectionPage(cid, 1)
            .catchError((_) => const <VodItem>[]),
      ),
    );
    final merged = <VodItem>[];
    final seen = <String>{};
    for (final batch in batches) {
      for (final item in batch) {
        if (seen.add(item.id) && filters.matchesVod(item)) {
          merged.add(item);
        }
      }
    }
    if (merged.length < 10 &&
        (channel.isEmpty || poolSourceIds.contains(safeId))) {
      for (final extraPage in [2, 3]) {
        try {
          final more = await fetchCollectionPage(safeId, extraPage);
          if (more.isEmpty) break;
          for (final item in more) {
            if (seen.add(item.id) && filters.matchesVod(item)) {
              merged.add(item);
            }
          }
          if (merged.length >= 12) break;
        } catch (_) {
          break;
        }
      }
    }
    if (filters.sortBy.isNotEmpty) {
      merged.sort(
        (a, b) => BrowseFilterSelection.compareForSort(a, b, filters.sortBy),
      );
    }
    return merged;
  }

  /// Pure offline parser for Douban Rexxar `/rexxar/api/v2/{movie|tv}/recommend` payloads.
  /// Filters out embedded `subject_collection`, `doulist`, and `ad` entries,
  /// retaining only real `movie`/`tv` items.
  static List<VodItem> parseRecommendItems(
    dynamic decoded, {
    String categoryName = '',
  }) {
    if (decoded is! Map) return const [];
    final rawItems = decoded['items'];
    if (rawItems is! List || rawItems.isEmpty) return const [];
    return _parseRawEntries(
      rawItems,
      categoryName: categoryName,
      filterRecommendEntries: true,
    );
  }

  /// Pure offline parser for Douban Rexxar `subject_collection` JSON payloads.
  static List<VodItem> parseCollectionItems(
    dynamic decoded, {
    String categoryName = '',
  }) {
    if (decoded is! Map) return const [];
    final rawItems = decoded['subject_collection_items'];
    if (rawItems is! List || rawItems.isEmpty) return const [];
    return _parseRawEntries(rawItems, categoryName: categoryName);
  }

  static List<VodItem> _parseRawEntries(
    List<dynamic> rawItems, {
    String categoryName = '',
    bool filterRecommendEntries = false,
  }) {
    final items = <VodItem>[];
    final seen = <String>{};

    for (final raw in rawItems) {
      if (raw is! Map) continue;
      if (filterRecommendEntries) {
        final type = (raw['type'] ?? '').toString().trim();
        final card = (raw['card'] ?? '').toString().trim();
        if (type == 'subject_collection' ||
            card == 'subject_collection' ||
            type == 'playlist' ||
            card == 'doulist' ||
            type == 'ad') {
          continue;
        }
        if (type.isNotEmpty && type != 'movie' && type != 'tv') {
          continue;
        }
        if (raw['pic'] is! Map) continue;
      }
      final id = (raw['id'] ?? '').toString().trim();
      final title = (raw['title'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty || !seen.add(id)) continue;

      final posterUrl = _extractPoster(raw);
      final score = _extractRating(raw);
      final cardSubtitle = (raw['card_subtitle'] ?? '').toString().trim();
      final metaParts = _parseCardSubtitle(cardSubtitle);

      final explicitYear =
          TitleCleaner.extractYear((raw['year'] ?? '').toString());
      final year = explicitYear.isNotEmpty ? explicitYear : metaParts.year;

      final epInfo = TitleCleaner.cleanRemarks(
        (raw['episodes_info'] ?? '').toString(),
      );
      final honor = _extractFirstHonor(raw);
      final remarks = epInfo.isNotEmpty
          ? epInfo
          : (honor.isNotEmpty
              ? honor
              : (metaParts.genres.isNotEmpty ? metaParts.genres : categoryName));

      final description = (raw['description'] ?? '').toString().trim();
      final content = description.isNotEmpty ? description : cardSubtitle;

      items.add(
        VodItem(
          id: id,
          siteKey: siteKey,
          siteName: siteName,
          title: title,
          posterUrl: posterUrl,
          remarks: TitleCleaner.cleanRemarks(remarks),
          year: year,
          area: metaParts.area,
          typeName:
              metaParts.genres.isNotEmpty ? metaParts.genres : categoryName,
          score: score,
          director: TitleCleaner.cleanPeopleList(metaParts.director),
          actor: TitleCleaner.cleanPeopleList(metaParts.actor),
          content: content,
        ),
      );
    }

    return items;
  }

  static String _extractPoster(Map<dynamic, dynamic> raw) {
    final pic = raw['pic'];
    if (pic is Map) {
      final large = (pic['large'] ?? '').toString().trim();
      if (large.isNotEmpty) return large;
      final normal = (pic['normal'] ?? '').toString().trim();
      if (normal.isNotEmpty) return normal;
    }
    final cover = raw['cover'];
    if (cover is Map) {
      final url = (cover['url'] ?? '').toString().trim();
      if (url.isNotEmpty) return url;
    }
    return '';
  }

  static String _extractRating(Map<dynamic, dynamic> raw) {
    final ratingObj = raw['rating'];
    if (ratingObj is Map && ratingObj['value'] is num) {
      final v = (ratingObj['value'] as num).toDouble();
      if (v > 0.05 && v <= 10.0) {
        return v.toStringAsFixed(1);
      }
    }
    return '';
  }

  static String _extractFirstHonor(Map<dynamic, dynamic> raw) {
    final honors = raw['honor_infos'];
    if (honors is List && honors.isNotEmpty && honors.first is Map) {
      final title = ((honors.first as Map)['title'] ?? '').toString().trim();
      if (title.isNotEmpty) return title;
    }
    return '';
  }

  /// Parses Douban `card_subtitle` such as
  /// `"2026 / 韩国 / 剧情 爱情 / 李沧东 / 全度妍 薛景求"`.
  static ({
    String year,
    String area,
    String genres,
    String director,
    String actor,
  }) _parseCardSubtitle(String subtitle) {
    if (subtitle.isEmpty) {
      return (year: '', area: '', genres: '', director: '', actor: '');
    }
    final segments = subtitle
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    var year = '';
    var idx = 0;
    if (segments.isNotEmpty) {
      final maybeYear = TitleCleaner.extractYear(segments.first);
      if (maybeYear.isNotEmpty) {
        year = maybeYear;
        idx = 1;
      }
    }

    final area = idx < segments.length ? segments[idx++] : '';
    final genres = idx < segments.length ? segments[idx++] : '';
    final director = idx < segments.length ? segments[idx++] : '';
    final actor = idx < segments.length ? segments[idx] : '';
    return (
      year: year,
      area: area,
      genres: genres,
      director: director,
      actor: actor,
    );
  }
}
