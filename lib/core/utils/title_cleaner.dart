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

/// Faithful cross-platform Dart port of CupO TV's battle-tested title/remark cleaner.
abstract final class TitleCleaner {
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
  static final RegExp _naturalToken = RegExp(r'(\d+|\D+)');

  static ParsedTitle parse(String rawTitle, [String rawYear = '']) {
    final s = rawTitle.trim();
    var year = extractYear(rawYear);
    if (year.isEmpty) year = extractYear(s);

    var season = '';
    final sm = _seasonPattern.firstMatch(s);
    if (sm != null) season = (sm.group(1) ?? '').trim();

    var cleaned = cleanTitle(s);
    if (cleaned.isEmpty) cleaned = s;

    final norm = normalizeKey(cleaned);
    final key = '$norm|$year';
    return ParsedTitle(
      cleanTitle: cleaned,
      year: year,
      season: season,
      cacheKey: key,
    );
  }

  static String cleanTitle(String raw) {
    if (raw.trim().isEmpty) return '';
    var s = raw.trim();
    s = s.replaceAll(_angleTag, ' ');
    s = s.replaceAll(_bracketNoise, ' ');
    s = s.replaceAll(_parenNoise, ' ');
    s = s.replaceAll(_trailingYear, '');
    s = s.replaceAll(_trailingNoise, '');
    s = s.replaceAll(_trailingYear, '');
    s = s.replaceAll(_multiSpace, ' ').trim();
    s = s.replaceAll(_edgeDecor, '').trim();
    return s.isEmpty ? raw.trim() : s;
  }

  /// Cleans a media title specifically for Douban / TMDB metadata lookup.
  static String cleanTitleForDouban(String raw) {
    return cleanTitle(raw);
  }

  static String cleanSiteName(String raw) {
    if (raw.trim().isEmpty) return '';
    var s = raw.trim();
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
    if (raw.trim().isEmpty) return '';
    final s = raw.trim().replaceAll(_angleTag, '').trim();
    if (!isValidRemark(s)) return '';
    return s;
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
        .expand((g) => g.split(RegExp(r'[\s/|,，、·]+')))
        .map((g) => g.trim().toLowerCase())
        .where((g) => g.isNotEmpty)
        .toList();
    if (normalizedGenres.isEmpty) return false;
    final genreSet = normalizedGenres.toSet();
    final joined = normalizedGenres.join(' ');
    if (cleaned.toLowerCase() == joined) return true;
    final tokens = cleaned
        .split(RegExp(r'[\s/|,，、·]+'))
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
    if (RegExp(r'(?:更新|全\d+集|第\d+集|集|期|话|季)').hasMatch(cleaned) &&
        !RegExp(r'(?:评分|豆瓣|IMDb|TMDB|分|★)', caseSensitive: false)
            .hasMatch(cleaned)) {
      return null;
    }

    final match = _scorePattern.firstMatch(cleaned);
    if (match == null) return null;
    final parsed = double.tryParse(match.group(1) ?? '');
    if (parsed == null || parsed <= 0.05 || parsed > 10.0) return null;
    return parsed;
  }

  static String extractYear(String text) {
    if (text.trim().isEmpty) return '';
    final m = _yearPattern.firstMatch(text.trim());
    return m?.group(1) ?? '';
  }

  static String normalizeKey(String title) {
    if (title.trim().isEmpty) return '';
    return title.toLowerCase().replaceAll(_keyStrip, '');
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
    if (raw.trim().isEmpty) return '';
    final parts = raw
        .split(RegExp(r'[/／,，、|｜]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return parts.join(' / ');
  }

  /// Natural episode order comparator (`第2集` < `第10集`, `E02` < `E10`, `S01E02` < `S01E10`).
  static int naturalEpisodeCompare(String a, String b) {
    final tokensA = _naturalToken.allMatches(a).map((m) => m.group(0)!).toList();
    final tokensB = _naturalToken.allMatches(b).map((m) => m.group(0)!).toList();
    final minLen =
        tokensA.length < tokensB.length ? tokensA.length : tokensB.length;
    for (var i = 0; i < minLen; i++) {
      final ta = tokensA[i];
      final tb = tokensB[i];
      final numA = int.tryParse(ta);
      final numB = int.tryParse(tb);
      if (numA != null && numB != null) {
        if (numA != numB) return numA.compareTo(numB);
        if (ta.length != tb.length) return ta.length.compareTo(tb.length);
      } else {
        final cmp = ta.toLowerCase().compareTo(tb.toLowerCase());
        if (cmp != 0) return cmp;
      }
    }
    return tokensA.length.compareTo(tokensB.length);
  }

  /// Extracts a concise primary title when a Douban/source title contains a
  /// colon/dash/parenthetical subtitle (e.g. `坠落2：死点` -> `坠落2`).
  /// Returns `null` if no meaningful shorter main title can be derived.
  static String? extractMainTitleFallback(String keyword) {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return null;
    final match = RegExp(r'[：:]|\s+[-—·]\s+|[（(]').firstMatch(trimmed);
    if (match == null) return null;
    final prefix = trimmed.substring(0, match.start).trim();
    if (prefix.length < 2 || prefix == trimmed) return null;
    return prefix;
  }
}
