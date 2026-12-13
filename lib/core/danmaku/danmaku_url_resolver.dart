import '../models/site_config.dart';
import '../models/vod_item.dart';

/// Resolves a source-provided remote danmaku URL for a playing episode using
/// Kineo's unified source-danmaku contract:
///
/// 1. **Per-episode explicit URL**: `PlayEpisode.danmakuUrl` (e.g. from Apple
///    CMS `vod_danmaku_url` or XML `<danmaku>`), or an explicit HTTP/relative
///    `?danmaku=` / `?danmu=` query parameter on `episode.url`.
/// 2. **Site-level template**: `SiteConfig.danmakuUrl` (from TVBox subscription
///    `sites[].danmaku` or manual site config), supporting placeholders
///    `{vodId}`, `{seriesId}`, `{id}`, `{playId}`, `{episodeId}`, `{epId}`,
///    `{epIndex}`, `{epIndex0}`, `{epNumber}`, `{ep}`, `{season}`, `{epName}`,
///    `{title}`, `{vodName}`, `{year}`, `{playUrl}`, `{url}`, `{siteKey}`.
///    Templates without placeholders either load directly (`.xml`/`.json`) or
///    append `url={playUrl}`.
/// 3. **Legacy `open-apex-source` compatibility**: if neither 1 nor 2 is
///    present and `episode.url` matches `{prefix}/play/{episodeId}.mp4?sid={seriesId}`
///    on the same origin as `site.apiUrl`, derives
///    `{prefix}/danmaku/{seriesId}/{episodeId}.xml` (preserving `/t/<token>`).
class DanmakuSourceUrlResolver {
  const DanmakuSourceUrlResolver._();

  static final RegExp _placeholderRe = RegExp(r'\{([A-Za-z0-9_]+)\}');
  static final RegExp _safeIdRe = RegExp(r'^[A-Za-z0-9_-]+$');
  static final RegExp _mediaExtRe = RegExp(
    r'\.(?:mp4|m3u8|mkv|ts|flv|webm|mov|avi|xml|json)$',
    caseSensitive: false,
  );

  static const Set<String> _requiredPlaceholders = {
    'vodid',
    'seriesid',
    'id',
    'playid',
    'episodeid',
    'epid',
    'playurl',
    'url',
    'title',
    'vodname',
  };

  /// Resolves the best remote danmaku URL for [episode], or `''` if the source
  /// does not supply one.
  static String resolve({
    required VodItem vod,
    required PlayEpisode episode,
    SiteConfig? site,
    int episodeIndex = 0,
    int? episodeNumber,
    int? seasonNumber,
    String cleanTitle = '',
  }) {
    final baseUrl = _firstNonEmpty(site?.apiUrl, episode.url);

    // 1. Per-episode explicit danmaku URL (`vod_danmaku_url` / `<danmaku>`).
    final explicit = _resolveHttpUrl(episode.danmakuUrl, baseUrl: baseUrl);
    if (explicit.isNotEmpty) return explicit;

    // 1b. Explicit query parameter on episode URL (`?danmaku=https://...`).
    final fromQuery = _extractQueryDanmakuUrl(episode.url, baseUrl: baseUrl);
    if (fromQuery.isNotEmpty) return fromQuery;

    // 2. Site-level danmaku URL or placeholder template (`sites[].danmaku`).
    final siteTemplate = (site?.danmakuUrl ?? '').trim();
    if (siteTemplate.isNotEmpty) {
      final resolved = _expandTemplate(
        siteTemplate,
        vod: vod,
        episode: episode,
        baseUrl: baseUrl,
        episodeIndex: episodeIndex,
        episodeNumber: episodeNumber,
        seasonNumber: seasonNumber,
        cleanTitle: cleanTitle,
      );
      if (resolved.isNotEmpty) return resolved;
    }

    // 3. Backward-compatible derivation for un-upgraded open-apex-source
    //    deployments whose play URLs already carry `/play/{epId}.mp4?sid={sid}`.
    return _deriveLegacyOpenApexDanmakuUrl(
      vod: vod,
      episode: episode,
      site: site,
    );
  }

