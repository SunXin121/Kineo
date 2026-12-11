import 'dart:collection';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../cloud/local_stream_proxy.dart';
import '../cloud/pan_resolver.dart';
import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../utils/doh_resolver.dart';
import '../utils/http_client.dart';
import '../utils/poster_url_sanitizer.dart';
import '../utils/title_cleaner.dart';

/// Generic MacCMS pan-directory HTML parser (`package:html`) supporting
/// mainstream themes (`module-poster-item`, `module-item`, `module-card-item`,
/// `stui-vodlist__box`, `vodlist_item`, `myui-vodlist__box`).
/// Extracts categories, paginated lists, search results, detail metadata,
/// and all embedded Quark / UC / Baidu cloud share links with passcodes.
///
/// Optimized with hoisted compiled RegExps, zero-`outerHtml` card fast-path
/// when no cloud share domain is present on a poster card, `CancelToken`
/// cancellation, bounded LRU caches, and background-isolate HTML parsing for
/// large pages.
class PanSiteEngine {
  PanSiteEngine({
    HttpClient? httpClient,
    this.imageProxy,
  }) : _http = httpClient ?? HttpClient();

  static const int isolateHtmlThresholdChars = 49152;
  static const int _maxRouteCache = 256;

  final LocalStreamProxy? imageProxy;

  static final RegExp _typeIdRegex = RegExp(
    r'(?:/vodtype/|/type/|/vodshow/|/show/|/type/id/|/show/id/)(\d+)',
    caseSensitive: false,
  );
  static final RegExp _vodDetailIdRegex = RegExp(
    r'(?:/voddetail/|/detail/|/vod/detail/id/)(\d+)',
    caseSensitive: false,
  );
  static final RegExp _bgImageUrlRegex = RegExp(
    r'''url\(['"]?([^'")]+)['"]?\)''',
    caseSensitive: false,
  );
  static final RegExp _multiWhitespaceRe = RegExp(r'\s+');
  static final RegExp _idHtmlTailRe = RegExp(r'/id/\d+\.html$');
  static final RegExp _trailingColonsRe = RegExp(r'[:：]+$');
  static final RegExp _dirtyLabelCharsRe = RegExp(r'[<>{}\[\]=/\\|]');
  static final RegExp _singleAlphaRe = RegExp(r'^[A-Za-z]$');
  static final RegExp _yearRangeRe =
      RegExp(r'^(?:19|20)\d{2}(?:-(?:19|20)\d{2})?$');
  static final RegExp _dirtyTokenCharsRe = RegExp(r'[<>{}\s]');
  static final RegExp _vodshowDashPathRe =
      RegExp(r'/vodshow/([^.?/]+)\.html', caseSensitive: false);
  static final Map<String, RegExp> _slashFilterTokenReByKey = {
    'by': RegExp(r'/by/([^/.]+)', caseSensitive: false),
    'class': RegExp(r'/class/([^/.]+)', caseSensitive: false),
    'area': RegExp(r'/area/([^/.]+)', caseSensitive: false),
    'year': RegExp(r'/year/([^/.]+)', caseSensitive: false),
  };
  static final RegExp _leadingSlashesRe = RegExp(r'^/+');
  static final RegExp _trailingSlashesRe = RegExp(r'/+$');
  static final RegExp _fourDigitYearExactRe = RegExp(r'^(?:19|20)\d{2}$');
  static final RegExp _digitsOnlyRe = RegExp(r'^\d+$');
  static final RegExp _vodPlaySlashIdRe = RegExp(
    r'^(?:/index\.php)?/vod/play/id/(\d+)(?:/|\.)',
    caseSensitive: false,
  );
  static final RegExp _vodPlayDashIdRe = RegExp(
    r'^/vodplay/(\d+)(?:-|\.)',
    caseSensitive: false,
  );
  static final RegExp _panDomainHintRe = RegExp(
    r'(?:quark\.cn|qoark\.cn|uc\.cn|baidu\.com)',
    caseSensitive: false,
  );

  final HttpClient _http;
  final LinkedHashMap<String, int> _preferredSearchRouteIndex = LinkedHashMap();
  final LinkedHashMap<
      String,
      ({List<BrowseFilterGroup> groups, bool usesSlashShow})> _filterCache =
      LinkedHashMap();

  void _putPreferredRoute(String siteKey, int routeIndex) {
    _preferredSearchRouteIndex.remove(siteKey);
    _preferredSearchRouteIndex[siteKey] = routeIndex;
    while (_preferredSearchRouteIndex.length > _maxRouteCache) {
      _preferredSearchRouteIndex.remove(_preferredSearchRouteIndex.keys.first);
    }
  }

  void _putFilterCache(
    String cacheKey,
    ({List<BrowseFilterGroup> groups, bool usesSlashShow}) entry,
  ) {
    _filterCache.remove(cacheKey);
    _filterCache[cacheKey] = entry;
    while (_filterCache.length > _maxRouteCache) {
      _filterCache.remove(_filterCache.keys.first);
    }
  }

  Future<String> _fetchHtml(
    String url,
    SiteConfig site, {
    CancelToken? cancelToken,
  }) async {
    final headers = <String, String>{
      'Referer': site.apiUrl,
      'User-Agent': DohResolver.compatUserAgent,
    };
    final html = await _http.getTextWithDohBypass(
      url,
      headers: headers,
      cancelToken: cancelToken,
    );
    if (html.trim().length < 200) {
      return _http.getTextWithDohBypass(
        url,
        headers: headers,
        forceBypass: true,
        cancelToken: cancelToken,
      );
    }
    return html;
  }

  Future<HomePageData> fetchHome(SiteConfig site) async {
    final html = await _fetchHtml(site.apiUrl, site);
    final data = html.length >= isolateHtmlThresholdChars
        ? await Isolate.run(() => _parseHomeHtmlStatic(html, site))
        : _parseHomeHtmlStatic(html, site);
    final proxied = await _maybeProxyItems(data.items, site);
    return HomePageData(categories: data.categories, items: proxied);
  }

