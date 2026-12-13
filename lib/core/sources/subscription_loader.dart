import 'dart:convert';

import '../models/site_config.dart';
import '../utils/http_client.dart';
import '../utils/json_comment_stripper.dart';
import '../utils/title_cleaner.dart';

/// Parses user-supplied TVBox JSON subscriptions, single Apple CMS API URLs,
/// or custom pan-directory HTML sites. Automatically filters and counts
/// unsupported Android `.jar` (`type: 3` + `csp_*`) spiders without crashing.
class SubscriptionLoader {
  SubscriptionLoader({HttpClient? httpClient})
      : _http = httpClient ?? HttpClient();

  final HttpClient _http;

  static final RegExp _htmlTitleRegex = RegExp(
    r'<title[^>]*>([^<]+)</title>',
    caseSensitive: false,
  );
  static final RegExp _siteKeyCleanRegex = RegExp(r'[^a-z0-9\u4e00-\u9fff]+');
  static final RegExp _siteKeyTrimUnderscoreRegex = RegExp(r'^_+|_+$');

  Future<SubscriptionImportResult> loadFromUrl(
    String rawUrl, {
    int depth = 0,
    Set<String>? visited,
  }) async {
    final url = rawUrl.trim();
    if (url.isEmpty) {
      throw ArgumentError('订阅地址不能为空');
    }
    if (depth > 3) {
      throw const FormatException('多仓订阅嵌套层级超过上限（最多 3 层）');
    }

    final seen = visited ?? <String>{};
    if (!seen.add(url)) {
      throw FormatException('检测到多仓订阅循环引用: $url');
    }

    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
      throw FormatException('无效的订阅或站源地址: $url');
    }

    // Direct Apple CMS API heuristic.
    final lowerUrl = url.toLowerCase();
    if (lowerUrl.contains('/provide/vod')) {
      final isXml = lowerUrl.contains('/at/xml') ||
          lowerUrl.contains('at=xml') ||
          lowerUrl.endsWith('.xml');
      final site = SiteConfig(
        key: _makeSiteKey(uri.host, 0),
        name: uri.host,
        type: isXml ? SiteType.cmsXml : SiteType.cmsJson,
        apiUrl: url,
      );
      return SubscriptionImportResult(sites: [site]);
    }

    final rawText = await _http.getText(url);
    final trimmed = rawText.trimLeft();

    // If the URL returned an XML CMS feed directly.
    if (trimmed.startsWith('<?xml') || trimmed.startsWith('<rss')) {
      final site = SiteConfig(
        key: _makeSiteKey(uri.host, 0),
        name: uri.host,
        type: SiteType.cmsXml,
        apiUrl: url,
      );
      return SubscriptionImportResult(sites: [site]);
    }

    // If the URL returned an HTML website, treat it as a Pan HTML directory site.
    final lowerHead =
        (trimmed.length > 24 ? trimmed.substring(0, 24) : trimmed).toLowerCase();
    if (lowerHead.startsWith('<!doctype html') ||
        lowerHead.startsWith('<html')) {
      final titleMatch = _htmlTitleRegex.firstMatch(rawText);
      final rawTitle = titleMatch?.group(1)?.trim() ?? uri.host;
      final cleanName = TitleCleaner.cleanSiteName(rawTitle);
      final origin = '${uri.scheme}://${uri.authority}';
      final site = SiteConfig(
        key: _makeSiteKey(uri.host, 0),
        name: cleanName.isNotEmpty ? cleanName : uri.host,
        type: SiteType.panHtml,
        apiUrl: origin,
      );
      return SubscriptionImportResult(sites: [site]);
    }

    // Otherwise parse as JSON subscription (or multi-warehouse index).
    final decodedText = JsonCommentStripper.decodeSubscriptionPayload(rawText);
    final decoded = HttpClient.decodeLenientJson(decodedText);

