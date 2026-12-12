import 'dart:collection';

import '../models/playback_models.dart';
import '../models/vod_item.dart';
import '../utils/traditional_simplified.dart';

class WatchHistoryGroup {
  const WatchHistoryGroup({
    required this.record,
    required this.memberVodKeys,
    required this.members,
  });

  final WatchHistoryItem record;
  final List<String> memberVodKeys;
  final List<WatchHistoryItem> members;
}

class SyncedResumeResult {
  const SyncedResumeResult({
    required this.record,
    required this.routeIndex,
    required this.episodeIndex,
    required this.positionMs,
    required this.isCrossSource,
    required this.label,
    required this.migratedProgress,
  });

  final WatchHistoryItem record;
  final int routeIndex;
  final int episodeIndex;
  final int positionMs;
  final bool isCrossSource;
  final String label;
  final Map<String, EpisodeProgressEntry> migratedProgress;
}

class _RecordIdentity {
  const _RecordIdentity({
    required this.shareUrlNorm,
    required this.tmdbId,
    required this.mediaType,
    required this.titles,
    required this.year,
    required this.season,
    required this.clearlyTv,
    required this.clearlyMovie,
  });

  final String shareUrlNorm;
  final String tmdbId;
  final String mediaType; // 'movie' | 'tv' | ''
  final Set<String> titles;
  final int? year;
  final int? season;
  final bool clearlyTv;
  final bool clearlyMovie;
}

class _RecordListIndex {
  const _RecordListIndex({
    required this.length,
    required this.checksum,
    required this.byVodKey,
    required this.bySiteVod,
    required this.byShareUrl,
    required this.byTmdbId,
    required this.byTitle,
  });

  final int length;
  final int checksum;
  final Map<String, List<int>> byVodKey;
  final Map<String, List<int>> bySiteVod;
  final Map<String, List<int>> byShareUrl;
  final Map<String, List<int>> byTmdbId;
  final Map<String, List<int>> byTitle;

  static _RecordListIndex build(
    List<WatchHistoryItem> records,
    int checksum,
  ) {
    final byVodKey = <String, List<int>>{};
    final bySiteVod = <String, List<int>>{};
    final byShareUrl = <String, List<int>>{};
    final byTmdbId = <String, List<int>>{};
    final byTitle = <String, List<int>>{};

    for (var i = 0; i < records.length; i++) {
      final rec = records[i];
      if (rec.vodKey.isNotEmpty) {
        byVodKey.putIfAbsent(rec.vodKey, () => <int>[]).add(i);
      }
      if (rec.siteKey.isNotEmpty && rec.vodId.isNotEmpty) {
        bySiteVod
            .putIfAbsent('${rec.siteKey}::${rec.vodId}', () => <int>[])
            .add(i);
      }
      final idn = PlayRecordMatcher._identityOfRecord(rec);
      if (idn.shareUrlNorm.isNotEmpty) {
        byShareUrl.putIfAbsent(idn.shareUrlNorm, () => <int>[]).add(i);
      }
      if (idn.tmdbId.isNotEmpty) {
        byTmdbId.putIfAbsent(idn.tmdbId, () => <int>[]).add(i);
      }
      for (final t in idn.titles) {
        byTitle.putIfAbsent(t, () => <int>[]).add(i);
      }
    }

    return _RecordListIndex(
      length: records.length,
      checksum: checksum,
      byVodKey: byVodKey,
      bySiteVod: bySiteVod,
      byShareUrl: byShareUrl,
      byTmdbId: byTmdbId,
      byTitle: byTitle,
    );
  }
}

/// Faithful Dart port of `moontv-desktop`'s `playRecordService.ts`:
/// unifies watch history strictly per movie / series season across different
/// streaming sites and cloud-drive shares, with cross-source episode/timestamp
/// progress synchronization and anti-clobber protection.
///
/// Optimized with hoisted compiled RegExps, bounded LRU title/episode/shareUrl
/// memoization, [Expando]-attached [_RecordIdentity] caching on immutable
/// [WatchHistoryItem]s, and O(N) inverted-index bucket grouping.
abstract final class PlayRecordMatcher {
  static const int minResumableMs = 5000;
  static const int _maxTitleCache = 4096;
  static const int _maxEpisodeCache = 4096;
  static const int _maxShareUrlCache = 1024;