  /// Builds dash-style (`/vodshow/1-area-by-class-----pg---year.html`) and
  /// slash-style (`/index.php/vod/show/area/.../id/1/...`) filter URLs.
  static List<String> buildVodShowUrls({
    required String base,
    required String typeId,
    required int page,
    required BrowseFilterSelection filters,
    required bool preferSlash,
  }) {
    final encArea = filters.area.isEmpty
        ? ''
        : Uri.encodeComponent(filters.area.trim());
    final encBy = filters.sortBy.isEmpty
        ? ''
        : Uri.encodeComponent(filters.sortBy.trim());
    final encClass = filters.genreClass.isEmpty
        ? ''
        : Uri.encodeComponent(filters.genreClass.trim());
    final encYear = filters.year.isEmpty
        ? ''
        : Uri.encodeComponent(filters.year.trim());
    final pageStr = page > 1 ? '$page' : '';

    final dashUrl =
        '$base/vodshow/$typeId-$encArea-$encBy-$encClass-----$pageStr---$encYear.html';

    final slashBuf = StringBuffer('$base/index.php/vod/show');
    if (encArea.isNotEmpty) slashBuf.write('/area/$encArea');
    if (encBy.isNotEmpty) slashBuf.write('/by/$encBy');
    if (encClass.isNotEmpty) slashBuf.write('/class/$encClass');
    slashBuf.write('/id/$typeId');
    if (page > 1) slashBuf.write('/page/$page');
    if (encYear.isNotEmpty) slashBuf.write('/year/$encYear');
    slashBuf.write('.html');
    final slashUrl = slashBuf.toString();

    return preferSlash ? [slashUrl, dashUrl] : [dashUrl, slashUrl];
  }

  /// Parses `.library-box` / `.module-blocklist` / `.stui-screen__list` /
  /// `.myui-screen__list` filter blocks from a MacCMS `vodshow` HTML page.
  static ({List<BrowseFilterGroup> groups, bool usesSlashShow})
      parseFilterGroupsHtml(String html) {
    final doc = html_parser.parse(html);
    final blocks = doc.querySelectorAll(
      '.library-box, .module-blocklist, .stui-screen__list, '
      '.myui-screen__list, .hl-filter-list',
    );
    var usesSlashShow = html.contains('/index.php/vod/show');

    final groupsByKey = <String, List<BrowseFilterOption>>{};
    final labelsByKey = <String, String>{};
    final seenValuesByKey = <String, Set<String>>{};

    for (final block in blocks) {
      final anchors = block.querySelectorAll('a');
      if (anchors.length < 2) continue;

      final firstText =
          anchors.first.text.replaceAll(_multiWhitespaceRe, ' ').trim();
      final blockText = block.text.replaceAll(_multiWhitespaceRe, ' ').trim();

      String? inferredKey;
      String? inferredLabel;
      final sampleHrefs = anchors
          .take(6)
          .map((a) => (a.attributes['href'] ?? '').trim())
          .toList();

      for (final h in sampleHrefs) {
        if (h.contains('/index.php/vod/show')) usesSlashShow = true;
      }

      if (sampleHrefs.any((h) => h.contains('/class/'))) {
        inferredKey = 'class';
        inferredLabel = '类型';
      } else if (sampleHrefs.any((h) => h.contains('/area/'))) {
        inferredKey = 'area';
        inferredLabel = '地区';
      } else if (sampleHrefs.any((h) => h.contains('/year/'))) {
        inferredKey = 'year';
        inferredLabel = '年份';
      } else if (sampleHrefs.any((h) => h.contains('/by/'))) {
        inferredKey = 'by';
        inferredLabel = '排序';
      } else if (firstText.contains('剧情') ||
          firstText.contains('类型') &&
              !sampleHrefs.any(_idHtmlTailRe.hasMatch)) {
        inferredKey = 'class';
        inferredLabel = '类型';
      } else if (firstText.contains('地区') || blockText.startsWith('地区')) {
        inferredKey = 'area';
        inferredLabel = '地区';
      } else if (firstText.contains('时间') ||
          firstText.contains('年代') ||
          firstText.contains('年份') ||
          blockText.startsWith('年份')) {
        inferredKey = 'year';
        inferredLabel = '年份';
      } else if (firstText.contains('排序') ||
          anchors
              .any((a) => a.text.contains('按最新') || a.text.contains('按评分'))) {
        inferredKey = 'by';
        inferredLabel = '排序';
      }

      if (inferredKey == null) continue;

      final opts = groupsByKey.putIfAbsent(
        inferredKey,
        () => <BrowseFilterOption>[
          BrowseFilterOption(label: '全部$inferredLabel', value: ''),
        ],
      );
      labelsByKey[inferredKey] = inferredLabel!;
      final seen = seenValuesByKey.putIfAbsent(inferredKey, () => <String>{''});

      for (final a in anchors) {
        final href = (a.attributes['href'] ?? '').trim();
        final label = _cleanFilterLabel(a.text);
        if (label.isEmpty || _isDirtyFilterLabel(label, inferredKey)) continue;

        final token = _extractFilterTokenFromHref(href, inferredKey);
        if (token.isEmpty || _isDirtyFilterToken(token, inferredKey)) continue;
        final normalizedLabel =
            inferredKey == 'by' ? _normalizeSortLabel(token, label) : label;
        if (seen.add(token)) {
          opts.add(BrowseFilterOption(label: normalizedLabel, value: token));
          if (opts.length >= 21) break;
        }
      }
    }

    const orderedKeys = ['by', 'class', 'area', 'year'];
    final groups = <BrowseFilterGroup>[];
    for (final k in orderedKeys) {
      final list = groupsByKey[k];
      if (list != null && list.length > 1) {
        groups.add(
          BrowseFilterGroup(
            key: k,
            label: labelsByKey[k] ?? k,
            options: list,
          ),
        );
      }
    }
    return (groups: groups, usesSlashShow: usesSlashShow);
  }

