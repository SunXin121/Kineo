import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';

/// 100% open-source, keyless Douban Rexxar cinema discovery engine.
/// Supplies curated trending movie/TV/variety/anime/top-rated posters and
/// ratings directly from official `m.douban.com` subject collections so CupO-X
/// renders a cinema-grade frontpage out of the box even before importing sites.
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

  final HttpClient _http;

  static bool isDoubanSiteKey(String key) => key.trim() == siteKey;

  /// Fetches the discovery homepage by interleaving hot movies and hot TV shows
  /// alongside the full curated category strip.
  Future<HomePageData> fetchHome() async {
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

  /// Fetches a paginated Douban Rexxar subject collection, applying optional
  /// client-side multi-dimensional [filters] across up to 3 pages on `page == 1`.
  Future<List<VodItem>> fetchCategory(
    String collectionId, {
    int page = 1,
    int pageSize = 20,
    BrowseFilterSelection? filters,
  }) async {
    final safeId = collectionId.trim().isEmpty
        ? defaultCategories.first.typeId
        : collectionId.trim();
    final categoryName = defaultCategories
            .where((c) => c.typeId == safeId)
            .map((c) => c.typeName)
            .firstOrNull ??
        '';

    Future<List<VodItem>> fetchSinglePage(int p) async {
      final safePage = p < 1 ? 1 : p;
      final start = (safePage - 1) * pageSize;
      final url =
          'https://m.douban.com/rexxar/api/v2/subject_collection/'
          '${Uri.encodeComponent(safeId)}/items?start=$start&count=$pageSize';
      final decoded = await _http.getJson(
        url,
        headers: const {'Referer': 'https://m.douban.com/'},
        mobileUa: true,
        receiveTimeout: const Duration(seconds: 10),
      );
      return parseCollectionItems(decoded, categoryName: categoryName);
    }

    final firstItems = await fetchSinglePage(page);
    if (filters == null || filters.isEmpty) {
      return firstItems;
    }

    var filtered = firstItems.where(filters.matchesVod).toList();
    if (page == 1 && filtered.length < 10 && firstItems.isNotEmpty) {
      final seen = filtered.map((e) => e.id).toSet();
      for (var extraPage = 2; extraPage <= 3; extraPage++) {
        try {
          final more = await fetchSinglePage(extraPage);
          if (more.isEmpty) break;
          for (final item in more.where(filters.matchesVod)) {
            if (seen.add(item.id)) filtered.add(item);
          }
          if (filtered.length >= 12) break;
        } catch (_) {
          break;
        }
      }
    }

    if (filters.sortBy.isNotEmpty) {
      filtered.sort(
        (a, b) => BrowseFilterSelection.compareForSort(a, b, filters.sortBy),
      );
    }
    return filtered;
  }

  /// Pure offline parser for Douban Rexxar `subject_collection` JSON payloads.
  static List<VodItem> parseCollectionItems(
    dynamic decoded, {
    String categoryName = '',
  }) {
    if (decoded is! Map) return const [];
    final rawItems = decoded['subject_collection_items'];
    if (rawItems is! List || rawItems.isEmpty) return const [];

    final items = <VodItem>[];
    final seen = <String>{};

    for (final raw in rawItems) {
      if (raw is! Map) continue;
      final id = (raw['id'] ?? '').toString().trim();
      final title = (raw['title'] ?? '').toString().trim();
      if (id.isEmpty || title.isEmpty || !seen.add(id)) continue;

      final posterUrl = _extractPoster(raw);
      final score = _extractRating(raw);
      final cardSubtitle = (raw['card_subtitle'] ?? '').toString().trim();
      final metaParts = _parseCardSubtitle(cardSubtitle);

      final explicitYear = TitleCleaner.extractYear((raw['year'] ?? '').toString());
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
