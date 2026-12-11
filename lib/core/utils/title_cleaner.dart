import 'dart:collection';

class ParsedTitle {
  const ParsedTitle({
    required this.cleanTitle,
    required this.year,
    required this.season,
    required this.cacheKey,
  });

  final String cleanTitle;
  final String year;
  final String season;
  final String cacheKey;
}

/// Faithful cross-platform Dart port of Kineo's battle-tested title/remark cleaner,
/// optimized with hoisted compiled RegExps, bounded O(1) LRU memoization, and
/// zero-allocation natural episode comparison.
abstract final class TitleCleaner {
  static const int _maxParseCache = 2048;
  static const int _maxCleanCache = 2048;
  static const int _maxKeyCache = 4096;
  static const int _maxRemarksCache = 2048;

  static final RegExp _yearPattern = RegExp(
    r'(?:^|[\s(\[（【\-_/·])((?:19|20)\d{2})(?:$|[\s)\]）】\-_/·年])',
  );
  static final RegExp _seasonPattern = RegExp(
    r'(第[一二三四五六七八九十\d]+季|S\d{1,2}|Season\s*\d+)',
    caseSensitive: false,
  );
  static final RegExp _bracketNoise = RegExp(
    r'[\[【(（<《][^\]】)）>》]*(?:4K|2160P|1080P|720P|HDR|DV|杜比|高码|蓝光|原盘|国语|粤语|中字|双语|抢先|TC|TS|HD|BD|WEB|更新|全\d+集|完结|未删减|修复|重制|加长|无水印|独播|臻彩|高帧|60帧|扫码|夸父|夸克|阿里|UC|网盘|测速|线路|弹幕)[^\]】)）>》]*[\]】)）>》]',
    caseSensitive: false,
  );
  static final RegExp _angleTag = RegExp(r'<[^>]*>');
  static final RegExp _squareTag = RegExp(r'[【\[][^】\]]*[】\]]');
  static final RegExp _parenNoise = RegExp(
    r'[（(][^）)]*(?:修复|扫码|更新|公告|线路|网盘|测速|备用|防走丢|切勿|推荐)[^）)]*[）)]',
  );
  static final RegExp _trailingNoise = RegExp(
    r'(?:[\s\-_/|·]+(?:(?:4K|2160P|1080P|720P|HDR\d*|DV|高码率?|蓝光|原盘|国语|粤语|中字|双语|中英|抢先版?|HD|BD|WEB-?DL|更新至?\d+集?|全\d+集|已?完结|未删减版?|高清|超清|臻彩|杜比视界|60帧)+))+\s*$',
    caseSensitive: false,
  );
  static final RegExp _trailingYear = RegExp(
    r'\s*[(（]\s*(?:19|20)\d{2}\s*[)）]\s*$',
  );
  static final RegExp _zeroRemark = RegExp(
    r'^(?:(?:评分|豆瓣评分|豆瓣|TMDB|IMDb|热度)?\s*[:：]?\s*★?\s*0+(?:\.0+)?\s*(?:分|集)?|更新至?0+集?|第0+集|null|none|n/a|nan|暂无|未知|-+|—+)$',
    caseSensitive: false,
  );
  static final RegExp _pureRatingRemark = RegExp(
    r'^(?:(?:豆瓣|评分|IMDb|TMDB)?\s*[:：]?\s*★?\s*(?:\d(?:\.\d{1,2})?|10(?:\.0{1,2})?)\s*分?)$',
    caseSensitive: false,
  );
  static final RegExp _scorePattern = RegExp(
    r'(?:(?:豆瓣评分|豆瓣|评分|IMDb|TMDB)?\s*[:：]?\s*★?\s*)(10(?:\.0{1,2})?|\d(?:\.\d{1,2})?)\s*分?',
    caseSensitive: false,
  );
  static final RegExp _siteSep = RegExp(r'\s*[|｜]\s*');
  static final RegExp _keyStrip = RegExp(
    r'''[\s\p{P}\p{S}：:，,。·—\-_！？!？（）()\[\]【】《》<>"'“”‘’]+''',
    unicode: true,
  );
  static final RegExp _multiSpace = RegExp(r'\s{2,}');
  static final RegExp _edgeDecor = RegExp(r'^[\-_/|·\s]+|[\-_/|·\s]+$');
  static final RegExp _genreTokenSplit = RegExp(r'[\s/|,，、·]+');
  static final RegExp _episodeRemarkHint =
      RegExp(r'(?:更新|全\d+集|第\d+集|集|期|话|季)');
  static final RegExp _ratingRemarkHint =
      RegExp(r'(?:评分|豆瓣|IMDb|TMDB|分|★)', caseSensitive: false);
  static final RegExp _peopleSplit = RegExp(r'[/／,，、|｜]+');
  static final RegExp _mainTitleFallbackSep =
      RegExp(r'[：:]|\s+[-—·]\s+|[（(]');