  static String _cleanFilterLabel(String raw) {
    return raw
        .replaceAll('\u00A0', ' ')
        .replaceAll(_multiWhitespaceRe, ' ')
        .trim()
        .replaceAll(_trailingColonsRe, '')
        .trim();
  }

  static bool _isDirtyFilterLabel(String label, String key) {
    if (label.isEmpty || label.length > 10) return true;
    if (label.contains('\uFFFD') || _dirtyLabelCharsRe.hasMatch(label)) {
      return true;
    }
    if (label.startsWith('全部') ||
        label.startsWith('字母') ||
        label.contains('首页') ||
        label.contains('片库') ||
        label.contains('筛选') ||
        label.contains('重置') ||
        label.contains('登录') ||
        label.contains('注册') ||
        label.contains('专题') ||
        label.contains('http')) {
      return true;
    }
    if (_singleAlphaRe.hasMatch(label)) return true;
    if (key == 'year' && !_yearRangeRe.hasMatch(label)) {
      return true;
    }
    return false;
  }

  static bool _isDirtyFilterToken(String token, String key) {
    if (token.isEmpty || token.length > 16) return true;
    if (token.contains('\uFFFD') || _dirtyTokenCharsRe.hasMatch(token)) {
      return true;
    }
    if (key == 'year' && !_yearRangeRe.hasMatch(token)) {
      return true;
    }
    return false;
  }

  static String _normalizeSortLabel(String token, String fallback) {
    return switch (token.toLowerCase()) {
      'time' => '最新',
      'hits' => '最热',
      'score' => '评分',
      _ => fallback,
    };
  }

  static String _extractFilterTokenFromHref(String href, String key) {
    if (href.isEmpty) return '';
    // Slash format: `/index.php/vod/show/class/%E5%96%9C%E5%89%A7/id/1.html`
    final slashRe =
        _slashFilterTokenReByKey[key] ?? RegExp('/$key/([^/.]+)', caseSensitive: false);
    final sm = slashRe.firstMatch(href);
    if (sm != null) {
      try {
        return Uri.decodeComponent(sm.group(1) ?? '').trim();
      } catch (_) {
        return (sm.group(1) ?? '').trim();
      }
    }
    // Dash format: `/vodshow/{id}-{area}-{by}-{class}-----{pg}---{year}.html`
    final dm = _vodshowDashPathRe.firstMatch(href);
    if (dm != null) {
      final parts = (dm.group(1) ?? '').split('-');
      final idx = switch (key) {
        'area' => 1,
        'by' => 2,
        'class' => 3,
        'year' => 11,
        _ => -1,
      };
      if (idx >= 0 && idx < parts.length) {
        final raw = parts[idx].trim();
        if (raw.isEmpty) return '';
        try {
          return Uri.decodeComponent(raw).trim();
        } catch (_) {
          return raw;
        }
      }
    }
    return '';
  }

  bool _isDefaultWoggLike(SiteConfig site) {
    final k = site.key.toLowerCase();
    final n = site.name.toLowerCase();
    return k.contains('wogg') || n.contains('玩偶');
  }

  Future<List<BrowseFilterGroup>> fetchCategoryFilters(
    SiteConfig site,
    String typeId, {
    String showUrl = '',
  }) async {
    final cacheKey = '${site.key}:$typeId';
    final cached = _filterCache[cacheKey];
    if (cached != null) return cached.groups;

    final base = _normalizeOrigin(site.apiUrl);
    final preferSlash = !_isDefaultWoggLike(site);
    final candidates = <String>[
      if (showUrl.trim().isNotEmpty)
        (showUrl.startsWith('http')
            ? showUrl
            : '$base/${showUrl.replaceFirst(_leadingSlashesRe, '')}'),
      if (preferSlash) '$base/index.php/vod/show/id/$typeId.html',
      '$base/vodshow/$typeId-----------.html',
      if (!preferSlash) '$base/index.php/vod/show/id/$typeId.html',
    ];

    for (final u in candidates) {
      try {
        final html = await _fetchHtml(u, site);
        final parsed = html.length >= isolateHtmlThresholdChars
            ? await Isolate.run(() => parseFilterGroupsHtml(html))
            : parseFilterGroupsHtml(html);
        if (parsed.groups.isNotEmpty) {
          final hasBy = parsed.groups.any((g) => g.key == 'by');
          final groups = hasBy
              ? parsed.groups
              : [
                  BrowseFilterSelection.defaultGroups.first,
                  ...parsed.groups,
                ];
          _putFilterCache(
            cacheKey,
            (groups: groups, usesSlashShow: parsed.usesSlashShow),
          );
          return groups;
        }
      } catch (_) {}
    }

    _putFilterCache(
      cacheKey,
      (groups: BrowseFilterSelection.defaultGroups, usesSlashShow: preferSlash),
    );
    return BrowseFilterSelection.defaultGroups;
  }