  static final RegExp _genericShareTitleRe = RegExp(
    r'^(?:夸克|uc|百度|天翼|123|移动云盘|115|阿里云盘|迅雷)\s*分享\s+[a-z0-9_-]+$',
    caseSensitive: false,
  );
  static final RegExp _cnBracketRe = RegExp(r'【([^】]*)】');
  static final RegExp _anyBracketRe = RegExp(r'[\[\(（【][^\]\)）】]*[\]\)）】]');
  static final RegExp _videoExtRe = RegExp(
    r'\.(?:mp4|mkv|avi|mov|flv|wmv|webm|ts|m2ts|m4v|rmvb|mpg|mpeg|iso)$',
    caseSensitive: false,
  );
  static final RegExp _fromSourceTailRe = RegExp(
    r'\s+from\s+.+$',
    caseSensitive: false,
  );
  static final RegExp _techTailRe = RegExp(
    r'(?:^|[\s._\-])(?:2160p|4k|uhd|1080p|1080i|720p|480p|hdr10\+?|hdr|dv|dovi|dolby|remux|bluray|blu-ray|bdrip|web-dl|webdl|webrip|hdtv|hevc|x265|h\.?265|x264|h\.?264|av1|10bit|60fps|120fps|atmos|truehd|dts(?:-hd)?|aac|flac|高码率?|杜比视界|杜比|全景声|全\d+集|更新至\d+集?|国粤双语|国语|粤语|双语|多音轨|中英?双?字|特效字幕|简繁|内封|内嵌|无删减|未删减|导演剪辑版|加长版|臻彩|高帧率)(?:[\s._\-].*)?$',
    caseSensitive: false,
  );
  static final RegExp _extraTechTailRe = RegExp(
    r'(?:^|[\s._\-])(?:国英双语|中英双语|英中双语|国日双语|国韩双语|国配|粤配|英语中字|日语中字|韩语中字|中文字幕|官方中字|官中|高码版|蓝光原盘|杜比全景声|hdr\s*vivid|菁彩|sdr|hd中字|bd中字|抢先版|完结|全集)(?:[\s._\-].*)?$',
    caseSensitive: false,
  );
  static final RegExp _episodeTailRe = RegExp(
    r'(?:[\s._\-]|^)(?:S\d{1,2}\s*[.\-_ ]?\s*E(?:P)?\d{1,4}|E(?:P)?\d{1,4}|第\s*\d{1,4}\s*[集话話期回])(?:[\s._\-].*)?$',
    caseSensitive: false,
  );
  static final RegExp _seasonTokenRe = RegExp(
    r'(?:^|[\s._\-/\\]|[\u4e00-\u9fff])(?:S|Season[\s._\-]*)(\d{1,2})(?:$|[\s._\-/\\]|[\u4e00-\u9fff])|第\s*(\d{1,2}|[一二三四五六七八九十两兩]{1,3})\s*季',
    caseSensitive: false,
  );
  static final RegExp _seasonStripRe = RegExp(
    r'(?:^|[\s._\-])(?:S\d{1,2}|Season[\s._\-]*\d{1,2})(?:$|[\s._\-])|第\s*(?:\d{1,2}|[一二三四五六七八九十两兩]{1,3})\s*季',
    caseSensitive: false,
  );
  static final RegExp _standaloneYearRe = RegExp(
    r'(?:^|[\s._\-])((?:19|20)\d{2})(?:$|[\s._\-])',
  );
  static final RegExp _yearAnyRe =
      RegExp(r'(?:^|[^\d])((?:19|20)\d{2})(?:$|[^\d])');
  static final RegExp _yearWordRe = RegExp(r'\b((?:19|20)\d{2})\b');
  static final RegExp _genericEpisodeLabelRe = RegExp(
    r'^(?:正片|全集|完结|预告|预告片|花絮|特典|直链|hd|bd|sd|fhd|uhd|4k|2k|1080p|720p|ts|tc|cam|dvd|bluray|webdl|remux|国语|粤语|中字|hd中字|bd中字|超清|高清|蓝光|流畅|标清|原画|第?\d+集?)$',
    caseSensitive: false,
  );
  static final RegExp _mediaNormStripRe = RegExp(
    r'''[\s\-_.:：·、,，。!！?？()（）【】\[\]「」『』《》〈〉'"“”‘’/\\|｜]+''',
  );
  static final RegExp _ovaRe = RegExp(
    r'(?:^|[\s.\-_\[【（(/\\]|[\u4e00-\u9fff])(OVA\d*|OAD\d*|SP\d*|NCOP\d*|NCED\d*|PV\d*|CM\d*|OP\d+|ED\d+|TRAILER|SAMPLE|TEASER|PREVIEW|FEATURETTE|BONUS|EXTRAS?|SPECIALS?|MAKING)(?:$|[\s.\-_\]】）)/\\]|[\u4e00-\u9fff])|(预告|花絮|彩蛋|特典|番外|先导|宣传片|片花|幕后)',
    caseSensitive: false,
  );
  static final RegExp _multiSpaceRe = RegExp(r'\s+');
  static final RegExp _dotUnderscoreRe = RegExp(r'[._]+');
  static final RegExp _sxxExxRe = RegExp(
    r'S(\d{1,2})\s*[.\-_ ]?\s*E(?:P)?(\d{1,4})',
    caseSensitive: false,
  );
  static final RegExp _sxxExxSeasonOnlyRe = RegExp(
    r'S(\d{1,2})\s*[.\-_ ]?\s*E(?:P)?\d{1,4}',
    caseSensitive: false,
  );
  static final RegExp _cnEpisodeRe = RegExp(r'第\s*(\d{1,4})\s*[集话話期回]');
  static final RegExp _episodeWordRe = RegExp(
    r'(?:^|[\s.\-_\[【（(])Episode[\s._\-]*(\d{1,4})(?:$|[\s.\-_\]】）)vV])',
    caseSensitive: false,
  );
  static final RegExp _epHashRe = RegExp(
    r'(?:^|[\s.\-_\[【（(]|[\u4e00-\u9fff])(?:EP?|#)(\d{1,4})(?:$|[\s.\-_\]】）)vV]|[\u4e00-\u9fff])',
    caseSensitive: false,
  );
  static final RegExp _pureNumRe = RegExp(r'^\s*(\d{1,4})\s*$');
  static final RegExp _dashEpRe =
      RegExp(r'\s-\s0*(\d{1,4})(?:v\d)?(?:\s|\[|\(|$)');
  static final RegExp _bracketEpRe =
      RegExp(r'[\[\(【（]\s*0*(\d{1,4})(?:v\d)?\s*[\]\)】）]');
  static final RegExp _leadingNumRe =
      RegExp(r'^\s*(0\d{1,3}|\d{1,3})(?:v\d)?([\s._\-]+)(.*)$');
  static final RegExp _cjkCharRe = RegExp(r'[\u4e00-\u9fff]');
  static final RegExp _sepTokenSplitRe = RegExp(r'[\s._\-]+');
  static final RegExp _trailingEpNumRe = RegExp(
    r'([\s._\-]|[\u4e00-\u9fff])(0\d{1,3}|\d{1,3})(?:v\d)?$',
  );
  static final RegExp _httpPrefixRe =
      RegExp(r'^https?://', caseSensitive: false);
  static final RegExp _trailingSlashesRe = RegExp(r'/+$');
  static final RegExp _wwwPrefixRe = RegExp(r'^www\.');

  static final LinkedHashMap<String, String> _normProgressTitleCache =
      LinkedHashMap();
  static final LinkedHashMap<String, ({int? season, int? episode, bool isOva})>
      _parseEpisodeCache = LinkedHashMap();
  static final LinkedHashMap<String, String> _normShareUrlCache =
      LinkedHashMap();
  static final Expando<_RecordIdentity> _recordIdentityExpando =
      Expando<_RecordIdentity>('recordIdentity');

  static String foldFullWidth(String input) {
    final len = input.length;
    var hasFullWidth = false;
    for (var i = 0; i < len; i++) {
      final cu = input.codeUnitAt(i);
      if (cu == 0x3000 || (cu >= 0xFF01 && cu <= 0xFF5E)) {
        hasFullWidth = true;
        break;
      }
    }
    if (!hasFullWidth) return input;

    final sb = StringBuffer();
    for (var i = 0; i < len; i++) {
      final cu = input.codeUnitAt(i);
      if (cu == 0x3000) {
        sb.writeCharCode(0x20);
      } else if (cu >= 0xFF01 && cu <= 0xFF5E) {
        sb.writeCharCode(cu - 0xFEE0);
      } else {
        sb.writeCharCode(cu);
      }
    }
    return sb.toString();
  }

  static String normalizeMediaTitle(String raw) {
    if (raw.isEmpty) return '';
    return foldFullWidth(TraditionalSimplifiedConverter.toSimplified(raw))
        .toLowerCase()
        .replaceAll(_mediaNormStripRe, '');
  }