  /// Extracts a stable episode/media identifier from a play URL (e.g. `810001`
  /// from `https://host/t/tok/play/810001.mp4?q=best&sid=710001`, or query
  /// parameter `episodeId`/`epId`/`vid`).
  static String extractPlayId(String playUrl) {
    final trimmed = playUrl.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return '';

    for (final key in const [
      'episodeId',
      'episode_id',
      'epId',
      'ep_id',
      'vid',
    ]) {
      final qVal = (uri.queryParameters[key] ?? '').trim();
      if (qVal.isNotEmpty) return qVal;
    }

    final segs = uri.pathSegments.where((s) => s.trim().isNotEmpty).toList();
    if (segs.isEmpty) return '';
    final last = segs.last.trim();
    final stem = last.replaceFirst(_mediaExtRe, '').trim();
    return stem;
  }

  static String _expandTemplate(
    String rawTemplate, {
    required VodItem vod,
    required PlayEpisode episode,
    required String baseUrl,
    required int episodeIndex,
    required int? episodeNumber,
    required int? seasonNumber,
    required String cleanTitle,
  }) {
    final resolvedTemplate = _resolveTemplateBase(rawTemplate, baseUrl: baseUrl);
    if (resolvedTemplate.isEmpty) return '';

    if (!_placeholderRe.hasMatch(resolvedTemplate)) {
      final parsed = Uri.tryParse(resolvedTemplate);
      if (parsed == null || !(parsed.scheme == 'http' || parsed.scheme == 'https')) {
        return '';
      }
      final lowerPath = parsed.path.toLowerCase();
      if (lowerPath.endsWith('.xml') || lowerPath.endsWith('.json')) {
        return resolvedTemplate;
      }
      final playUrl = episode.url.trim();
      if (!_isHttpUrl(playUrl)) return '';
      final sep = resolvedTemplate.contains('?') ? '&' : '?';
      return '$resolvedTemplate${sep}url=${Uri.encodeQueryComponent(playUrl)}';
    }

    final effectiveTitle =
        cleanTitle.trim().isNotEmpty ? cleanTitle.trim() : vod.title.trim();
    final playId = extractPlayId(episode.url);
    final epNum = episodeNumber ?? (episodeIndex + 1);
    final season = seasonNumber ?? 1;

    final values = <String, String>{
      'vodid': vod.id.trim(),
      'seriesid': vod.id.trim(),
      'id': vod.id.trim(),
      'playid': playId,
      'episodeid': playId,
      'epid': playId,
      'epindex': '${episodeIndex + 1}',
      'index': '${episodeIndex + 1}',
      'epindex0': '$episodeIndex',
      'epnumber': '$epNum',
      'ep': '$epNum',
      'season': '$season',
      'epname': episode.name.trim(),
      'title': effectiveTitle,
      'vodname': effectiveTitle,
      'year': vod.year.trim(),
      'playurl': episode.url.trim(),
      'url': episode.url.trim(),
      'sitekey': vod.siteKey.trim(),
    };

    var invalid = false;
    final expanded = resolvedTemplate.replaceAllMapped(_placeholderRe, (m) {
      final rawKey = (m.group(1) ?? '').toLowerCase();
      if (!values.containsKey(rawKey)) {
        invalid = true;
        return '';
      }
      final val = values[rawKey] ?? '';
      if (val.isEmpty && _requiredPlaceholders.contains(rawKey)) {
        invalid = true;
        return '';
      }
      return Uri.encodeComponent(val);
    });

    if (invalid || !_isHttpUrl(expanded)) return '';
    return expanded;
  }

