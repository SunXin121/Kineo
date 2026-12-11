import 'dart:collection';

/// Sanitizes poster URLs extracted from MacCMS HTML, CMS JSON/XML feeds, and
/// metadata scrapers so lazy-load placeholders (1x1 transparent GIFs, `lazy.svg`,
/// `loading.png`, `nopic.jpg`, bare `/`, etc.) are rejected cleanly as `""`.
abstract final class PosterUrlSanitizer {
  static const int _maxCacheEntries = 4096;

  /// TVBox-style inline request header suffixes sometimes appended to poster URLs
  /// (e.g. `?@Referer=https://... @User-Agent=Mozilla/5.0 ...`).
  static final RegExp _tvboxHeaderSuffixRegex = RegExp(
    r'[?&#]?@(?:Referer|User-Agent|Headers|Cookie)=.*$',
    caseSensitive: false,
  );

  static final RegExp _placeholderTokenRegex = RegExp(
    r'(?:^|[/_.\-?&=])(?:'
    r'blank\.(?:gif|png|jpe?g|webp|svg)|'
    r'lazyload(?:[._\-]|$)|'
    r'lazy\.(?:gif|png|jpe?g|webp|svg)|'
    r'lazy_|'
    r'loading[._\-]|'
    r'loading$|'
    r'load\.(?:gif|png|svg)|'
    r'no[_-]?pic(?:[._\-]|$)|'
    r'no[_-]?img(?:[._\-]|$)|'
    r'no[_-]?image(?:[._\-]|$)|'
    r'none\.(?:gif|png|jpe?g|webp|svg)|'
    r'default\.(?:gif|png|jpe?g|webp|svg)|'
    r'default[_-](?:pic|img|cover|poster)|'
    r'1x1(?:[._\-]|$)|'
    r'spacer\.(?:gif|png)|'
    r'pixel\.(?:gif|png)|'
    r'transparent\.(?:gif|png)|'
    r'empty\.(?:gif|png)|'
    r'placeholder\.(?:gif|png|jpe?g|webp|svg)'
    r')',
    caseSensitive: false,
  );

  /// Known site-wide static fallback images used by pan directory themes as the
  /// initial `<img src="...">` before lazy loading replaces it.
  static const List<String> _knownStaticPlaceholderSubstrings = [
    'cos.ffnews.cn/feedback/',
  ];

  static final LinkedHashMap<String, bool> _placeholderCache = LinkedHashMap();
  static final LinkedHashMap<String, String> _sanitizeCache = LinkedHashMap();

  /// Returns `true` when [rawUrl] is empty, a `data:` URI, a bare root path, or
  /// matches a known MacCMS / theme lazy-load placeholder pattern.
  static bool isPlaceholderUrl(String rawUrl) {
    final s = rawUrl.trim();
    if (s.isEmpty) return true;

    final cached = _placeholderCache.remove(s);
    if (cached != null) {
      _placeholderCache[s] = cached;
      return cached;
    }

    final result = _computeIsPlaceholderUrl(s);
    _placeholderCache[s] = result;
    if (_placeholderCache.length > _maxCacheEntries) {
      _placeholderCache.remove(_placeholderCache.keys.first);
    }
    return result;
  }

  static bool _computeIsPlaceholderUrl(String s) {
    final lower = s.toLowerCase();

    if (lower.startsWith('data:') ||
        lower.startsWith('javascript:') ||
        lower.startsWith('about:') ||
        lower.startsWith('blob:')) {
      return true;
    }
    if (lower == '/' || lower == '#' || lower == '.' || lower == './') {
      return true;
    }
    for (final marker in _knownStaticPlaceholderSubstrings) {
      if (lower.contains(marker)) return true;
    }
    if (_placeholderTokenRegex.hasMatch(lower)) {
      return true;
    }

    final uri = Uri.tryParse(s);
    if (uri != null && uri.hasScheme) {
      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return true;
      if (uri.host.isEmpty) return true;
      // Reject bare origin URLs (e.g. `src="/"` resolved to `https://site.com/`).
      final path = uri.path.trim();
      if ((path.isEmpty || path == '/') && !uri.hasQuery) {
        return true;
      }
    }
    return false;
  }

  /// Normalizes and validates a poster URL, unwrapping `/db.php?url=...`
  /// proxies, stripping TVBox `@Referer`/`@User-Agent` suffixes, resolving
  /// relative paths against [baseUrl], and returning `""` for placeholders.
  static String sanitize(String rawUrl, {String baseUrl = ''}) {
    final trimmedRaw = rawUrl.trim();
    if (trimmedRaw.isEmpty) return '';
    final trimmedBase = baseUrl.trim();
    final cacheKey =
        trimmedBase.isEmpty ? trimmedRaw : '$trimmedBase\x00$trimmedRaw';

    final cached = _sanitizeCache.remove(cacheKey);
    if (cached != null) {
      _sanitizeCache[cacheKey] = cached;
      return cached;
    }

    final result = _computeSanitize(trimmedRaw, trimmedBase);
    _sanitizeCache[cacheKey] = result;
    if (_sanitizeCache.length > _maxCacheEntries) {
      _sanitizeCache.remove(_sanitizeCache.keys.first);
    }
    return result;
  }

  static String _computeSanitize(String trimmedRaw, String trimmedBase) {
    var s = trimmedRaw;
    if (s.contains('&amp;')) {
      s = s.replaceAll('&amp;', '&').trim();
    }
    if (isPlaceholderUrl(s)) return '';

    // Unwrap MacCMS `/db.php?url=https://img*.doubanio.com/...` image proxies
    // so posters load directly without bouncing through a WAF-protected site.
    final dbIdx = s.indexOf('/db.php?url=');
    if (dbIdx >= 0) {
      var inner = s.substring(dbIdx + '/db.php?url='.length).trim();
      if (inner.startsWith('http%3A') ||
          inner.startsWith('https%3A') ||
          inner.startsWith('http%3a') ||
          inner.startsWith('https%3a')) {
        try {
          inner = Uri.decodeComponent(inner).trim();
        } catch (_) {}
      }
      if (inner.startsWith('http://') || inner.startsWith('https://')) {
        s = inner;
      }
    }

    // Strip TVBox inline header syntax (`?@Referer=... @User-Agent=...`) which
    // contains unescaped spaces and breaks standard HTTP image loaders.
    if (s.contains('@')) {
      s = s.replaceFirst(_tvboxHeaderSuffixRegex, '').trim();
    }
    while (s.endsWith('?') || s.endsWith('&') || s.endsWith('#')) {
      s = s.substring(0, s.length - 1).trim();
    }
    if (isPlaceholderUrl(s)) return '';

    String resolved;
    if (s.startsWith('http://') || s.startsWith('https://')) {
      resolved = s;
    } else if (s.startsWith('//')) {
      resolved = 'https:$s';
    } else if (trimmedBase.isNotEmpty) {
      try {
        resolved = Uri.parse(trimmedBase).resolve(s).toString();
      } catch (_) {
        resolved = s;
      }
    } else {
      resolved = s;
    }

    if (isPlaceholderUrl(resolved)) return '';
    return resolved;
  }
}
