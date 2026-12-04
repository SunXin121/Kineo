import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../cloud/local_stream_proxy.dart';
import '../cloud/pan_resolver.dart';
import '../models/site_config.dart';
import '../models/vod_item.dart';
import '../utils/doh_resolver.dart';
import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';

/// Generic MacCMS pan-directory HTML parser (`package:html`) supporting
/// mainstream themes (`module-poster-item`, `module-item`, `module-card-item`,
/// `stui-vodlist__box`, `vodlist_item`, `myui-vodlist__box`).
/// Extracts categories, paginated lists, search results, detail metadata,
/// and all embedded Quark / UC cloud share links with passcodes.
class PanSiteEngine {
  PanSiteEngine({
    HttpClient? httpClient,
    this.imageProxy,
  }) : _http = httpClient ?? HttpClient();

  final LocalStreamProxy? imageProxy;

  static final RegExp _typeIdRegex = RegExp(
    r'(?:/vodtype/|/type/|/vodshow/|/show/|/type/id/)(\d+)',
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

  final HttpClient _http;
  final Map<String, int> _preferredSearchRouteIndex = {};

  Future<String> _fetchHtml(String url, SiteConfig site) async {
    final headers = <String, String>{
      'Referer': site.apiUrl,
      'User-Agent': DohResolver.compatUserAgent,
    };
    final html = await _http.getTextWithDohBypass(url, headers: headers);
    if (html.trim().length < 200) {
      return _http.getTextWithDohBypass(
        url,
        headers: headers,
        forceBypass: true,
      );
    }
    return html;
  }

  Future<HomePageData> fetchHome(SiteConfig site) async {
    final html = await _fetchHtml(site.apiUrl, site);
    final data = parseHomeHtml(html, site);
    final proxied = await _maybeProxyItems(data.items, site);
    return HomePageData(categories: data.categories, items: proxied);
  }

  Future<List<VodItem>> fetchCategory(
    SiteConfig site,
    String typeId, {
    int page = 1,
  }) async {
    final base = _normalizeOrigin(site.apiUrl);
    final candidates = <String>[
      if (page <= 1) '$base/vodtype/$typeId.html',
      '$base/vodshow/$typeId--------$page---.html',
      '$base/index.php/vod/type/id/$typeId/page/$page.html',
      '$base/vodtype/$typeId-$page.html',
    ];

    for (final url in candidates) {
      try {
        final html = await _fetchHtml(url, site);
        final items = parseCardListHtml(html, site);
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
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final base = _normalizeOrigin(site.apiUrl);

    final primary = await _searchWithKeyword(site, base, kw, page: page);
    if (primary.items.isNotEmpty) {
      return await _maybeProxyItems(primary.items, site);
    }

    if (page <= 1 && primary.validRouteIndex != null) {
      final fallback = TitleCleaner.extractMainTitleFallback(kw);
      if (fallback != null && fallback != kw) {
        final fbRes = await _searchWithKeyword(
          site,
          base,
          fallback,
          page: page,
          onlyRouteIndex: primary.validRouteIndex,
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
      // Mainstream MacCMS pan themes (huajuan, labi, huban, kuaiying, etc.)
      // declare `/index.php/vod/search.html` in their homepage `<form>`; try
      // that first to skip guaranteed 404 probes on `/vodsearch/`.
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
  }) async {
    final encoded = Uri.encodeQueryComponent(kw);
    final candidates = _buildSearchRouteCandidates(site, base, encoded, page);

    for (final candidate in candidates) {
      if (onlyRouteIndex != null && candidate.routeIndex != onlyRouteIndex) {
        continue;
      }
      try {
        final html = await _fetchHtml(candidate.url, site);
        final items = parseSearchHtml(html, site);
        final lower = html.toLowerCase();
        final looksValidHtml = lower.contains('<html') ||
            lower.contains('<body') ||
            lower.contains('vod');
        if (items.isNotEmpty) {
          _preferredSearchRouteIndex[site.key] = candidate.routeIndex;
          return (items: items, validRouteIndex: candidate.routeIndex);
        }
        // A valid 200 OK search HTML page with 0 items means this site's search
        // route works and genuinely has 0 hits for this keyword; stop trying
        // fallback 404 route templates.
        if (looksValidHtml) {
          _preferredSearchRouteIndex[site.key] = candidate.routeIndex;
          return (
            items: const <VodItem>[],
            validRouteIndex: candidate.routeIndex,
          );
        }
      } catch (_) {
        // Try next MacCMS search route.
      }
    }
    return (items: const <VodItem>[], validRouteIndex: null);
  }

  Future<VodItem?> fetchDetail(SiteConfig site, String vodIdOrPath) async {
    final detailUrl = _buildDetailUrl(site.apiUrl, vodIdOrPath);
    final html = await _fetchHtml(detailUrl, site);
    final item = parseDetailHtml(html, site, vodIdOrPath);
    return _maybeProxySingleItem(item, site);
  }

  // ---------------------------------------------------------------------------
  // Pure HTML Parsers (exposed for offline unit testing)
  // ---------------------------------------------------------------------------

  HomePageData parseHomeHtml(String html, SiteConfig site) {
    final doc = html_parser.parse(html);
    final categories = _extractCategories(doc);
    final items = _extractCardsFromDocument(doc, site);
    return HomePageData(categories: categories, items: items);
  }

  List<VodItem> parseCardListHtml(String html, SiteConfig site) {
    final doc = html_parser.parse(html);
    return _extractCardsFromDocument(doc, site);
  }

  List<VodItem> parseSearchHtml(String html, SiteConfig site) {
    final doc = html_parser.parse(html);
    final results = <VodItem>[];
    final seenIds = <String>{};

    // MacCMS search pages commonly use `.module-card-item` alongside poster cards.
    final searchCards = doc.querySelectorAll(
      '.module-card-item, .module-search-item, .stui-vodlist__media li, '
      '.module-poster-item, .module-item, .stui-vodlist__box, .vodlist_item, .myui-vodlist__box',
    );
    for (final card in searchCards) {
      final item = _parseCardElement(card, site);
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
    final posterUrl = _resolveImageUrl(site.apiUrl, _extractImageSrc(posterEl));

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
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    var year = '';
    var area = '';
    var director = '';
    var actor = '';
    var remarks = '';
    var score = '';

    // Parse `.module-info-item` / `.video-info-items` / `.stui-content__detail p` rows.
    final infoRows = doc.querySelectorAll(
      '.module-info-item, .video-info-items, .stui-content__detail p, .myui-content__detail p',
    );
    for (final row in infoRows) {
      final text = row.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isEmpty) continue;
      if (director.isEmpty && (text.contains('导演') || text.contains('Director'))) {
        director = _stripLabel(text, ['导演：', '导演:', 'Director:']);
      } else if (actor.isEmpty && (text.contains('主演') || text.contains('演员'))) {
        actor = _stripLabel(text, ['主演：', '主演:', '演员：', '演员:']);
      } else if (remarks.isEmpty && (text.contains('状态') || text.contains('备注') || text.contains('集数'))) {
        remarks = TitleCleaner.cleanRemarks(
          _stripLabel(text, ['状态：', '状态:', '备注：', '备注:', '集数：', '集数:']),
        );
      } else if (score.isEmpty && (text.contains('豆瓣') || text.contains('评分'))) {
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

    // Also inspect tag chips (`.module-info-tag-link`) for year & area.
    final tagLinks = doc.querySelectorAll('.module-info-tag-link a, .module-info-tag a');
    for (final a in tagLinks) {
      final t = a.text.trim();
      if (t.isEmpty) continue;
      if (year.isEmpty && RegExp(r'^(?:19|20)\d{2}$').hasMatch(t)) {
        year = t;
      } else if (area.isEmpty && !RegExp(r'^\d+$').hasMatch(t) && t.length <= 8) {
        area = t;
      }
    }

    final playSources = _extractPanPlaySources(doc, html);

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

  List<VodCategory> _extractCategories(Document doc) {
    final categories = <VodCategory>[];
    final seenIds = <String>{};

    final anchors = doc.querySelectorAll(
      'nav a, header a, .nav a, .navbar a, .module-tab-items-box a, '
      '.stui-header__menu a, .myui-header__menu a',
    );
    for (final a in anchors) {
      final href = (a.attributes['href'] ?? '').trim();
      final name = a.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (href.isEmpty || name.isEmpty || name.length > 12) continue;
      if (name == '首页' || name == '主页' || name == '留言' || name == '专题') {
        continue;
      }
      final match = _typeIdRegex.firstMatch(href);
      if (match == null) continue;
      final typeId = match.group(1) ?? '';
      if (typeId.isNotEmpty && seenIds.add(typeId)) {
        categories.add(VodCategory(typeId: typeId, typeName: name));
      }
    }
    return categories;
  }

  List<VodItem> _extractCardsFromDocument(Document doc, SiteConfig site) {
    final items = <VodItem>[];
    final seenIds = <String>{};

    final cards = doc.querySelectorAll(
      '.module-poster-item, .module-item, .stui-vodlist__box, '
      '.vodlist_item, .myui-vodlist__box, .hl-list-item, .public-list-box',
    );

    for (final card in cards) {
      final item = _parseCardElement(card, site);
      if (item != null && seenIds.add(item.id)) {
        items.add(item);
      }
    }
    return items;
  }

  VodItem? _parseCardElement(Element card, SiteConfig site) {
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

    final img = card.querySelector('img');
    var rawPic = _extractImageSrc(img);
    if (rawPic.isEmpty) {
      rawPic = _extractImageSrc(anchor);
    }
    final posterUrl = _resolveImageUrl(site.apiUrl, rawPic);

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

    return VodItem(
      id: id,
      siteKey: site.key,
      siteName: site.name,
      title: title,
      posterUrl: posterUrl,
      remarks: TitleCleaner.cleanRemarks(rawRemarks),
      year: year,
    );
  }

  List<PlaySource> _extractPanPlaySources(Document doc, String rawHtml) {
    final quarkEpisodes = <PlayEpisode>[];
    final ucEpisodes = <PlayEpisode>[];
    final seenLinks = <String>{};

    void addParsedLink(ParsedPanLink parsed, {String? label}) {
      final key = '${parsed.provider.id}:${parsed.pwdId}';
      if (!seenLinks.add(key)) return;
      final epName = (label != null && label.trim().isNotEmpty)
          ? label.trim()
          : '${parsed.provider.displayName} #${(parsed.provider == PanProvider.quark ? quarkEpisodes.length : ucEpisodes.length) + 1}';
      final ep = PlayEpisode(
        name: epName,
        url: parsed.canonicalUrl,
        passcode: parsed.passcode,
        panProvider: parsed.provider.id,
      );
      if (parsed.provider == PanProvider.quark) {
        quarkEpisodes.add(ep);
      } else {
        ucEpisodes.add(ep);
      }
    }

    // 1. Structured download rows (`.module-row-one`, `.download-item`, etc.)
    final rows = doc.querySelectorAll(
      '.module-row-one, .module-row-info, .download-item, .downlist li',
    );
    for (final row in rows) {
      final rowText = row.text;
      final label = _firstNonEmpty([
        row.querySelector('.module-row-title h4')?.text,
        row.querySelector('.module-row-title')?.text,
        row.querySelector('h4')?.text,
      ]);
      final rowHtml = row.outerHtml;
      final found = PanResolver.extractPanLinksFromText('$rowHtml $rowText');
      for (final link in found) {
        addParsedLink(link, label: label);
      }
    }

    // 2. Direct anchor tags & clipboard attributes anywhere on the detail page.
    for (final el in doc.querySelectorAll('a[href], [data-clipboard-text]')) {
      final href = (el.attributes['href'] ?? '').trim();
      final clip = (el.attributes['data-clipboard-text'] ?? '').trim();
      final parentText = el.parent?.text ?? '';
      final combined = '$href $clip $parentText';
      final found = PanResolver.extractPanLinksFromText(combined);
      for (final link in found) {
        final rawLabel = el.attributes['title'] ?? el.text.trim();
        final label = (rawLabel.isNotEmpty &&
                !rawLabel.startsWith('http') &&
                !rawLabel.contains('复制') &&
                rawLabel.length <= 40)
            ? rawLabel
            : null;
        addParsedLink(link, label: label);
      }
    }

    // 3. Fallback full-HTML regex sweep (catches links embedded in inline JS/text).
    for (final link in PanResolver.extractPanLinksFromText(rawHtml)) {
      addParsedLink(link);
    }

    final sources = <PlaySource>[];
    if (quarkEpisodes.isNotEmpty) {
      sources.add(PlaySource(name: '夸克网盘', episodes: quarkEpisodes));
    }
    if (ucEpisodes.isNotEmpty) {
      sources.add(PlaySource(name: 'UC 网盘', episodes: ucEpisodes));
    }
    return sources;
  }

  static String _extractVodId(String href) {
    final trimmed = href.trim();
    if (trimmed.isEmpty) return '';
    // Normalize MacCMS play links (often emitted on search cards) to detail
    // pages so every Pan directory site reliably exposes all cloud share links.
    final playIdMatch = RegExp(
      r'^(?:/index\.php)?/vod/play/id/(\d+)(?:/|\.)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (playIdMatch != null) {
      return '/index.php/vod/detail/id/${playIdMatch.group(1)}.html';
    }
    final vodPlayMatch = RegExp(
      r'^/vodplay/(\d+)(?:-|\.)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (vodPlayMatch != null) {
      return '/voddetail/${vodPlayMatch.group(1)}.html';
    }

    // Prefer preserving the original relative detail path so non-standard
    // MacCMS URL schemes (`/detail/x.html`, `/index.php/vod/detail/id/x.html`,
    // `/voddetail/x.html`) resolve accurately without guessing.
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
    if (RegExp(r'^\d+$').hasMatch(vodIdOrPath)) {
      return '$origin/voddetail/$vodIdOrPath.html';
    }
    return '$origin/$vodIdOrPath';
  }

  static String _normalizeOrigin(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) {
      return url.replaceAll(RegExp(r'/+$'), '');
    }
    return '${uri.scheme}://${uri.authority}';
  }

  static String _extractImageSrc(Element? el) {
    if (el == null) return '';
    for (final attr in const ['data-original', 'data-src', 'data-echo', 'src']) {
      final val = (el.attributes[attr] ?? '').trim();
      if (val.isNotEmpty && !val.startsWith('data:image')) {
        return val;
      }
    }
    final style = (el.attributes['style'] ?? '').trim();
    if (style.isNotEmpty) {
      final m = _bgImageUrlRegex.firstMatch(style);
      if (m != null) return (m.group(1) ?? '').trim();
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

  static String _resolveImageUrl(String baseUrl, String src) {
    var s = src.trim();
    if (s.isEmpty) return '';
    // Unwrap MacCMS `/db.php?url=https://img*.doubanio.com/...` image proxies
    // so posters load directly without bouncing through a WAF-protected site.
    final dbIdx = s.indexOf('/db.php?url=');
    if (dbIdx >= 0) {
      final inner = s.substring(dbIdx + '/db.php?url='.length).trim();
      if (inner.startsWith('http://') || inner.startsWith('https://')) {
        return inner;
      }
    }
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    if (s.startsWith('//')) return 'https:$s';
    try {
      return Uri.parse(baseUrl).resolve(s).toString();
    } catch (_) {
      return s;
    }
  }

  static String _firstNonEmpty(List<String?> candidates) {
    for (final c in candidates) {
      final t = (c ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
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