  static String cleanMediaTitle(String raw) {
    var s =
        raw.replaceAll(_cnBracketRe, ' ').replaceAll(_multiSpaceRe, ' ').trim();
    s = s.replaceAll(_videoExtRe, '');
    s = s.replaceAll(_anyBracketRe, ' ');
    s = s.replaceAll(_fromSourceTailRe, '');
    s = s.replaceAll(_techTailRe, '');
    s = s
        .replaceAll(_dotUnderscoreRe, ' ')
        .replaceAll(_multiSpaceRe, ' ')
        .trim();
    if (s.startsWith('夸克分享 ')) return '';
    return s;
  }

  static int? _parseCnSmallNumber(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final direct = int.tryParse(s);
    if (direct != null) return (direct >= 1 && direct <= 50) ? direct : null;

    const map = <String, int>{
      '一': 1,
      '二': 2,
      '两': 2,
      '兩': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    if (s == '十') return 10;
    if (s.length == 1) return map[s];
    if (s.length == 2 && s[0] == '十' && map[s[1]] != null) {
      return 10 + map[s[1]]!;
    }
    if (s.length == 2 && s[1] == '十' && map[s[0]] != null) {
      return map[s[0]]! * 10;
    }
    if (s.length == 3 &&
        s[1] == '十' &&
        map[s[0]] != null &&
        map[s[2]] != null) {
      final n = map[s[0]]! * 10 + map[s[2]]!;
      return (n >= 1 && n <= 50) ? n : null;
    }
    return null;
  }

  static int? extractYearHint(String? raw, [String? fallbackYear]) {
    final fb = (fallbackYear ?? '').trim();
    if (fb.isNotEmpty) {
      if (fb.length == 4) {
        final y = int.tryParse(fb);
        if (y != null && y >= 1920 && y <= 2035) return y;
      }
      final fbMatch = _yearWordRe.firstMatch(fb);
      if (fbMatch != null) {
        final y = int.tryParse(fbMatch.group(1) ?? '');
        if (y != null && y >= 1920 && y <= 2035) return y;
      }
    }
    if (raw == null || raw.isEmpty) return null;
    int? last;
    for (final m in _yearAnyRe.allMatches(raw)) {
      final y = int.tryParse(m.group(1) ?? '');
      if (y != null && y >= 1920 && y <= 2035) last = y;
    }
    return last;
  }

  static int? extractSeasonHint(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final sxxexx = _sxxExxSeasonOnlyRe.firstMatch(raw);
    if (sxxexx != null) {
      final n = int.tryParse(sxxexx.group(1) ?? '');
      if (n != null && n >= 1 && n <= 50) return n;
    }
    final m = _seasonTokenRe.firstMatch(raw);
    if (m == null) return null;
    final g1 = m.group(1);
    if (g1 != null && g1.isNotEmpty) {
      final n = int.tryParse(g1);
      return (n != null && n >= 1 && n <= 50) ? n : null;
    }
    final g2 = m.group(2);
    if (g2 != null && g2.isNotEmpty) {
      return _parseCnSmallNumber(g2);
    }
    return null;
  }

  static bool _isPlausibleEpisodeNumber(int n) {
    if (n <= 0 || n >= 5000) return false;
    const excluded = {264, 265, 480, 576, 720, 1080, 1440, 2160, 4320};
    if (excluded.contains(n)) return false;
    if (n >= 1900 && n <= 2099) return false;
    return true;
  }

  static ({int? season, int? episode, bool isOva}) parseEpisodeFromName(
    String? name,
  ) {
    final trimmed = (name ?? '').trim();
    if (trimmed.isEmpty) {
      return (season: null, episode: null, isOva: false);
    }

    final cached = _parseEpisodeCache.remove(trimmed);
    if (cached != null) {
      _parseEpisodeCache[trimmed] = cached;
      return cached;
    }

    final computed = _computeParseEpisodeFromName(trimmed);
    _parseEpisodeCache[trimmed] = computed;
    if (_parseEpisodeCache.length > _maxEpisodeCache) {
      _parseEpisodeCache.remove(_parseEpisodeCache.keys.first);
    }
    return computed;
  }

  static ({int? season, int? episode, bool isOva}) _computeParseEpisodeFromName(
    String trimmed,
  ) {
    final stem = trimmed.replaceAll(_videoExtRe, '').trim();
    final isOva = _ovaRe.hasMatch(stem);
    final sxx = _sxxExxRe.firstMatch(stem);
    if (sxx != null) {
      return (
        season: int.tryParse(sxx.group(1) ?? ''),
        episode: int.tryParse(sxx.group(2) ?? ''),
        isOva: isOva,
      );
    }
    final cn = _cnEpisodeRe.firstMatch(stem);
    if (cn != null) {
      return (
        season: extractSeasonHint(stem),
        episode: int.tryParse(cn.group(1) ?? ''),
        isOva: isOva,
      );
    }
    final epWord = _episodeWordRe.firstMatch(stem);
    if (epWord != null) {
      final n = int.tryParse(epWord.group(1) ?? '');
      if (n != null && n < 5000) {
        return (season: extractSeasonHint(stem), episode: n, isOva: isOva);
      }
    }
    final ep = _epHashRe.firstMatch(stem);
    if (ep != null) {
      return (
        season: extractSeasonHint(stem),
        episode: int.tryParse(ep.group(1) ?? ''),
        isOva: isOva,
      );
    }
    final pureNum = _pureNumRe.firstMatch(stem);
    if (pureNum != null) {
      final n = int.tryParse(pureNum.group(1) ?? '');
      if (n != null && _isPlausibleEpisodeNumber(n)) {
        return (season: null, episode: n, isOva: isOva);
      }
    }
    final dash = _dashEpRe.firstMatch(stem);
    if (dash != null) {
      final n = int.tryParse(dash.group(1) ?? '');
      if (n != null && _isPlausibleEpisodeNumber(n)) {
        return (season: extractSeasonHint(stem), episode: n, isOva: isOva);
      }
    }
    for (final m in _bracketEpRe.allMatches(stem)) {
      final n = int.tryParse(m.group(1) ?? '');
      if (n != null && _isPlausibleEpisodeNumber(n)) {
        return (season: extractSeasonHint(stem), episode: n, isOva: isOva);
      }
    }
    final leadingNum = _leadingNumRe.firstMatch(stem);
    if (leadingNum != null) {
      final rawDigits = leadingNum.group(1) ?? '';
      final sep = leadingNum.group(2) ?? '';
      final rest = (leadingNum.group(3) ?? '').trim();
      final n = int.tryParse(rawDigits);
      final isZeroPadded = rawDigits.length >= 2 && rawDigits.startsWith('0');
      final restLooksTechOrCjk = rest.isEmpty ||
          _techTailRe.hasMatch(' $rest') ||
          _extraTechTailRe.hasMatch(' $rest') ||
          _cjkCharRe.hasMatch(rest);
      final nonSpaceSep =
          sep.contains('.') || sep.contains('_') || sep.contains('-');
      if (n != null &&
          _isPlausibleEpisodeNumber(n) &&
          (isZeroPadded ||
              restLooksTechOrCjk ||
              nonSpaceSep && rest.split(_sepTokenSplitRe).length <= 2)) {
        return (season: extractSeasonHint(stem), episode: n, isOva: isOva);
      }
    }
    // Strip tech specs (4K/2160p/1080p/H265/10bit/60fps/etc.) and look for a
    // trailing/delimited episode number like `狂飙 01 4K` or `三体.02.1080p`.
    final techStripped = stem
        .replaceAll(_techTailRe, ' ')
        .replaceAll(_extraTechTailRe, ' ')
        .replaceAll(_anyBracketRe, ' ')
        .replaceAll(_standaloneYearRe, ' ')
        .replaceAll(_multiSpaceRe, ' ')
        .trim();
    final trailingNum = _trailingEpNumRe.firstMatch(techStripped);
    if (trailingNum != null) {
      final prefix = trailingNum.group(1) ?? '';
      final rawDigits = trailingNum.group(2) ?? '';
      final n = int.tryParse(rawDigits);
      final isZeroPadded = rawDigits.length >= 2 && rawDigits.startsWith('0');
      final isStrongSep = prefix == '.' || prefix == '_' || prefix == '-';
      // Guard against movie sequel titles like `沙丘2` or `流浪地球 2`: require
      // zero-padding (`01`), 2+ digits (`10`), or an explicit `.`/`_`/`-` separator.
      if (n != null &&
          _isPlausibleEpisodeNumber(n) &&
          (isZeroPadded || rawDigits.length >= 2 || isStrongSep)) {
        return (season: extractSeasonHint(stem), episode: n, isOva: isOva);
      }
    }
    return (season: extractSeasonHint(stem), episode: null, isOva: isOva);
  }

  /// Normalizes a movie/series title for strict cross-source matching (LRU memoized).
  static String normalizeProgressTitle(String? raw) {
    final input = (raw ?? '').trim();
    if (input.isEmpty) return '';

    final cached = _normProgressTitleCache.remove(input);
    if (cached != null) {
      _normProgressTitleCache[input] = cached;
      return cached;
    }

    final computed = _computeNormalizeProgressTitle(input);
    _normProgressTitleCache[input] = computed;
    if (_normProgressTitleCache.length > _maxTitleCache) {
      _normProgressTitleCache.remove(_normProgressTitleCache.keys.first);
    }
    return computed;
  }

  static String _computeNormalizeProgressTitle(String input) {
    if (_httpPrefixRe.hasMatch(input) || _genericShareTitleRe.hasMatch(input)) {
      return '';
    }
    final mapped = TraditionalSimplifiedConverter.toSimplified(input);

    final withoutCnBrackets = mapped.replaceAll(_cnBracketRe, ' ').trim();
    final baseText = withoutCnBrackets.isNotEmpty
        ? withoutCnBrackets
        : mapped.replaceAllMapped(_cnBracketRe, (m) => ' ${m.group(1) ?? ''} ');

    var cleaned = cleanMediaTitle(baseText);
    if (cleaned.isEmpty) {
      cleaned = baseText.replaceAll(_anyBracketRe, ' ').trim();
    }
    cleaned = cleaned.replaceAll(_extraTechTailRe, '').trim();
    cleaned = cleaned.replaceAll(_episodeTailRe, '').trim();
    cleaned = cleaned.replaceAll(_seasonStripRe, ' ').trim();

    final withoutYear = cleaned.replaceAll(_standaloneYearRe, ' ').trim();
    final normWithoutYear = normalizeMediaTitle(withoutYear);
    final norm = normWithoutYear.isNotEmpty
        ? normWithoutYear
        : normalizeMediaTitle(cleaned);

    if (norm.isEmpty) return '';
    if (norm.length < 2 && !_cjkCharRe.hasMatch(norm)) {
      return '';
    }
    return norm;
  }

  static String _normalizeEpisodeFileTitle(String? raw) {
    final norm = normalizeProgressTitle(raw);
    if (norm.isEmpty || _genericEpisodeLabelRe.hasMatch(norm)) return '';
    return norm;
  }

  static String normalizeShareUrlForMatch(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return '';

    final cached = _normShareUrlCache.remove(trimmed);
    if (cached != null) {
      _normShareUrlCache[trimmed] = cached;
      return cached;
    }

    final result = _computeNormalizeShareUrl(trimmed);
    _normShareUrlCache[trimmed] = result;
    if (_normShareUrlCache.length > _maxShareUrlCache) {
      _normShareUrlCache.remove(_normShareUrlCache.keys.first);
    }
    return result;
  }

  static String _computeNormalizeShareUrl(String trimmed) {
    if (!_httpPrefixRe.hasMatch(trimmed)) {
      return '';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return trimmed.toLowerCase().replaceAll(_trailingSlashesRe, '');
    }
    final host = uri.host.toLowerCase().replaceFirst(_wwwPrefixRe, '');
    final path = uri.path.replaceAll(_trailingSlashesRe, '');
    final keptParams = <String>[];
    if (uri.hasQuery) {
      final qp = uri.queryParameters;
      for (final key in const ['surl', 'code', 'id', 'shareId']) {
        final val = qp[key];
        if (val != null && val.isNotEmpty) {
          keptParams.add('$key=$val');
        }
      }
    }
    final qs = keptParams.isNotEmpty ? '?${keptParams.join('&')}' : '';
    final hash = uri.fragment.contains('/w/i/')
        ? '#${uri.fragment.split('?').first}'
        : '';
    return '$host$path$hash$qs';
  }

  /// Generates a canonical per-movie/season key suitable for Danmaku selection
  /// memory and unified cross-source metadata lookup.
  static String canonicalMediaKey({
    required String title,
    String year = '',
    String tmdbId = '',
    String mediaType = '',
    String episodeName = '',
    String fallbackKey = '',
  }) {
    final cleanTmdb = tmdbId.trim();
    final season = extractSeasonHint(title) ?? extractSeasonHint(episodeName);
    if (cleanTmdb.isNotEmpty) {
      final mt = mediaType.trim().toLowerCase();
      final sSuffix = season != null ? ':s$season' : '';
      return 'tmdb:${mt.isNotEmpty ? mt : 'any'}:$cleanTmdb$sSuffix';
    }
    final normTitle = normalizeProgressTitle(title);
    if (normTitle.isNotEmpty) {
      final y = extractYearHint(title, year);
      final sSuffix = season != null ? ':s$season' : '';
      final ySuffix = y != null ? ':$y' : '';
      return 'title:$normTitle$sSuffix$ySuffix';
    }
    return fallbackKey;
  }

  static bool _yearsCompatible(int? a, int? b) {
    if (a == null || b == null) return true;
    return (a - b).abs() <= 1;
  }

  static bool _seasonsCompatible(int? a, int? b) {
    if (a == null && b == null) return true;
    if (a != null && b != null) return a == b;
    final explicit = a ?? b ?? 1;
    return explicit == 1;
  }

  static bool hasMeaningfulProgress(WatchHistoryItem rec) {
    if (rec.positionMs >= minResumableMs) return true;
    if (rec.episodeIndex > 0) return true;
    return rec.episodeProgress.values
        .any((e) => e.positionMs >= minResumableMs);
  }

  static _RecordIdentity _extractIdentity({
    required String title,
    String year = '',
    String tmdbId = '',
    String mediaType = '',
    String shareUrl = '',
    String episodeName = '',
    int totalEpisodes = 1,
    int episodeIndex = 0,
  }) {
    final shareUrlNorm = normalizeShareUrlForMatch(shareUrl);
    final cleanTmdb = tmdbId.trim();
    final normMt = mediaType.trim().toLowerCase();
    final effectiveMt = (normMt == 'tv' || normMt == 'movie') ? normMt : '';

    final titles = <String>{};
    final t1 = normalizeProgressTitle(title);
    if (t1.isNotEmpty) titles.add(t1);
    if (totalEpisodes <= 1) {
      final t2 = _normalizeEpisodeFileTitle(episodeName);
      if (t2.isNotEmpty) titles.add(t2);
    }

    final parsedYear = extractYearHint(title, year) ??
        (totalEpisodes <= 1 ? extractYearHint(episodeName) : null);

    final epParsed = parseEpisodeFromName(episodeName);
    final season = extractSeasonHint(title) ?? epParsed.season;

    final clearlyTv = effectiveMt == 'tv' ||
        (effectiveMt != 'movie' && totalEpisodes > 1 && episodeIndex > 0);
    final clearlyMovie = effectiveMt == 'movie';

    return _RecordIdentity(
      shareUrlNorm: shareUrlNorm,
      tmdbId: cleanTmdb,
      mediaType: effectiveMt,
      titles: titles,
      year: parsedYear,
      season: season,
      clearlyTv: clearlyTv,
      clearlyMovie: clearlyMovie,
    );
  }

  static _RecordIdentity _identityOfRecord(WatchHistoryItem rec) {
    final cached = _recordIdentityExpando[rec];
    if (cached != null) return cached;
    final computed = _extractIdentity(
      title: rec.title,
      year: rec.year,
      tmdbId: rec.tmdbId,
      mediaType: rec.mediaType,
      shareUrl: rec.shareUrl,
      episodeName: rec.episodeName,
      totalEpisodes: rec.totalEpisodes,
      episodeIndex: rec.episodeIndex,
    );
    _recordIdentityExpando[rec] = computed;
    return computed;
  }

  static bool _identitiesConflict(_RecordIdentity a, _RecordIdentity b) {
    if (a.tmdbId.isNotEmpty && b.tmdbId.isNotEmpty && a.tmdbId != b.tmdbId) {
      return true;
    }
    if (a.mediaType.isNotEmpty &&
        b.mediaType.isNotEmpty &&
        a.mediaType != b.mediaType) {
      return true;
    }
    if (a.clearlyMovie && b.clearlyTv) return true;
    if (b.clearlyMovie && a.clearlyTv) return true;
    if (!_yearsCompatible(a.year, b.year)) return true;
    if (a.mediaType == 'tv' ||
        b.mediaType == 'tv' ||
        a.clearlyTv ||
        b.clearlyTv ||
        a.season != null ||
        b.season != null) {
      if (!_seasonsCompatible(a.season, b.season)) return true;
    }
    return false;
  }

  static bool _identitiesMatch(_RecordIdentity a, _RecordIdentity b) {
    if (a.shareUrlNorm.isNotEmpty &&
        b.shareUrlNorm.isNotEmpty &&
        a.shareUrlNorm == b.shareUrlNorm) {
      return true;
    }
    if (a.tmdbId.isNotEmpty && b.tmdbId.isNotEmpty) {
      if (a.tmdbId != b.tmdbId) return false;
      final mtOk = a.mediaType.isEmpty ||
          b.mediaType.isEmpty ||
          a.mediaType == b.mediaType;
      final seasonOk = (a.mediaType != 'tv' &&
              b.mediaType != 'tv' &&
              a.season == null &&
              b.season == null)
          ? true
          : _seasonsCompatible(a.season, b.season);
      return mtOk && seasonOk;
    }
    if (a.titles.isEmpty || b.titles.isEmpty) return false;
    var overlap = false;
    for (final t in a.titles) {
      if (b.titles.contains(t)) {
        overlap = true;
        break;
      }
    }
    if (!overlap) return false;
    return !_identitiesConflict(a, b);
  }

  static bool areSameMedia(WatchHistoryItem a, WatchHistoryItem b) {
    if (a.vodKey == b.vodKey ||
        (a.siteKey.isNotEmpty &&
            a.vodId.isNotEmpty &&
            a.siteKey == b.siteKey &&
            a.vodId == b.vodId)) {
      return true;
    }
    return _identitiesMatch(_identityOfRecord(a), _identityOfRecord(b));
  }

  static int compareRecency(WatchHistoryItem a, WatchHistoryItem b) {
    final timeDiff = b.updatedAt.compareTo(a.updatedAt);
    if (timeDiff != 0) return timeDiff;
    final epDiff = b.episodeIndex.compareTo(a.episodeIndex);
    if (epDiff != 0) return epDiff;
    return b.positionMs.compareTo(a.positionMs);
  }

  static WatchHistoryItem mergeSiblingMetadata(
    WatchHistoryItem primary,
    List<WatchHistoryItem> siblings,
  ) {
    if (siblings.isEmpty) return primary;
    final poster = primary.posterUrl.isNotEmpty
        ? primary.posterUrl
        : siblings
            .firstWhere(
              (s) => s.posterUrl.isNotEmpty,
              orElse: () => primary,
            )
            .posterUrl;
    final year = primary.year.isNotEmpty
        ? primary.year
        : siblings
            .firstWhere(
              (s) => s.year.isNotEmpty,
              orElse: () => primary,
            )
            .year;
    final tmdbId = primary.tmdbId.isNotEmpty
        ? primary.tmdbId
        : siblings
            .firstWhere(
              (s) => s.tmdbId.isNotEmpty,
              orElse: () => primary,
            )
            .tmdbId;
    final mediaType = primary.mediaType.isNotEmpty
        ? primary.mediaType
        : siblings
            .firstWhere(
              (s) => s.mediaType.isNotEmpty,
              orElse: () => primary,
            )
            .mediaType;

    var epProgress = primary.episodeProgress;
    if (epProgress.isEmpty) {
      for (final s in siblings) {
        if (s.episodeProgress.isEmpty) continue;
        if (primary.totalEpisodes <= 1 ||
            s.totalEpisodes == primary.totalEpisodes) {
          epProgress = s.episodeProgress;
          break;
        }
      }
    }

    return primary.copyWith(
      posterUrl: poster,
      year: year,
      tmdbId: tmdbId,
      mediaType: mediaType,
      episodeProgress: epProgress,
      isShortDrama:
          primary.isShortDrama || siblings.any((s) => s.isShortDrama),
    );
  }

  /// Collapses cross-source duplicate [WatchHistoryItem]s representing the same
  /// movie or series season into unified per-film entries (newest meaningful
  /// progress wins as primary, enriched with sibling metadata).
  ///
  /// Uses an O(N) inverted index over `shareUrl`, `tmdbId`, and normalized
  /// titles to avoid O(N^2) bucket scanning on large history tables.
  static List<WatchHistoryGroup> groupWatchHistory(
    List<WatchHistoryItem> records,
  ) {
    if (records.isEmpty) return const [];
    final sorted = List<WatchHistoryItem>.from(records)..sort(compareRecency);
    final buckets = <({
      List<WatchHistoryItem> members,
      List<_RecordIdentity> identities,
    })>[];

    final bucketsByShare = <String, List<int>>{};
    final bucketsByTmdb = <String, List<int>>{};
    final bucketsByTitle = <String, List<int>>{};

    void indexIdentity(int bucketIdx, _RecordIdentity idn) {
      if (idn.shareUrlNorm.isNotEmpty) {
        final list = bucketsByShare.putIfAbsent(idn.shareUrlNorm, () => <int>[]);
        if (list.isEmpty || list.last != bucketIdx) list.add(bucketIdx);
      }
      if (idn.tmdbId.isNotEmpty) {
        final list = bucketsByTmdb.putIfAbsent(idn.tmdbId, () => <int>[]);
        if (list.isEmpty || list.last != bucketIdx) list.add(bucketIdx);
      }
      for (final t in idn.titles) {
        final list = bucketsByTitle.putIfAbsent(t, () => <int>[]);
        if (list.isEmpty || list.last != bucketIdx) list.add(bucketIdx);
      }
    }

    for (final rec in sorted) {
      final idn = _identityOfRecord(rec);
      int? targetIdx;

      // Gather candidate bucket indices via inverted index in ascending order.
      final candidateIndices = SplayTreeSet<int>();
      if (idn.shareUrlNorm.isNotEmpty) {
        final sHits = bucketsByShare[idn.shareUrlNorm];
        if (sHits != null) candidateIndices.addAll(sHits);
      }
      if (idn.tmdbId.isNotEmpty) {
        final tHits = bucketsByTmdb[idn.tmdbId];
        if (tHits != null) candidateIndices.addAll(tHits);
      }
      for (final t in idn.titles) {
        final titleHits = bucketsByTitle[t];
        if (titleHits != null) candidateIndices.addAll(titleHits);
      }

      for (final idx in candidateIndices) {
        final b = buckets[idx];
        final matchesAny = b.identities.any((o) => _identitiesMatch(idn, o));
        if (!matchesAny) continue;
        final conflictsAny =
            b.identities.any((o) => _identitiesConflict(idn, o));
        if (!conflictsAny) {
          targetIdx = idx;
          break;
        }
      }

      if (targetIdx != null) {
        buckets[targetIdx].members.add(rec);
        buckets[targetIdx].identities.add(idn);
        indexIdentity(targetIdx, idn);
      } else {
        final newIdx = buckets.length;
        buckets.add((members: [rec], identities: [idn]));
        indexIdentity(newIdx, idn);
      }
    }

    final groups = <WatchHistoryGroup>[];
    for (final b in buckets) {
      final members = List<WatchHistoryItem>.from(b.members)
        ..sort(compareRecency);
      if (members.length == 1) {
        groups.add(
          WatchHistoryGroup(
            record: members.first,
            memberVodKeys: [members.first.vodKey],
            members: members,
          ),
        );
        continue;
      }
      final meaningful = members.where(hasMeaningfulProgress).toList();
      final primary = meaningful.isNotEmpty ? meaningful.first : members.first;
      final siblings =
          members.where((m) => m.vodKey != primary.vodKey).toList();
      groups.add(
        WatchHistoryGroup(
          record: mergeSiblingMetadata(primary, siblings),
          memberVodKeys: members.map((m) => m.vodKey).toList(),
          members: members,
        ),
      );
    }

    groups.sort((a, b) => compareRecency(a.record, b.record));
    return groups;
  }

  /// Write-time consolidation matching `moontv-desktop`'s
  /// `findSupersededPlayRecords`: enriches [incoming] from same-media siblings
  /// and determines which older sibling keys can safely be removed without
  /// letting an accidental `<5s` Episode 0 open clobber real progress.
  static ({WatchHistoryItem mergedRecord, Set<String> supersededVodKeys})
      consolidateIncomingRecord(
    WatchHistoryItem incoming,
    List<WatchHistoryItem> existingRecords,
  ) {
    if (existingRecords.isEmpty) {
      return (mergedRecord: incoming, supersededVodKeys: const {});
    }
    final incomingIdn = _identityOfRecord(incoming);
    final siblings = <WatchHistoryItem>[];
    for (final r in existingRecords) {
      if (r.vodKey == incoming.vodKey ||
          (r.siteKey == incoming.siteKey && r.vodId == incoming.vodId)) {
        continue;
      }
      if (_identitiesMatch(incomingIdn, _identityOfRecord(r))) {
        siblings.add(r);
      }
    }
    if (siblings.isEmpty) {
      return (mergedRecord: incoming, supersededVodKeys: const {});
    }
    siblings.sort(compareRecency);
    final merged = mergeSiblingMetadata(incoming, siblings);
    final incomingMeaningful = hasMeaningfulProgress(incoming);
    final anySiblingMeaningful = siblings.any(hasMeaningfulProgress);
    final superseded = (incomingMeaningful || !anySiblingMeaningful)
        ? siblings.map((s) => s.vodKey).toSet()
        : const <String>{};
    return (mergedRecord: merged, supersededVodKeys: superseded);
  }

  /// Finds the best matching watch history record across all sources for a given
  /// movie/series. Exact `vodKey` matches when present, otherwise matches by
  /// normalized `shareUrl`, `tmdbId`, or normalized movie title + season + year.
  static WatchHistoryItem? findMatchingRecord(
    List<WatchHistoryItem> records, {
    String siteKey = '',
    String vodId = '',
    String title = '',
    String year = '',
    String tmdbId = '',
    String mediaType = '',
    String shareUrl = '',
    String episodeName = '',
    int totalEpisodes = 1,
    bool requireMeaningfulForCrossSource = false,
  }) {
    if (records.isEmpty) return null;
    final targetKey =
        (siteKey.isNotEmpty && vodId.isNotEmpty) ? '$siteKey::$vodId' : '';
    final targetIdn = _extractIdentity(
      title: title,
      year: year,
      tmdbId: tmdbId,
      mediaType: mediaType,
      shareUrl: shareUrl,
      episodeName: episodeName,
      totalEpisodes: totalEpisodes,
    );

    WatchHistoryItem? bestRec;
    var bestRank = 0;
    var bestMeaningful = false;

    void consider(WatchHistoryItem rec, int rank) {
      final meaningful = hasMeaningfulProgress(rec);
      if (bestRec == null) {
        bestRec = rec;
        bestRank = rank;
        bestMeaningful = meaningful;
        return;
      }
      if (meaningful != bestMeaningful) {
        if (meaningful) {
          bestRec = rec;
          bestRank = rank;
          bestMeaningful = true;
        }
        return;
      }
      final prev = bestRec!;
      final tDiff = rec.updatedAt.compareTo(prev.updatedAt);
      if (tDiff != 0) {
        if (tDiff > 0) {
          bestRec = rec;
          bestRank = rank;
        }
        return;
      }
      if (rank != bestRank) {
        if (rank > bestRank) {
          bestRec = rec;
          bestRank = rank;
        }
        return;
      }
      final eDiff = rec.episodeIndex.compareTo(prev.episodeIndex);
      if (eDiff != 0) {
        if (eDiff > 0) {
          bestRec = rec;
          bestRank = rank;
        }
        return;
      }
      if (rec.positionMs > prev.positionMs) {
        bestRec = rec;
        bestRank = rank;
      }
    }

    void evaluateRecord(WatchHistoryItem rec) {
      final exactSameKey = targetKey.isNotEmpty &&
          (rec.vodKey == targetKey ||
              (rec.siteKey == siteKey && rec.vodId == vodId));
      if (exactSameKey) {
        consider(rec, 4);
        return;
      }
      if (requireMeaningfulForCrossSource && !hasMeaningfulProgress(rec)) {
        return;
      }
      final recIdn = _identityOfRecord(rec);
      if (targetIdn.shareUrlNorm.isNotEmpty &&
          recIdn.shareUrlNorm.isNotEmpty &&
          targetIdn.shareUrlNorm == recIdn.shareUrlNorm) {
        consider(rec, 3);
        return;
      }
      if (targetIdn.tmdbId.isNotEmpty && recIdn.tmdbId.isNotEmpty) {
        if (targetIdn.tmdbId == recIdn.tmdbId &&
            !_identitiesConflict(targetIdn, recIdn)) {
          consider(rec, 2);
        }
        return;
      }
      if (_identitiesMatch(targetIdn, recIdn)) {
        consider(rec, 1);
      }
    }

    if (records.length >= 16) {
      final idx = _getOrBuildRecordListIndex(records);
      final visited = <int>{};
      void inspectBucket(List<int>? bucket) {
        if (bucket == null) return;
        for (var i = 0; i < bucket.length; i++) {
          final pos = bucket[i];
          if (visited.add(pos)) {
            evaluateRecord(records[pos]);
          }
        }
      }

      if (targetKey.isNotEmpty) {
        inspectBucket(idx.byVodKey[targetKey]);
        inspectBucket(idx.bySiteVod[targetKey]);
      }
      if (targetIdn.shareUrlNorm.isNotEmpty) {
        inspectBucket(idx.byShareUrl[targetIdn.shareUrlNorm]);
      }
      if (targetIdn.tmdbId.isNotEmpty) {
        inspectBucket(idx.byTmdbId[targetIdn.tmdbId]);
      }
      for (final t in targetIdn.titles) {
        inspectBucket(idx.byTitle[t]);
      }
      return bestRec;
    }

    for (final rec in records) {
      evaluateRecord(rec);
    }
    return bestRec;
  }

  static final Expando<_RecordListIndex> _recordListIndexExpando =
      Expando<_RecordListIndex>('PlayRecordMatcher.recordListIndex');

  static _RecordListIndex _getOrBuildRecordListIndex(
    List<WatchHistoryItem> records,
  ) {
    final checksum = _computeRecordListChecksum(records);
    final existing = _recordListIndexExpando[records];
    if (existing != null &&
        existing.length == records.length &&
        existing.checksum == checksum) {
      return existing;
    }
    final built = _RecordListIndex.build(records, checksum);
    _recordListIndexExpando[records] = built;
    return built;
  }

  static int _computeRecordListChecksum(List<WatchHistoryItem> records) {
    var h = records.length;
    for (var i = 0; i < records.length; i++) {
      h = ((h * 31) ^ identityHashCode(records[i])) & 0x3fffffff;
    }
    return h;
  }

  /// Returns a safe resume position in milliseconds (0 when negligible or
  /// effectively finished to prevent instant EOF loops).
  static int sanitizeResumePositionMs(int positionMs, int durationMs) {
    if (positionMs < minResumableMs) return 0;
    if (durationMs > 60000 &&
        (durationMs - positionMs <= 15000 ||
            (positionMs / durationMs) >= 0.98)) {
      return 0;
    }
    return positionMs;
  }

  /// Maps a target `(seasonNumber, episodeNumber)` or [fallbackIndex] onto
  /// [episodes], preferring regular episodes over OVAs/trailers.
  static int findEpisodeIndexInList(
    List<PlayEpisode> episodes, {
    int? episodeNumber,
    int? seasonNumber,
    int fallbackIndex = 0,
  }) {
    if (episodes.length <= 1) return 0;
    if (episodeNumber != null && episodeNumber >= 0) {
      final parsed = [
        for (final ep in episodes)
          parseEpisodeFromName(
            ep.panFileName.isNotEmpty ? ep.panFileName : ep.name,
          ),
      ];
      for (var i = 0; i < parsed.length; i++) {
        final p = parsed[i];
        if (!p.isOva &&
            p.episode == episodeNumber &&
            (seasonNumber == null ||
                p.season == null ||
                p.season == seasonNumber)) {
          return i;
        }
      }
      for (var i = 0; i < parsed.length; i++) {
        final p = parsed[i];
        if (p.episode == episodeNumber &&
            (seasonNumber == null ||
                p.season == null ||
                p.season == seasonNumber)) {
          return i;
        }
      }
    }
    return fallbackIndex.clamp(0, episodes.length - 1);
  }

  /// Resolves the exact route, episode index, resume position, and migrated
  /// per-episode progress when opening [targetVod] against a [record] (which
  /// may originate from the same source OR a completely different source).
  static SyncedResumeResult resolveSyncedResume(
    WatchHistoryItem record,
    VodItem targetVod,
  ) {
    final isSameSource = record.vodKey == targetVod.vodKey ||
        (record.siteKey.isNotEmpty &&
            record.vodId.isNotEmpty &&
            record.siteKey == targetVod.siteKey &&
            record.vodId == targetVod.id);
    final isCrossSource = !isSameSource;

    if (targetVod.playSources.isEmpty) {
      return SyncedResumeResult(
        record: record,
        routeIndex: 0,
        episodeIndex: 0,
        positionMs: sanitizeResumePositionMs(
          record.positionMs,
          record.durationMs,
        ),
        isCrossSource: isCrossSource,
        label: _buildSyncLabel(record),
        migratedProgress: record.episodeProgress,
      );
    }

    var routeIndex = 0;
    if (!isCrossSource) {
      if (record.routeName.isNotEmpty) {
        final byName = targetVod.playSources
            .indexWhere((s) => s.name == record.routeName);
        if (byName >= 0) {
          routeIndex = byName;
        } else {
          routeIndex =
              record.routeIndex.clamp(0, targetVod.playSources.length - 1);
        }
      } else {
        routeIndex =
            record.routeIndex.clamp(0, targetVod.playSources.length - 1);
      }
    }

    final targetEpisodes = targetVod.playSources[routeIndex].episodes;
    final storedEntry = record.episodeProgress['${record.episodeIndex}'];
    final parsedEp = parseEpisodeFromName(record.episodeName);
    final targetEpNum = storedEntry?.episode ?? parsedEp.episode;
    final targetSeasonNum = storedEntry?.season ?? parsedEp.season;

    final needsEpMatch = isCrossSource ||
        (targetEpNum != null &&
            record.totalEpisodes > 1 &&
            record.totalEpisodes != targetEpisodes.length);
    final resolvedEpIdx = needsEpMatch
        ? findEpisodeIndexInList(
            targetEpisodes,
            episodeNumber: targetEpNum,
            seasonNumber: targetSeasonNum,
            fallbackIndex: record.episodeIndex,
          )
        : (targetEpisodes.isEmpty
            ? 0
            : record.episodeIndex.clamp(0, targetEpisodes.length - 1));

    final safePosMs =
        sanitizeResumePositionMs(record.positionMs, record.durationMs);
    final migrated = migrateEpisodeProgress(
      sourceMap: record.episodeProgress,
      targetEpisodes: targetEpisodes,
      isSameSession: !isCrossSource,
      sourceTotalEpisodes: record.totalEpisodes,
      primaryEpisodeIndex: resolvedEpIdx,
      primaryPositionMs: safePosMs,
      primaryDurationMs: record.durationMs,
      primaryEpisodeNumber: targetEpNum,
      primarySeasonNumber: targetSeasonNum,
    );

    return SyncedResumeResult(
      record: record,
      routeIndex: routeIndex,
      episodeIndex: resolvedEpIdx,
      positionMs: safePosMs,
      isCrossSource: isCrossSource,
      label: _buildSyncLabel(record),
      migratedProgress: migrated,
    );
  }

  static Map<String, EpisodeProgressEntry> migrateEpisodeProgress({
    required Map<String, EpisodeProgressEntry> sourceMap,
    required List<PlayEpisode> targetEpisodes,
    required bool isSameSession,
    required int sourceTotalEpisodes,
    required int primaryEpisodeIndex,
    required int primaryPositionMs,
    required int primaryDurationMs,
    int? primaryEpisodeNumber,
    int? primarySeasonNumber,
  }) {
    final result = <String, EpisodeProgressEntry>{};
    if (targetEpisodes.length <= 1) {
      final entry = sourceMap['$primaryEpisodeIndex'] ??
          sourceMap['0'] ??
          (sourceMap.isNotEmpty ? sourceMap.values.first : null);
      if (entry != null) {
        result['0'] = entry;
      }
    } else if (isSameSession && sourceTotalEpisodes == targetEpisodes.length) {
      result.addAll(sourceMap);
    } else {
      final parsedTargets = [
        for (final ep in targetEpisodes)
          parseEpisodeFromName(
            ep.panFileName.isNotEmpty ? ep.panFileName : ep.name,
          ),
      ];
      int? firstRegularEp;
      for (final p in parsedTargets) {
        if (!p.isOva && p.episode != null) {
          firstRegularEp = p.episode;
          break;
        }
      }

      sourceMap.forEach((key, entry) {
        if (entry.episode != null) {
          var matchedIdx = -1;
          for (var i = 0; i < parsedTargets.length; i++) {
            final p = parsedTargets[i];
            if (!p.isOva &&
                p.episode == entry.episode &&
                (entry.season == null ||
                    p.season == null ||
                    p.season == entry.season)) {
              matchedIdx = i;
              break;
            }
          }
          if (matchedIdx >= 0) {
            result['$matchedIdx'] = entry;
          }
        } else {
          final oldIdx = int.tryParse(key);
          if (oldIdx != null && oldIdx >= 0) {
            if (firstRegularEp != null && firstRegularEp > 1) {
              final assumedEp = oldIdx + 1;
              for (var i = 0; i < parsedTargets.length; i++) {
                if (!parsedTargets[i].isOva &&
                    parsedTargets[i].episode == assumedEp) {
                  result['$i'] = entry;
                  break;
                }
              }
            } else if (oldIdx < targetEpisodes.length) {
              result['$oldIdx'] = entry;
            }
          }
        }
      });
    }

    if (primaryPositionMs >= minResumableMs || primaryDurationMs > 0) {
      result['$primaryEpisodeIndex'] = EpisodeProgressEntry(
        positionMs: primaryPositionMs,
        durationMs: primaryDurationMs,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        season: primarySeasonNumber,
        episode: primaryEpisodeNumber,
      );
    }
    return result;
  }

  static String _buildSyncLabel(WatchHistoryItem rec) {
    final posStr = _fmtMs(rec.positionMs);
    if (rec.totalEpisodes > 1 && rec.episodeName.isNotEmpty) {
      return '${rec.episodeName} $posStr';
    }
    if (rec.totalEpisodes > 1) {
      return '第 ${rec.episodeIndex + 1} 集 $posStr';
    }
    return posStr;
  }

  static String _fmtMs(int ms) {
    if (ms <= 0) return '00:00';
    final totalSec = ms ~/ 1000;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }
}