    // Handle TVBox multi-warehouse index (`{"urls": [{"url": "...", "name": "..."}]}`).
    if (decoded is Map &&
        decoded['urls'] is List &&
        decoded['sites'] == null &&
        !_hasDedicatedDuanjuField(decoded)) {
      final urls = decoded['urls'] as List;
      final failedWarnings = <String>[];
      for (final entry in urls) {
        if (entry is Map && entry['url'] != null) {
          final subUrl = _resolveRelativeUrl(url, entry['url'].toString());
          if (subUrl.startsWith('http://') || subUrl.startsWith('https://')) {
            try {
              final nested = await loadFromUrl(
                subUrl,
                depth: depth + 1,
                visited: seen,
              );
              return SubscriptionImportResult(
                sites: nested.sites,
                duanjuSources: nested.duanjuSources,
                lives: nested.lives,
                skippedJarCount: nested.skippedJarCount,
                warnings: [
                  '检测到多仓订阅，已自动加载线路：${entry['name'] ?? subUrl}',
                  ...failedWarnings,
                  ...nested.warnings,
                ],
              );
            } catch (e) {
              failedWarnings.add('备选仓「${entry['name'] ?? subUrl}」加载失败：$e');
            }
          }
        }
      }
      if (failedWarnings.isNotEmpty) {
        return SubscriptionImportResult(warnings: failedWarnings);
      }
    }