  Future<List<VodItem>> _parseCardListAsync(String html, SiteConfig site) {
    if (html.length >= isolateHtmlThresholdChars) {
      return Isolate.run(() => _parseCardListHtmlStatic(html, site));
    }
    return Future<List<VodItem>>.value(_parseCardListHtmlStatic(html, site));
  }

  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
    BrowseFilterSelection? filters,
  }) async {
    final base = _normalizeOrigin(site.apiUrl);
    final hasFilters = filters != null && !filters.isEmpty;
    if (hasFilters) {
      final cached = _filterCache['${site.key}:$typeId'];
      final preferSlash = cached?.usesSlashShow ?? !_isDefaultWoggLike(site);
      final showUrls = buildVodShowUrls(
        base: base,
        typeId: typeId,
        page: page,
        filters: filters,
        preferSlash: preferSlash,
      );
      for (final url in showUrls) {
        try {
          final html = await _fetchHtml(url, site);
          final lower = html.toLowerCase();
          final looksValid = lower.contains('<html') ||
              lower.contains('<body') ||
              lower.contains('vod');
          final items = await _parseCardListAsync(html, site);
          if (items.isNotEmpty) {
            return await _maybeProxyItems(items, site);
          }
          if (looksValid) return const [];
        } catch (_) {
          // Try alternate vodshow URL pattern.
        }
      }
      final raw = await fetchCategory(site, typeId, page: page);
      final matched = raw.where(filters.matchesVod).toList();
      if (filters.sortBy.isNotEmpty) {
        matched.sort((a, b) =>
            BrowseFilterSelection.compareForSort(a, b, filters.sortBy));
      }
      return matched;
    }

    final preferSlash = !_isDefaultWoggLike(site);
    final candidates = <String>[
      if (preferSlash) '$base/index.php/vod/type/id/$typeId/page/$page.html',
      if (page <= 1) '$base/vodtype/$typeId.html',
      '$base/vodshow/$typeId--------$page---.html',
      if (!preferSlash) '$base/index.php/vod/type/id/$typeId/page/$page.html',
      '$base/vodtype/$typeId-$page.html',
    ];

    for (final url in candidates) {
      try {
        final html = await _fetchHtml(url, site);
        final items = await _parseCardListAsync(html, site);
        if (items.isNotEmpty) return await _maybeProxyItems(items, site);
      } catch (_) {
        // Try next MacCMS route pattern.
      }
    }
    return const [];
  }

  Future<List<VodItem>> search(
    SiteConfig site,
    String keyword, {
    int page = 1,
  }) {
    return _searchInternal(site, keyword, page: page);
  }

  /// Cancellation-aware companion to [search] that delegates to [search] on
  /// subclasses so test overrides remain 100% compatible.
  Future<List<VodItem>> searchCancelable(
    SiteConfig site,
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) {
    if (runtimeType != PanSiteEngine || cancelToken == null) {
      return search(site, keyword, page: page);
    }
    return _searchInternal(
      site,
      keyword,
      page: page,
      cancelToken: cancelToken,
    );
  }

  Future<List<VodItem>> _searchInternal(
    SiteConfig site,
    String keyword, {
    int page = 1,
    CancelToken? cancelToken,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final base = _normalizeOrigin(site.apiUrl);

    final primary = await _searchWithKeyword(
      site,
      base,
      kw,
      page: page,
      cancelToken: cancelToken,
    );
    if (primary.items.isNotEmpty) {
      return await _maybeProxyItems(primary.items, site);
    }

    if (page <= 1 &&
        primary.validRouteIndex != null &&
        !(cancelToken?.isCancelled ?? false)) {
      final fallback = TitleCleaner.extractMainTitleFallback(kw);
      if (fallback != null && fallback != kw) {
        final fbRes = await _searchWithKeyword(
          site,
          base,
          fallback,
          page: page,
          onlyRouteIndex: primary.validRouteIndex,
          cancelToken: cancelToken,
        );
        if (fbRes.items.isNotEmpty) {
          return await _maybeProxyItems(fbRes.items, site);
        }
      }
    }
    return const [];
  }

  List<({int routeIndex, String url})> _buildSearchRouteCandidates(
    SiteConfig site,
    String base,
    String encoded,
    int page,
  ) {
    final lowerKey = site.key.toLowerCase();
    final lowerName = site.name.toLowerCase();
    final isWogg = lowerKey.contains('wogg') || lowerName.contains('玩偶');

    final rawRoutes = <({int routeIndex, String url})>[
      (
        routeIndex: 0,
        url: page <= 1
            ? '$base/vodsearch/-------------.html?wd=$encoded'
            : '$base/vodsearch/-------------.html?wd=$encoded&page=$page',
      ),
      (
        routeIndex: 1,
        url: '$base/index.php/vod/search.html?wd=$encoded&page=$page',
      ),
      (
        routeIndex: 2,
        url: '$base/vodsearch/$encoded----------$page---.html',
      ),
      (
        routeIndex: 3,
        url: '$base/index.php/vod/search/page/$page/wd/$encoded.html',
      ),
    ];

    final learned = _preferredSearchRouteIndex[site.key];
    if (learned != null) {
      rawRoutes.sort((a, b) {
        if (a.routeIndex == learned) return -1;
        if (b.routeIndex == learned) return 1;
        return 0;
      });
      return rawRoutes;
    }

    if (!isWogg) {
      return [rawRoutes[1], rawRoutes[0], rawRoutes[2], rawRoutes[3]];
    }
    return rawRoutes;
  }

  Future<({List<VodItem> items, int? validRouteIndex})> _searchWithKeyword(
    SiteConfig site,
    String base,
    String kw, {
    required int page,
    int? onlyRouteIndex,
    CancelToken? cancelToken,
  }) async {
    final encoded = Uri.encodeQueryComponent(kw);
    final candidates = _buildSearchRouteCandidates(site, base, encoded, page);

    for (final candidate in candidates) {
      if (cancelToken?.isCancelled ?? false) break;
      if (onlyRouteIndex != null && candidate.routeIndex != onlyRouteIndex) {
        continue;
      }
      try {
        final html = await _fetchHtml(
          candidate.url,
          site,
          cancelToken: cancelToken,
        );
        final items = html.length >= isolateHtmlThresholdChars
            ? await Isolate.run(() => _parseSearchHtmlStatic(html, site))
            : _parseSearchHtmlStatic(html, site);
        final lower = html.toLowerCase();
        final looksValidHtml = lower.contains('<html') ||
            lower.contains('<body') ||
            lower.contains('vod');
        if (items.isNotEmpty) {
          _putPreferredRoute(site.key, candidate.routeIndex);
          return (items: items, validRouteIndex: candidate.routeIndex);
        }
        if (looksValidHtml) {
          _putPreferredRoute(site.key, candidate.routeIndex);
          return (
            items: const <VodItem>[],
            validRouteIndex: candidate.routeIndex,
          );
        }
      } on DohRouteNotFoundException {
        // Explicit 404/410 route miss — try next MacCMS search route.
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        final status = e.response?.statusCode ?? 0;
        if (status == 404 || status == 410) {
          continue;
        }
        break;
      } catch (_) {
        // Try next MacCMS search route for non-network parse anomalies.
      }
    }
    return (items: const <VodItem>[], validRouteIndex: null);
  }

  Future<VodItem?> fetchDetail(SiteConfig site, String vodIdOrPath) async {
    final detailUrl = _buildDetailUrl(site.apiUrl, vodIdOrPath);
    final html = await _fetchHtml(detailUrl, site);
    final item = html.length >= isolateHtmlThresholdChars
        ? await Isolate.run(
            () => _parseDetailHtmlStatic(html, site, vodIdOrPath),
          )
        : _parseDetailHtmlStatic(html, site, vodIdOrPath);
    return _maybeProxySingleItem(item, site);
  }

  // ---------------------------------------------------------------------------
  // Pure HTML Parsers (exposed for offline unit testing & isolate offload)
  // ---------------------------------------------------------------------------

  HomePageData parseHomeHtml(String html, SiteConfig site) =>
      _parseHomeHtmlStatic(html, site);

  static HomePageData _parseHomeHtmlStatic(String html, SiteConfig site) {
    final doc = html_parser.parse(html);
    final categories = _extractCategories(doc);
    final items =
        _extractCardsFromDocument(doc, site, pageHasPanLinks: _panDomainHintRe.hasMatch(html));
    return HomePageData(categories: categories, items: items);
  }

  List<VodItem> parseCardListHtml(String html, SiteConfig site) =>
      _parseCardListHtmlStatic(html, site);

  static List<VodItem> _parseCardListHtmlStatic(String html, SiteConfig site) {
    final doc = html_parser.parse(html);
    return _extractCardsFromDocument(
      doc,
      site,
      pageHasPanLinks: _panDomainHintRe.hasMatch(html),
    );
  }

  List<VodItem> parseSearchHtml(String html, SiteConfig site) =>
      _parseSearchHtmlStatic(html, site);

  static List<VodItem> _parseSearchHtmlStatic(String html, SiteConfig site) {
    final doc = html_parser.parse(html);
    final results = <VodItem>[];
    final seenIds = <String>{};
    final pageHasPanLinks = _panDomainHintRe.hasMatch(html);

    final searchCards = doc.querySelectorAll(
      '.module-card-item, .module-search-item, .stui-vodlist__media li, '
      '.module-poster-item, .module-item, .stui-vodlist__box, .vodlist_item, .myui-vodlist__box',
    );
    for (final card in searchCards) {
      final item =
          _parseCardElement(card, site, pageHasPanLinks: pageHasPanLinks);
      if (item != null && seenIds.add(item.id)) {
        results.add(item);
      }
    }
    return results;
  }

  VodItem parseDetailHtml(
    String html,
    SiteConfig site,
    String fallbackId,
  ) =>
      _parseDetailHtmlStatic(html, site, fallbackId);

  static VodItem _parseDetailHtmlStatic(
    String html,
    SiteConfig site,
    String fallbackId,
  ) {
    final doc = html_parser.parse(html);

    final title = _firstNonEmpty([
      doc.querySelector('.module-info-heading h1')?.text,
      doc.querySelector('.video-info-header h1')?.text,
      doc.querySelector('.stui-content__detail .title')?.text,
      doc.querySelector('.myui-content__detail .title')?.text,
      doc.querySelector('h1')?.text,
    ]);

    final posterEl = doc.querySelector(
      '.video-cover .module-item-pic img, .module-item-pic img, '
      '.module-info-poster img, .stui-content__thumb img, '
      '.myui-content__thumb img, .lazyload',
    );
    final posterUrl = _extractImageSrc(posterEl, baseUrl: site.apiUrl);

    final rawContent = _firstNonEmpty([
      doc.querySelector('.module-info-introduction-content')?.text,
      doc.querySelector('.video-info-content p.sqjj_a')?.text,
      doc.querySelector('.video-info-content')?.text,
      doc.querySelector('.stui-content__desc')?.text,
      doc.querySelector('.detail-content')?.text,
      doc.querySelector('.vod_content')?.text,
    ]);
    final content = rawContent
        .replaceAll('[收起部分]', '')
        .replaceAll('[展开全部]', '')
        .replaceAll(_multiWhitespaceRe, ' ')
        .trim();

    var year = '';
    var area = '';
    var director = '';
    var actor = '';
    var remarks = '';
    var score = '';

    final infoRows = doc.querySelectorAll(
      '.module-info-item, .video-info-items, .stui-content__detail p, .myui-content__detail p',
    );
    for (final row in infoRows) {
      final text = row.text.replaceAll(_multiWhitespaceRe, ' ').trim();
      if (text.isEmpty) continue;
      if (director.isEmpty &&
          (text.contains('导演') || text.contains('Director'))) {
        director = _stripLabel(text, ['导演：', '导演:', 'Director:']);
      } else if (actor.isEmpty &&
          (text.contains('主演') || text.contains('演员'))) {
        actor = _stripLabel(text, ['主演：', '主演:', '演员：', '演员:']);
      } else if (remarks.isEmpty &&
          (text.contains('状态') || text.contains('备注') || text.contains('集数'))) {
        remarks = TitleCleaner.cleanRemarks(
          _stripLabel(text, ['状态：', '状态:', '备注：', '备注:', '集数：', '集数:']),
        );
      } else if (score.isEmpty &&
          (text.contains('豆瓣') || text.contains('评分'))) {
        final extracted = TitleCleaner.extractScore(text);
        if (extracted != null) score = extracted.toStringAsFixed(1);
      }
      if (year.isEmpty) {
        final y = TitleCleaner.extractYear(text);
        if (y.isNotEmpty) year = y;
      }
      if (area.isEmpty && text.contains('地区')) {
        area = _stripLabel(text, ['地区：', '地区:']);
      }
    }

    final tagLinks =
        doc.querySelectorAll('.module-info-tag-link a, .module-info-tag a');
    for (final a in tagLinks) {
      final t = a.text.trim();
      if (t.isEmpty) continue;
      if (year.isEmpty && _fourDigitYearExactRe.hasMatch(t)) {
        year = t;
      } else if (area.isEmpty && !_digitsOnlyRe.hasMatch(t) && t.length <= 8) {
        area = t;
      }
    }

    final playSources =
        (doc.documentElement != null && _panDomainHintRe.hasMatch(html))
            ? _extractPanPlaySources(doc.documentElement!, html)
            : const <PlaySource>[];

    final cleanDirector = TitleCleaner.cleanPeopleList(director);
    final cleanActor = TitleCleaner.cleanPeopleList(actor);
    return VodItem(
      id: fallbackId,
      siteKey: site.key,
      siteName: site.name,
      title: title.isNotEmpty ? title : fallbackId,
      posterUrl: posterUrl,
      remarks: remarks,
      year: year,
      area: area,
      score: score,
      actor: cleanActor == '未知' ? '' : cleanActor,
      director: cleanDirector == '未知' ? '' : cleanDirector,
      content: content,
      playSources: playSources,
    );
  }

  // ---------------------------------------------------------------------------
  // Internal Extraction Helpers
  // ---------------------------------------------------------------------------

  static List<VodCategory> _extractCategories(Document doc) {
    final categories = <VodCategory>[];
    final indexById = <String, int>{};

    final anchors = doc.querySelectorAll(
      'nav a, header a, .nav a, .navbar a, .module-tab-items-box a, '
      '.stui-header__menu a, .myui-header__menu a',
    );
    for (final a in anchors) {
      final href = (a.attributes['href'] ?? '').trim();
      final name = a.text.replaceAll(_multiWhitespaceRe, ' ').trim();
      if (href.isEmpty || name.isEmpty || name.length > 12) continue;
      if (name == '首页' || name == '主页' || name == '留言' || name == '专题') {
        continue;
      }
      final match = _typeIdRegex.firstMatch(href);
      if (match == null) continue;
      final typeId = match.group(1) ?? '';
      if (typeId.isEmpty) continue;
      final isShowHref = href.contains('/vodshow/') ||
          href.contains('/vod/show/') ||
          href.contains('/show/');

      final existingIdx = indexById[typeId];
      if (existingIdx == null) {
        indexById[typeId] = categories.length;
        categories.add(
          VodCategory(
            typeId: typeId,
            typeName: name,
            showUrl: isShowHref ? href : '',
          ),
        );
      } else if (isShowHref && categories[existingIdx].showUrl.isEmpty) {
        categories[existingIdx] =
            categories[existingIdx].copyWith(showUrl: href);
      }
    }
    return categories;
  }

  static List<VodItem> _extractCardsFromDocument(
    Document doc,
    SiteConfig site, {
    required bool pageHasPanLinks,
  }) {
    final items = <VodItem>[];
    final seenIds = <String>{};

    final cards = doc.querySelectorAll(
      '.module-poster-item, .module-item, .stui-vodlist__box, '
      '.vodlist_item, .myui-vodlist__box, .hl-list-item, .public-list-box',
    );

    for (final card in cards) {
      final item =
          _parseCardElement(card, site, pageHasPanLinks: pageHasPanLinks);
      if (item != null && seenIds.add(item.id)) {
        items.add(item);
      }
    }
    return items;
  }

  /// Fast zero-serialization DOM subtree walk checking whether any attribute or
  /// text node inside [root] mentions a supported cloud-drive domain.
  /// Avoids serializing `card.outerHtml` and running 3 `querySelectorAll` sweeps
  /// on the 99% of poster cards that contain no embedded share links.
  static bool _subtreeContainsPanDomainHint(Node root) {
    if (root is Text) {
      return _panDomainHintRe.hasMatch(root.data);
    }
    if (root is Element) {
      for (final val in root.attributes.values) {
        if (_panDomainHintRe.hasMatch(val)) return true;
      }
      for (final child in root.nodes) {
        if (_subtreeContainsPanDomainHint(child)) return true;
      }
    }
    return false;
  }

  static VodItem? _parseCardElement(
    Element card,
    SiteConfig site, {
    required bool pageHasPanLinks,
  }) {
    Element? anchor;
    if (card.localName == 'a') {
      anchor = card;
    } else {
      anchor = card.querySelector(
            'a.module-poster-item, a.module-item-pic, a.stui-vodlist__thumb, '
            'a.vodlist_thumb, a.myui-vodlist__thumb, a.module-card-item-poster, a[href]',
          ) ??
          card.querySelector('a');
    }
    if (anchor == null) return null;

    final href = (anchor.attributes['href'] ?? '').trim();
    if (href.isEmpty || href == '#' || href.startsWith('javascript:')) {
      return null;
    }

    final id = _extractVodId(href);
    if (id.isEmpty) return null;

    final title = _firstNonEmpty([
      card.querySelector('.module-poster-item-title')?.text,
      card.querySelector('.module-item-title')?.text,
      card.querySelector('.module-card-item-title')?.text,
      card.querySelector('.video-name a')?.text,
      card.querySelector('.video-info-header h3 a')?.text,
      card.querySelector('.stui-vodlist__detail .title a')?.text,
      card.querySelector('.vodlist_tit a')?.text,
      card.querySelector('.myui-vodlist__detail .title a')?.text,
      anchor.attributes['title'],
      card.querySelector('img')?.attributes['alt'],
    ]);
    if (title.isEmpty) return null;

    var posterUrl = '';
    for (final img in card.querySelectorAll('img')) {
      posterUrl = _extractImageSrc(img, baseUrl: site.apiUrl);
      if (posterUrl.isNotEmpty) break;
    }
    if (posterUrl.isEmpty) {
      posterUrl = _extractImageSrc(anchor, baseUrl: site.apiUrl);
    }

    final rawRemarks = _firstNonEmpty([
      card.querySelector('.module-item-note')?.text,
      card.querySelector('.module-item-text')?.text,
      card.querySelector('.video-serial')?.text,
      card.querySelector('.pic-text')?.text,
      card.querySelector('.pic_text')?.text,
      card.querySelector('.module-card-item-class')?.text,
    ]);

    final yearText = _firstNonEmpty([
      card.querySelector('.module-card-item-info')?.text,
      card.querySelector('.module-item-caption')?.text,
      card.querySelector('.video-info-aux')?.text,
    ]);
    final year = TitleCleaner.extractYear(yearText);

    final embeddedSources =
        (pageHasPanLinks && _subtreeContainsPanDomainHint(card))
            ? _extractPanPlaySources(card, card.outerHtml)
            : const <PlaySource>[];

    return VodItem(
      id: id,
      siteKey: site.key,
      siteName: site.name,
      title: title,
      posterUrl: posterUrl,
      remarks: TitleCleaner.cleanRemarks(rawRemarks),
      year: year,
      playSources: embeddedSources,
    );
  }

  static List<PlaySource> _extractPanPlaySources(
    Element docOrCard,
    String rawHtml,
  ) {
    final quarkEpisodes = <PlayEpisode>[];
    final ucEpisodes = <PlayEpisode>[];
    final baiduEpisodes = <PlayEpisode>[];
    final indexByKey = <String, int>{};

    List<PlayEpisode> listFor(PanProvider provider) => switch (provider) {
          PanProvider.quark => quarkEpisodes,
          PanProvider.uc => ucEpisodes,
          PanProvider.baidu => baiduEpisodes,
        };

    void addParsedLink(ParsedPanLink parsed, {String? label}) {
      final list = listFor(parsed.provider);
      final key = '${parsed.provider.id}:${parsed.pwdId}';
      final cleanLabel = (label ?? '').trim();
      final existingIdx = indexByKey[key];
      if (existingIdx != null) {
        final existing = list[existingIdx];
        final mergedPasscode = existing.passcode.isNotEmpty
            ? existing.passcode
            : parsed.passcode;
        final mergedName = (cleanLabel.isNotEmpty &&
                existing.name.startsWith('${parsed.provider.displayName} #'))
            ? cleanLabel
            : existing.name;
        if (mergedPasscode != existing.passcode ||
            mergedName != existing.name) {
          list[existingIdx] = PlayEpisode(
            name: mergedName,
            url: existing.url,
            passcode: mergedPasscode,
            panProvider: existing.panProvider,
            panFid: existing.panFid,
            panFileToken: existing.panFileToken,
            panFileName: existing.panFileName,
            panStoken: existing.panStoken,
          );
        }
        return;
      }

      indexByKey[key] = list.length;
      final epName = cleanLabel.isNotEmpty
          ? cleanLabel
          : '${parsed.provider.displayName} #${list.length + 1}';
      list.add(
        PlayEpisode(
          name: epName,
          url: parsed.canonicalUrl,
          passcode: parsed.passcode,
          panProvider: parsed.provider.id,
        ),
      );
    }

    // 1. Structured download rows across wogg/mogg/duoduo/labi/zhizhen/MacCMS themes.
    final rows = docOrCard.querySelectorAll(
      '.module-row-one, .module-row-info, .download-item, .downlist li, '
      '.down_list li, .dl_list li, #download-list li, .pan-list li, '
      '.yunpan-list li, .yunpan-item, .module-play-list-item, '
      '.stui-content__playlist li, .myui-content__list li, table tr',
    );
    for (final row in rows) {
      if (!_subtreeContainsPanDomainHint(row)) continue;
      final rowText = row.text;
      final label = _firstNonEmpty([
        row.querySelector('.module-row-title h4')?.text,
        row.querySelector('.module-row-title')?.text,
        row.querySelector('h4')?.text,
        row.querySelector('a')?.attributes['title'],
      ]);
      final attrValues = row
          .querySelectorAll(
            'a[href], [data-clipboard-text], [data-url], [data-href], '
            '[data-link], [data-pwd], [data-code], [data-pass], input[value]',
          )
          .map(
            (el) => [
              el.attributes['href'],
              el.attributes['data-clipboard-text'],
              el.attributes['data-url'],
              el.attributes['data-href'],
              el.attributes['data-link'],
              el.attributes['value'],
              if ((el.attributes['data-pwd'] ?? '').isNotEmpty)
                '提取码:${el.attributes['data-pwd']}',
              if ((el.attributes['data-code'] ?? '').isNotEmpty)
                '提取码:${el.attributes['data-code']}',
              if ((el.attributes['data-pass'] ?? '').isNotEmpty)
                '提取码:${el.attributes['data-pass']}',
            ].whereType<String>().join(' '),
          )
          .join(' ');
      final found = PanResolver.extractPanLinksFromText(
        '$attrValues ${row.outerHtml} $rowText',
      );
      for (final link in found) {
        addParsedLink(link, label: label);
      }
    }

    // 2. Direct anchor tags, clipboard/data attributes & hidden form inputs.
    for (final el in docOrCard.querySelectorAll(
      'a[href], [data-clipboard-text], [data-url], [data-href], [data-link], '
      'input[value], textarea',
    )) {
      if (!_subtreeContainsPanDomainHint(el)) continue;
      final href = (el.attributes['href'] ?? '').trim();
      final clip = (el.attributes['data-clipboard-text'] ?? '').trim();
      final dataUrl = (el.attributes['data-url'] ?? '').trim();
      final dataHref = (el.attributes['data-href'] ?? '').trim();
      final dataLink = (el.attributes['data-link'] ?? '').trim();
      final inputVal = (el.attributes['value'] ?? '').trim();
      final attrPwd = _firstNonEmpty([
        el.attributes['data-pwd'],
        el.attributes['data-code'],
        el.attributes['data-pass'],
      ]);
      final parentText = el.parent?.text ?? '';
      final combined = [
        href,
        clip,
        dataUrl,
        dataHref,
        dataLink,
        inputVal,
        el.text,
        if (attrPwd.isNotEmpty) '提取码:$attrPwd',
        parentText,
      ].where((s) => s.isNotEmpty).join(' ');
      final found = PanResolver.extractPanLinksFromText(combined);
      for (final link in found) {
        final rawLabel = (el.attributes['title'] ?? el.text).trim();
        final label = (rawLabel.isNotEmpty &&
                !rawLabel.startsWith('http') &&
                !rawLabel.contains('复制') &&
                rawLabel.length <= 48)
            ? rawLabel
            : null;
        addParsedLink(link, label: label);
      }
    }

    // 3. Full HTML + `<script>` / JSON sweep (handles `\/` and `\u002f` escapes).
    final scriptText = docOrCard
        .querySelectorAll('script, textarea, noscript, template')
        .map((s) => s.text)
        .join(' ');
    for (final link
        in PanResolver.extractPanLinksFromText('$rawHtml $scriptText')) {
      addParsedLink(link);
    }

    final sources = <PlaySource>[];
    if (quarkEpisodes.isNotEmpty) {
      sources.add(PlaySource(name: '夸克网盘', episodes: quarkEpisodes));
    }
    if (ucEpisodes.isNotEmpty) {
      sources.add(PlaySource(name: 'UC 网盘', episodes: ucEpisodes));
    }
    if (baiduEpisodes.isNotEmpty) {
      sources.add(PlaySource(name: '百度网盘', episodes: baiduEpisodes));
    }
    return sources;
  }

  static String _extractVodId(String href) {
    final trimmed = href.trim();
    if (trimmed.isEmpty) return '';
    final playIdMatch = _vodPlaySlashIdRe.firstMatch(trimmed);
    if (playIdMatch != null) {
      return '/index.php/vod/detail/id/${playIdMatch.group(1)}.html';
    }
    final vodPlayMatch = _vodPlayDashIdRe.firstMatch(trimmed);
    if (vodPlayMatch != null) {
      return '/voddetail/${vodPlayMatch.group(1)}.html';
    }

    if (trimmed.startsWith('/')) {
      return trimmed;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.hasScheme && uri.path.isNotEmpty) {
      return uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    }
    final m = _vodDetailIdRegex.firstMatch(trimmed);
    if (m != null && (m.group(1) ?? '').isNotEmpty) {
      return m.group(1)!;
    }
    return trimmed;
  }

  static String _buildDetailUrl(String apiUrl, String vodIdOrPath) {
    if (vodIdOrPath.startsWith('http://') ||
        vodIdOrPath.startsWith('https://')) {
      return vodIdOrPath;
    }
    final origin = _normalizeOrigin(apiUrl);
    if (vodIdOrPath.startsWith('/')) {
      return '$origin$vodIdOrPath';
    }
    if (_digitsOnlyRe.hasMatch(vodIdOrPath)) {
      return '$origin/voddetail/$vodIdOrPath.html';
    }
    return '$origin/$vodIdOrPath';
  }

  static String _normalizeOrigin(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) {
      return url.replaceAll(_trailingSlashesRe, '');
    }
    return '${uri.scheme}://${uri.authority}';
  }

  /// Exposes placeholder-URL detection for unit tests and sibling modules.
  static bool isPlaceholderPosterUrl(String url) =>
      PosterUrlSanitizer.isPlaceholderUrl(url);

  /// Exposes normalized poster sanitization for unit tests and sibling modules.
  static String sanitizePosterUrl(String rawUrl, {String baseUrl = ''}) =>
      PosterUrlSanitizer.sanitize(rawUrl, baseUrl: baseUrl);

  static String _extractImageSrc(Element? el, {String baseUrl = ''}) {
    if (el == null) return '';
    for (final attr in const [
      'data-original',
      'data-src',
      'data-lazy-src',
      'data-lazyload',
      'data-echo',
      'data-url',
      'data-img',
      'src',
    ]) {
      final val = (el.attributes[attr] ?? '').trim();
      if (val.isEmpty) continue;
      final sanitized = PosterUrlSanitizer.sanitize(val, baseUrl: baseUrl);
      if (sanitized.isNotEmpty) {
        return sanitized;
      }
    }
    final style = (el.attributes['style'] ?? '').trim();
    if (style.isNotEmpty) {
      final m = _bgImageUrlRegex.firstMatch(style);
      if (m != null) {
        final rawBg = (m.group(1) ?? '').trim();
        return PosterUrlSanitizer.sanitize(rawBg, baseUrl: baseUrl);
      }
    }
    return '';
  }

  Future<List<VodItem>> _maybeProxyItems(
    List<VodItem> items,
    SiteConfig site,
  ) async {
    final proxy = imageProxy;
    if (proxy == null || items.isEmpty) return items;
    final out = <VodItem>[];
    for (final item in items) {
      out.add(await _maybeProxySingleItem(item, site));
    }
    return out;
  }

  Future<VodItem> _maybeProxySingleItem(VodItem item, SiteConfig site) async {
    final proxy = imageProxy;
    if (proxy == null || item.posterUrl.isEmpty) return item;
    final imgUri = Uri.tryParse(item.posterUrl);
    if (imgUri == null || imgUri.host.isEmpty) return item;
    if (!_http.dohResolver.isHostBypassed(imgUri.host)) return item;
    try {
      final proxied = await proxy.registerImageUrl(
        item.posterUrl,
        referer: site.apiUrl,
      );
      return item.copyWith(posterUrl: proxied);
    } catch (_) {
      return item;
    }
  }

  static String _firstNonEmpty(List<String?> candidates) {
    for (final c in candidates) {
      if (c == null || c.isEmpty) continue;
      final t = c.replaceAll(_multiWhitespaceRe, ' ').trim();
      if (t.isNotEmpty) return t;
    }
    return '';
  }

  static String _stripLabel(String text, List<String> prefixes) {
    var s = text.trim();
    for (final p in prefixes) {
      final idx = s.indexOf(p);
      if (idx >= 0) {
        s = s.substring(idx + p.length).trim();
        break;
      }
    }
    return s;
  }
}