  static String _deriveLegacyOpenApexDanmakuUrl({
    required VodItem vod,
    required PlayEpisode episode,
    SiteConfig? site,
  }) {
    final playUrl = episode.url.trim();
    if (!_isHttpUrl(playUrl)) return '';
    final epUri = Uri.tryParse(playUrl);
    if (epUri == null) return '';

    final sid = (epUri.queryParameters['sid'] ?? '').trim();
    if (sid.isEmpty || !_safeIdRe.hasMatch(sid)) return '';

    final path = epUri.path;
    final playMarkerIdx = path.lastIndexOf('/play/');
    if (playMarkerIdx < 0) return '';

    final afterPlay = path.substring(playMarkerIdx + '/play/'.length);
    if (afterPlay.isEmpty || afterPlay.contains('/')) return '';
    final lowerAfter = afterPlay.toLowerCase();
    if (!lowerAfter.endsWith('.mp4') && !lowerAfter.endsWith('.m3u8')) {
      return '';
    }
    final episodeId = afterPlay.replaceFirst(_mediaExtRe, '').trim();
    if (episodeId.isEmpty || !_safeIdRe.hasMatch(episodeId)) return '';

    // Verify the play URL belongs to the same origin as the configured site
    // (or matches vod.id when site metadata is unavailable).
    final siteApi = (site?.apiUrl ?? '').trim();
    if (siteApi.isNotEmpty) {
      final siteUri = Uri.tryParse(siteApi);
      if (siteUri == null ||
          siteUri.scheme.toLowerCase() != epUri.scheme.toLowerCase() ||
          siteUri.authority.toLowerCase() != epUri.authority.toLowerCase()) {
        return '';
      }
    } else if (vod.id.trim().isNotEmpty && vod.id.trim() != sid) {
      return '';
    }

    final prefix = path.substring(0, playMarkerIdx);
    return '${epUri.scheme}://${epUri.authority}$prefix/danmaku/'
        '${Uri.encodeComponent(sid)}/${Uri.encodeComponent(episodeId)}.xml';
  }

  static String _resolveTemplateBase(String raw, {required String baseUrl}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (_isHttpUrl(trimmed)) return trimmed;
    if (baseUrl.trim().isEmpty) return '';

    final tokens = <String>[];
    final masked = trimmed.replaceAllMapped(_placeholderRe, (m) {
      final idx = tokens.length;
      tokens.add(m.group(0)!);
      return '__kineo_dm_tpl_${idx}__';
    });

    final resolved = _resolveHttpUrl(masked, baseUrl: baseUrl);
    if (resolved.isEmpty) return '';
    var out = resolved;
    for (var i = 0; i < tokens.length; i++) {
      out = out.replaceAll('__kineo_dm_tpl_${i}__', tokens[i]);
    }
    return out;
  }

  static String _extractQueryDanmakuUrl(
    String playUrl, {
    required String baseUrl,
  }) {
    final uri = Uri.tryParse(playUrl.trim());
    if (uri == null || uri.queryParameters.isEmpty) return '';
    final raw = (uri.queryParameters['danmaku'] ??
            uri.queryParameters['danmu'] ??
            uri.queryParameters['dm'] ??
            '')
        .trim();
    if (raw.isEmpty) return '';
    final lower = raw.toLowerCase();
    if (!lower.startsWith('http://') &&
        !lower.startsWith('https://') &&
        !raw.startsWith('/')) {
      return '';
    }
    return _resolveHttpUrl(raw, baseUrl: baseUrl);
  }

  static String _resolveHttpUrl(String raw, {required String baseUrl}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (_isHttpUrl(trimmed)) return trimmed;
    if (baseUrl.trim().isEmpty) return '';
    try {
      final resolved = Uri.parse(baseUrl.trim()).resolve(trimmed).toString();
      return _isHttpUrl(resolved) ? resolved : '';
    } catch (_) {
      return '';
    }
  }

  static bool _isHttpUrl(String raw) {
    final lower = raw.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  static String _firstNonEmpty(String? a, String? b) {
    final at = (a ?? '').trim();
    if (at.isNotEmpty) return at;
    return (b ?? '').trim();
  }
}