  static final LinkedHashMap<String, ParsedTitle> _parseCache = LinkedHashMap();
  static final LinkedHashMap<String, String> _cleanTitleCache = LinkedHashMap();
  static final LinkedHashMap<String, String> _normalizeKeyCache =
      LinkedHashMap();
  static final LinkedHashMap<String, String> _cleanRemarksCache =
      LinkedHashMap();

  static ParsedTitle parse(String rawTitle, [String rawYear = '']) {
    final s = rawTitle.trim();
    final y = rawYear.trim();
    final memoKey = y.isEmpty ? s : '$s\x00$y';

    final cached = _parseCache.remove(memoKey);
    if (cached != null) {
      _parseCache[memoKey] = cached;
      return cached;
    }

    var year = extractYear(y);
    if (year.isEmpty) year = extractYear(s);

    var season = '';
    final sm = _seasonPattern.firstMatch(s);
    if (sm != null) season = (sm.group(1) ?? '').trim();

    var cleaned = cleanTitle(s);
    if (cleaned.isEmpty) cleaned = s;

    final norm = normalizeKey(cleaned);
    final result = ParsedTitle(
      cleanTitle: cleaned,
      year: year,
      season: season,
      cacheKey: '$norm|$year',
    );
    _parseCache[memoKey] = result;
    if (_parseCache.length > _maxParseCache) {
      _parseCache.remove(_parseCache.keys.first);
    }
    return result;
  }

  static String cleanTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';

    final cached = _cleanTitleCache.remove(trimmed);
    if (cached != null) {
      _cleanTitleCache[trimmed] = cached;
      return cached;
    }

    var s = trimmed;
    if (s.contains('<')) s = s.replaceAll(_angleTag, ' ');
    s = s.replaceAll(_bracketNoise, ' ');
    if (s.contains('(') || s.contains('（')) s = s.replaceAll(_parenNoise, ' ');
    s = s.replaceAll(_trailingYear, '');
    s = s.replaceAll(_trailingNoise, '');
    s = s.replaceAll(_trailingYear, '');
    s = s.replaceAll(_multiSpace, ' ').trim();
    s = s.replaceAll(_edgeDecor, '').trim();
    final result = s.isEmpty ? trimmed : s;