    return parseSubscriptionText(rawText, baseUrl: url);
  }

  /// Pure offline parser for TVBox / Kineo subscription text (handles comments,
  /// BOM, Base64 wrapping, `.jar` filtering, and `lives` extraction).
  SubscriptionImportResult parseSubscriptionText(
    String rawText, {
    String? baseUrl,
  }) {
    final cleaned = JsonCommentStripper.decodeSubscriptionPayload(rawText);
    if (cleaned.isEmpty) {
      return const SubscriptionImportResult(
        warnings: ['订阅内容为空'],
      );
    }

    final dynamic root = HttpClient.decodeLenientJson(cleaned);
    if (root is! Map) {
      return const SubscriptionImportResult(
        warnings: ['订阅根节点不是有效的 JSON 对象'],
      );
    }

    // Check if the payload is actually a single Apple CMS JSON response rather
    // than a TVBox subscription file.
    if (root['sites'] == null &&
        !_hasDedicatedDuanjuField(root) &&
        (root['class'] is List || root['list'] is List) &&
        baseUrl != null &&
        baseUrl.isNotEmpty) {
      final uri = Uri.tryParse(baseUrl);
      final host = uri?.host ?? 'cms_site';
      return SubscriptionImportResult(
        sites: [
          SiteConfig(
            key: _makeSiteKey(host, 0),
            name: host,
            type: SiteType.cmsJson,
            apiUrl: baseUrl,
          ),
        ],
      );
    }

    final sites = <SiteConfig>[];
    final duanjuSources = <SiteConfig>[];
    final lives = <LiveSourceConfig>[];
    final warnings = <String>[];
    var skippedJarCount = 0;
    final usedKeys = <String>{};

    void parseSiteList(
      List<dynamic> rawList, {
      required bool forceDuanju,
    }) {
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        if (item is! Map) continue;

        final rawKey = (item['key'] ?? '').toString().trim();
        final rawName = (item['name'] ?? rawKey).toString().trim();
        final cleanName = TitleCleaner.cleanSiteName(rawName);
        final api = (item['api'] ??
                item['apiUrl'] ??
                (forceDuanju ? item['url'] : null) ??
                '')
            .toString()
            .trim();
        final rawDanmaku = (item['danmaku'] ??
                item['danmakuUrl'] ??
                item['danmaku_url'] ??
                item['danmu'] ??
                item['danmuUrl'] ??
                '')
            .toString()
            .trim();
        final rawType = item['type'];
        final ext = _stringifyExt(item['ext']);
        final jarField = (item['jar'] ?? '').toString().trim();

        if (_isUnsupportedAndroidJarSite(rawType, api, jarField)) {
          skippedJarCount++;
          continue;
        }

        final siteType = _detectSiteType(rawType, api);
        if (siteType == null) {
          continue;
        }

        final resolvedApi = _resolveRelativeUrl(baseUrl, api);
        if (!(resolvedApi.startsWith('http://') ||
            resolvedApi.startsWith('https://'))) {
          continue;
        }

        final resolvedDanmaku = rawDanmaku.isNotEmpty
            ? _resolveRelativeTemplateUrl(baseUrl ?? resolvedApi, rawDanmaku)
            : '';
        final effectiveDanmaku = (resolvedDanmaku.startsWith('http://') ||
                resolvedDanmaku.startsWith('https://'))
            ? resolvedDanmaku
            : '';

        final routeToDuanju = forceDuanju || _isExplicitDuanjuSiteEntry(item);
        final targetList = routeToDuanju ? duanjuSources : sites;

        var key = rawKey.isNotEmpty
            ? rawKey
            : _makeSiteKey(
                cleanName,
                i,
                fallbackPrefix: routeToDuanju ? 'duanju' : 'site',
              );
        while (!usedKeys.add(key)) {
          key = '${key}_$i';
        }

        targetList.add(
          SiteConfig(
            key: key,
            name: cleanName.isNotEmpty ? cleanName : key,
            type: siteType,
            apiUrl: resolvedApi,
            danmakuUrl: effectiveDanmaku,
            searchable: _toBool(item['searchable'], defaultValue: true),
            quickSearch: _toBool(item['quickSearch'], defaultValue: true),
            ext: ext,
            order: targetList.length,
            enabled: _toBool(item['enabled'], defaultValue: true),
          ),
        );
      }
    }

    final rawSites = root['sites'];
    if (rawSites is List) {
      parseSiteList(rawSites, forceDuanju: false);
    }

    for (final field in _duanjuFieldKeys) {
      final rawDuanju = root[field];
      if (rawDuanju is List) {
        parseSiteList(rawDuanju, forceDuanju: true);
      }
    }

    final rawLives = root['lives'];
    if (rawLives is List) {
      for (final entry in rawLives) {
        if (entry is! Map) continue;
        _extractLiveSources(entry, baseUrl, lives);
      }
    }

    if (skippedJarCount > 0) {
      final keptTotal = sites.length + duanjuSources.length;
      warnings.add(
        '已自动跳过 $skippedJarCount 个仅限安卓端的 .jar (csp_*) 站源，保留 $keptTotal 个全平台原生兼容站源。',
      );
    }

    return SubscriptionImportResult(
      sites: sites,
      duanjuSources: duanjuSources,
      lives: lives,
      skippedJarCount: skippedJarCount,
      warnings: warnings,
    );
  }

  /// Convenience helper to construct a single custom site (CMS or Pan HTML).
  SiteConfig buildCustomSite({
    required String name,
    required String apiUrl,
    required SiteType type,
    String danmakuUrl = '',
    String? key,
  }) {
    final trimmedUrl = apiUrl.trim();
    final trimmedDanmaku = danmakuUrl.trim();
    final cleanName = TitleCleaner.cleanSiteName(name);
    return SiteConfig(
      key: (key != null && key.trim().isNotEmpty)
          ? key.trim()
          : _makeSiteKey(cleanName.isNotEmpty ? cleanName : trimmedUrl, 0),
      name: cleanName.isNotEmpty ? cleanName : trimmedUrl,
      type: type,
      apiUrl: trimmedUrl,
      danmakuUrl: trimmedDanmaku.isNotEmpty
          ? _resolveRelativeTemplateUrl(trimmedUrl, trimmedDanmaku)
          : '',
    );
  }

  static bool _isUnsupportedAndroidJarSite(
    dynamic rawType,
    String api,
    String jarField,
  ) {
    final lowerApi = api.toLowerCase();
    final typeInt = rawType is num
        ? rawType.toInt()
        : int.tryParse((rawType ?? '').toString());

    if (typeInt == 3) {
      // Standard TVBox Android JAR spider (`type: 3`, `csp_*`, `.jar`, or non-HTTP class).
      if (lowerApi.startsWith('csp_') ||
          lowerApi.endsWith('.jar') ||
          jarField.isNotEmpty ||
          !(lowerApi.startsWith('http://') || lowerApi.startsWith('https://'))) {
        return true;
      }
    }
    if (lowerApi.startsWith('csp_') || lowerApi.endsWith('.jar')) {
      return true;
    }
    return false;
  }

  static SiteType? _detectSiteType(dynamic rawType, String api) {
    final lowerApi = api.toLowerCase();
    if (rawType is String) {
      switch (rawType.trim()) {
        case 'cmsJson':
          return SiteType.cmsJson;
        case 'cmsXml':
          return SiteType.cmsXml;
        case 'panHtml':
          return SiteType.panHtml;
      }
    }

    final typeInt = rawType is num
        ? rawType.toInt()
        : int.tryParse((rawType ?? '').toString());

    if (typeInt == 0) return SiteType.cmsXml;
    if (typeInt == 1 || typeInt == 4) return SiteType.cmsJson;
    if (typeInt == 2) return SiteType.panHtml;

    if (lowerApi.contains('/provide/vod')) {
      if (lowerApi.contains('/at/xml') || lowerApi.contains('at=xml')) {
        return SiteType.cmsXml;
      }
      return SiteType.cmsJson;
    }

    if (lowerApi.startsWith('http://') || lowerApi.startsWith('https://')) {
      if (lowerApi.endsWith('.xml')) return SiteType.cmsXml;
      if (lowerApi.endsWith('.json')) return SiteType.cmsJson;
      return SiteType.panHtml;
    }
    return null;
  }

  static void _extractLiveSources(
    Map<dynamic, dynamic> entry,
    String? baseUrl,
    List<LiveSourceConfig> out,
  ) {
    final rawEpg = (entry['epg'] ?? entry['epgUrl'] ?? '').toString().trim();
    final resolvedEpg =
        rawEpg.isNotEmpty ? _resolveRelativeUrl(baseUrl, rawEpg) : '';
    final effectiveEpg =
        (resolvedEpg.startsWith('http://') || resolvedEpg.startsWith('https://'))
            ? resolvedEpg
            : '';

    final directUrl = (entry['url'] ?? '').toString().trim();
    if (directUrl.isNotEmpty) {
      final resolved = _resolveRelativeUrl(baseUrl, directUrl);
      if (resolved.startsWith('http://') || resolved.startsWith('https://')) {
        final name = (entry['name'] ?? entry['group'] ?? '直播源')
            .toString()
            .trim();
        out.add(
          LiveSourceConfig(
            name: name.isEmpty ? '直播源' : name,
            url: resolved,
            epgUrl: effectiveEpg,
          ),
        );
      }
      return;
    }

    // Legacy TVBox format: `{group: "redirect", channels: [{name: ..., urls: ["proxy://...&ext=<base64>"]}]}'
    final channels = entry['channels'];
    if (channels is List) {
      for (final ch in channels) {
        if (ch is! Map) continue;
        final chName = (ch['name'] ?? '直播源').toString().trim();
        final chRawEpg = (ch['epg'] ?? ch['epgUrl'] ?? '').toString().trim();
        final chResolvedEpg = chRawEpg.isNotEmpty
            ? _resolveRelativeUrl(baseUrl, chRawEpg)
            : effectiveEpg;
        final chEpg = (chResolvedEpg.startsWith('http://') ||
                chResolvedEpg.startsWith('https://'))
            ? chResolvedEpg
            : effectiveEpg;
        final urls = ch['urls'];
        if (urls is! List) continue;
        for (final raw in urls) {
          final s = raw.toString().trim();
          if (s.startsWith('http://') || s.startsWith('https://')) {
            out.add(LiveSourceConfig(name: chName, url: s, epgUrl: chEpg));
          } else if (s.contains('ext=')) {
            final idx = s.indexOf('ext=');
            final b64 = s.substring(idx + 4).split('&').first;
            try {
              final decoded = utf8.decode(base64Decode(b64)).trim();
              final resolved = _resolveRelativeUrl(baseUrl, decoded);
              if (resolved.startsWith('http://') ||
                  resolved.startsWith('https://')) {
                out.add(
                  LiveSourceConfig(name: chName, url: resolved, epgUrl: chEpg),
                );
              }
            } catch (_) {
              // Ignore invalid base64 ext.
            }
          }
        }
      }
    }
  }

  static final RegExp _templateTokenRegex = RegExp(r'\{[A-Za-z0-9_]+\}');

  static String _resolveRelativeUrl(String? baseUrl, String target) {
    final t = target.trim();
    if (t.isEmpty) return '';
    if (t.startsWith('http://') || t.startsWith('https://')) return t;
    if (baseUrl == null || baseUrl.isEmpty) return t;
    try {
      return Uri.parse(baseUrl).resolve(t).toString();
    } catch (_) {
      return t;
    }
  }

  /// Resolves a relative URL template (such as `danmaku/{vodId}/{playId}.xml`)
  /// against [baseUrl] without percent-encoding `{placeholder}` tokens.
  static String _resolveRelativeTemplateUrl(String? baseUrl, String target) {
    final t = target.trim();
    if (t.isEmpty) return '';
    if (t.startsWith('http://') || t.startsWith('https://')) return t;
    if (baseUrl == null || baseUrl.isEmpty) return t;
    final tokens = <String>[];
    final masked = t.replaceAllMapped(_templateTokenRegex, (m) {
      final idx = tokens.length;
      tokens.add(m.group(0)!);
      return '__kineo_tpl_${idx}__';
    });
    final resolved = _resolveRelativeUrl(baseUrl, masked);
    var out = resolved;
    for (var i = 0; i < tokens.length; i++) {
      out = out.replaceAll('__kineo_tpl_${i}__', tokens[i]);
    }
    return out;
  }

  static String _stringifyExt(dynamic ext) {
    if (ext == null) return '';
    if (ext is String) return ext;
    try {
      return jsonEncode(ext);
    } catch (_) {
      return ext.toString();
    }
  }

  static bool _toBool(dynamic value, {required bool defaultValue}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final l = value.trim().toLowerCase();
      if (l == '1' || l == 'true') return true;
      if (l == '0' || l == 'false') return false;
    }
    return defaultValue;
  }

  static const List<String> _duanjuFieldKeys = [
    'duanjuSources',
    'duanju_sources',
    'duanjus',
    'duanju',
    'shortDramas',
    'short_dramas',
  ];

  static bool _hasDedicatedDuanjuField(Map<dynamic, dynamic> root) {
    for (final key in _duanjuFieldKeys) {
      if (root[key] is List) return true;
    }
    return false;
  }

  static bool _isExplicitDuanjuSiteEntry(Map<dynamic, dynamic> item) {
    if (_toBool(item['isDuanju'], defaultValue: false) ||
        _toBool(item['duanju'], defaultValue: false) ||
        _toBool(item['isShortDrama'], defaultValue: false)) {
      return true;
    }
    for (final raw in [item['category'], item['kind'], item['scope']]) {
      final tag = (raw ?? '').toString().trim().toLowerCase();
      if (tag == 'duanju' ||
          tag == 'short_drama' ||
          tag == 'shortdrama' ||
          tag == '短剧') {
        return true;
      }
    }
    return false;
  }

  static String _makeSiteKey(
    String seed,
    int index, {
    String fallbackPrefix = 'site',
  }) {
    final normalized = seed
        .toLowerCase()
        .replaceAll(_siteKeyCleanRegex, '_')
        .replaceAll(_siteKeyTrimUnderscoreRegex, '');
    if (normalized.isEmpty) return '${fallbackPrefix}_$index';
    return normalized;
  }
}