    _cleanTitleCache[trimmed] = result;
    if (_cleanTitleCache.length > _maxCleanCache) {
      _cleanTitleCache.remove(_cleanTitleCache.keys.first);
    }
    return result;
  }

  /// Cleans a media title specifically for Douban / TMDB metadata lookup.
  static String cleanTitleForDouban(String raw) {
    return cleanTitle(raw);
  }

  static String cleanSiteName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    var s = trimmed;
    s = s.replaceAll(_angleTag, ' ');
    s = s.replaceAll(_parenNoise, ' ');
    s = s.replaceAll(_squareTag, ' ');
    final parts = s.split(_siteSep);
    var best = '';
    for (final p in parts) {
      final t = p.trim();
      if (t.isNotEmpty) {
        best = t;
        break;
      }
    }
    best = best.replaceAll(_multiSpace, ' ').replaceAll(_edgeDecor, '').trim();
    if (best.isEmpty) {
      best = raw.replaceAll(_angleTag, '').trim();
    }
    return best;
  }

  /// Strips HTML/angle tags and suppresses garbage zero badges (`0`, `0.0`, `评分: 0`, `豆瓣: 0`).
  static String cleanRemarks(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';

    final cached = _cleanRemarksCache.remove(trimmed);
    if (cached != null) {
      _cleanRemarksCache[trimmed] = cached;
      return cached;
    }

    final s = trimmed.contains('<')
        ? trimmed.replaceAll(_angleTag, '').trim()
        : trimmed;
    final result = isValidRemark(s) ? s : '';

    _cleanRemarksCache[trimmed] = result;
    if (_cleanRemarksCache.length > _maxRemarksCache) {
      _cleanRemarksCache.remove(_cleanRemarksCache.keys.first);
    }
    return result;
  }

  static bool isValidRemark(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return false;
    return !_zeroRemark.hasMatch(s);
  }

  static bool isPureRatingRemark(String raw) {
    if (raw.trim().isEmpty) return false;
    final s = cleanRemarks(raw);
    return s.isNotEmpty && _pureRatingRemark.hasMatch(s);
  }

  /// Returns true when [remarks] duplicates [genres] (for example,
  /// `genres: ['剧情', '爱情']` and `remarks: '剧情 爱情'` or `'剧情/爱情'`).
  static bool isDuplicateRemarks(String remarks, Iterable<String> genres) {
    final cleaned = cleanRemarks(remarks).trim();
    if (cleaned.isEmpty) return true;
    final normalizedGenres = genres
        .expand((g) => g.split(_genreTokenSplit))
        .map((g) => g.trim().toLowerCase())
        .where((g) => g.isNotEmpty)
        .toList();
    if (normalizedGenres.isEmpty) return false;
    final genreSet = normalizedGenres.toSet();
    final joined = normalizedGenres.join(' ');
    if (cleaned.toLowerCase() == joined) return true;
    final tokens = cleaned
        .split(_genreTokenSplit)
        .map((t) => t.trim().toLowerCase())
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return true;
    return tokens.every(genreSet.contains);
  }

  /// Extracts a valid score in `(0.05, 10.0]`, returning `null` for `0` / `0.0` / invalid text.
  static double? extractScore(String raw) {
    final cleaned = cleanRemarks(raw);
    if (cleaned.isEmpty) return null;

    // Direct numeric check first.
    final direct = double.tryParse(cleaned);
    if (direct != null) {
      if (direct > 0.05 && direct <= 10.0) return direct;
      return null;
    }

    // Reject obvious non-score episode remarks such as "更新至10集" or "全8集".
    if (_episodeRemarkHint.hasMatch(cleaned) &&
        !_ratingRemarkHint.hasMatch(cleaned)) {
      return null;
    }

    final match = _scorePattern.firstMatch(cleaned);
    if (match == null) return null;
    final parsed = double.tryParse(match.group(1) ?? '');
    if (parsed == null || parsed <= 0.05 || parsed > 10.0) return null;
    return parsed;
  }

  static String extractYear(String text) {
    final trimmed = text.trim();
    if (trimmed.length < 4) return '';
    if (trimmed.length == 4) {
      final y = int.tryParse(trimmed);
      if (y != null && y >= 1900 && y <= 2099) return trimmed;
    }
    final m = _yearPattern.firstMatch(trimmed);
    return m?.group(1) ?? '';
  }

  static String normalizeKey(String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return '';

    final cached = _normalizeKeyCache.remove(trimmed);
    if (cached != null) {
      _normalizeKeyCache[trimmed] = cached;
      return cached;
    }

    final result = trimmed.toLowerCase().replaceAll(_keyStrip, '');
    _normalizeKeyCache[trimmed] = result;
    if (_normalizeKeyCache.length > _maxKeyCache) {
      _normalizeKeyCache.remove(_normalizeKeyCache.keys.first);
    }
    return result;
  }

  /// Identifies cloud-drive / pan-directory sites so aggregate search can prioritize them.
  static bool isPanPreferredSite(String siteName, String siteKey) {
    final combinedName = siteName.trim();
    final lowerKey = siteKey.toLowerCase();
    final lowerName = combinedName.toLowerCase();

    const chineseKeywords = [
      '玩偶',
      '木偶',
      '蜡笔',
      '欧歌',
      '小米',
      '二小',
      '网盘',
      '夸克',
      '云盘',
      '4k',
      '至臻',
      '闪电',
      '虎斑',
    ];
    for (final kw in chineseKeywords) {
      if (lowerName.contains(kw) || lowerKey.contains(kw)) return true;
    }

    const asciiKeywords = [
      'wogg',
      'wanou',
      'mogg',
      'labi',
      'ouge',
      'xiaomi',
      'erxiao',
      'quark',
      'ucpan',
      'pan',
    ];
    for (final kw in asciiKeywords) {
      if (lowerKey.contains(kw)) return true;
    }
    return false;
  }

  /// Normalizes messy cast/director strings containing `///`, `//`, commas, or
  /// leading/trailing slashes into clean `A / B / C` format.
  static String cleanPeopleList(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final parts = trimmed
        .split(_peopleSplit)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return parts.join(' / ');
  }

  static bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;

  /// Natural episode order comparator (`第2集` < `第10集`, `E02` < `E10`, `S01E02` < `S01E10`).
  /// Zero-allocation single-pass code-unit cursor implementation.
  static int naturalEpisodeCompare(String a, String b) {
    if (identical(a, b)) return 0;
    final lenA = a.length;
    final lenB = b.length;
    var iA = 0;
    var iB = 0;

    while (iA < lenA && iB < lenB) {
      final startA = iA;
      final startB = iB;
      final digA = _isAsciiDigit(a.codeUnitAt(iA));
      final digB = _isAsciiDigit(b.codeUnitAt(iB));

      while (iA < lenA && _isAsciiDigit(a.codeUnitAt(iA)) == digA) {
        iA++;
      }
      while (iB < lenB && _isAsciiDigit(b.codeUnitAt(iB)) == digB) {
        iB++;
      }

      if (digA && digB) {
        var nzA = startA;
        while (nzA < iA && a.codeUnitAt(nzA) == 0x30) {
          nzA++;
        }
        var nzB = startB;
        while (nzB < iB && b.codeUnitAt(nzB) == 0x30) {
          nzB++;
        }
        final sigA = iA - nzA;
        final sigB = iB - nzB;
        if (sigA != sigB) return sigA.compareTo(sigB);
        for (var k = 0; k < sigA; k++) {
          final ca = a.codeUnitAt(nzA + k);
          final cb = b.codeUnitAt(nzB + k);
          if (ca != cb) return ca.compareTo(cb);
        }
        final runLenA = iA - startA;
        final runLenB = iB - startB;
        if (runLenA != runLenB) return runLenA.compareTo(runLenB);
      } else {
        final runLenA = iA - startA;
        final runLenB = iB - startB;
        final minRun = runLenA < runLenB ? runLenA : runLenB;
        var hasExtendedLatin = false;
        for (var k = 0; k < minRun; k++) {
          var ca = a.codeUnitAt(startA + k);
          var cb = b.codeUnitAt(startB + k);
          if (ca >= 0x41 && ca <= 0x5A) ca += 0x20;
          if (cb >= 0x41 && cb <= 0x5A) cb += 0x20;
          if ((ca >= 0x80 && ca < 0x3000) || (cb >= 0x80 && cb < 0x3000)) {
            hasExtendedLatin = true;
            break;
          }
          if (ca != cb) return ca.compareTo(cb);
        }
        if (hasExtendedLatin) {
          final cmp = a
              .substring(startA, iA)
              .toLowerCase()
              .compareTo(b.substring(startB, iB).toLowerCase());
          if (cmp != 0) return cmp;
        } else if (runLenA != runLenB) {
          return runLenA.compareTo(runLenB);
        }
      }
    }

    final remA = iA < lenA ? 1 : 0;
    final remB = iB < lenB ? 1 : 0;
    return remA.compareTo(remB);
  }

  /// Extracts a concise primary title when a Douban/source title contains a
  /// colon/dash/parenthetical subtitle (e.g. `坠落2：死点` -> `坠落2`).
  /// Returns `null` if no meaningful shorter main title can be derived.
  static String? extractMainTitleFallback(String keyword) {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return null;
    final match = _mainTitleFallbackSep.firstMatch(trimmed);
    if (match == null) return null;
    final prefix = trimmed.substring(0, match.start).trim();
    if (prefix.length < 2 || prefix == trimmed) return null;
    return prefix;
  }
}
