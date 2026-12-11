import 'dart:collection';

import '../history/play_record_matcher.dart';
import '../utils/traditional_simplified.dart';
import 'pansou_models.dart';

class PansouRelevanceFilterResult {
  const PansouRelevanceFilterResult({
    required this.filteredByType,
    required this.filteredIrrelevantCount,
  });

  final Map<String, List<PansouLink>> filteredByType;
  final int filteredIrrelevantCount;
}

class _PreparedKeywordQuery {
  const _PreparedKeywordQuery({
    required this.isEmpty,
    required this.fullKeyword,
    required this.rawTokens,
    required this.coreTitle,
    required this.coreIsSpecific,
    required this.coreTokens,
    required this.subtitleSegments,
  });

  final bool isEmpty;
  final String fullKeyword;
  final List<String> rawTokens;
  final String coreTitle;
  final bool coreIsSpecific;
  final List<String> coreTokens;
  final List<String> subtitleSegments;
}

/// Faithful Dart port of `moontv-desktop/src/lib/pansouRelevance.ts` and
/// quality tag extractors from `src/lib/format.ts`, optimized with hoisted
/// RegExps, precomputed query plans, and zero-split Roman numeral folding.
abstract final class PansouRelevance {
  static const List<String> qualityFilters = [
    '全部',
    '4K',
    'Remux',
    '杜比视界',
    'HDR',
    '高帧率',
    '中字',
  ];

  static const Set<String> _optionalQueryModifiers = {
    '4k', '2k', '2160p', '1080p', '720p', 'uhd', 'fhd', 'hd', 'bd', 'remux',
    'hdr', 'hdr10', 'sdr', 'dv', 'dolby', '杜比', '杜比视界', '高帧率', '高码',
    '蓝光', '原盘', '全集', '完结', '合集', '中字', '国语', '粤语', '双语',
    '剧场版', '特别篇', '完结篇', '终章', '电影', '电视剧', '韩剧', '日剧',
    '美剧', '英剧', '国剧', '泰剧', '港剧', '台剧', '动漫', '动画', '番剧',
    '综艺', '纪录片', '短剧',
  };

  static const Map<int, String> _romanNumeralCodeUnits = {
    0x2160: '1', 0x2161: '2', 0x2162: '3', 0x2163: '4', 0x2164: '5',
    0x2165: '6', 0x2166: '7', 0x2167: '8', 0x2168: '9', 0x2169: '10',
    0x2170: '1', 0x2171: '2', 0x2172: '3', 0x2173: '4', 0x2174: '5',
    0x2175: '6', 0x2176: '7', 0x2177: '8', 0x2178: '9', 0x2179: '10',
  };

  static final RegExp _tokenSplitRe = RegExp(r'[\s/\\|｜:：·\-—–_]+');
  static final RegExp _subtitleSplitRe = RegExp(r'[:：—–]|\s+-\s+');
  static final RegExp _seasonPartRe = RegExp(
    r'第\s*[0-9一二三四五六七八九十两兩]+\s*[季部篇期]|(?:^|[\s._\-])(?:S\d{1,2}|Season\s*\d{1,2}|Part\s*(?:\d+|one|two|three|four|five|six|i{1,3}|iv|v))(?:$|[\s._\-])',
    caseSensitive: false,
  );
  static final RegExp _yearTokenRe = RegExp(
    r'(?:^|[\s._\-()（）\[\]【】])((?:19|20)\d{2})(?:$|[\s._\-()（）\[\]【】])',
  );
  static final RegExp _trailingSequelRe =
      RegExp(r'([\u4e00-\u9fff]{2,})\s*\d{1,2}$');
  static final RegExp _shortAlnumRe = RegExp(r'^[a-z0-9]{1,3}$');
  static final RegExp _cjkCharRe = RegExp(r'[\u4e00-\u9fff]');

  // Hoisted note quality tag extractors
  static final RegExp _remuxTagRe = RegExp(r'REMUX|原盘|BDMV');
  static final RegExp _tag4kRe =
      RegExp(r'(?:^|[^A-Z0-9])4K(?:$|[^A-Z0-9])|2160P|UHD');
  static final RegExp _doviTagRe = RegExp(
    r'杜比视界|杜比|DOVI|DOLBY\s*VISION|[\s.\[\(（【]DV[\s.\]\)）】]',
  );
  static final RegExp _hdrTagRe =
      RegExp(r'(?:^|[^A-Z0-9])HDR(?:10)?(?:$|[^A-Z0-9])');
  static final RegExp _highFpsTagRe = RegExp(r'60FPS|60帧|高帧率|120FPS|120帧');
  static final RegExp _atmosTagRe = RegExp(r'ATMOS|全景声');
  static final RegExp _subTagRe = RegExp(r'中字|双语|特效字幕|简繁');

  static final LinkedHashMap<String, RegExp> _shortTokenBoundaryCache =
      LinkedHashMap();
  static final LinkedHashMap<String, _PreparedKeywordQuery>
      _preparedQueryCache = LinkedHashMap();

  static String _preNormalize(String input) {
    final simp = TraditionalSimplifiedConverter.toSimplified(input);
    final folded = PlayRecordMatcher.foldFullWidth(simp);
    final len = folded.length;
    var hasRoman = false;
    for (var i = 0; i < len; i++) {
      final cu = folded.codeUnitAt(i);
      if (cu >= 0x2160 && cu <= 0x2179) {
        hasRoman = true;
        break;
      }
    }
    if (!hasRoman) {
      return folded.toLowerCase().trim();
    }
    final sb = StringBuffer();
    for (var i = 0; i < len; i++) {
      final cu = folded.codeUnitAt(i);
      final mapped = _romanNumeralCodeUnits[cu];
      if (mapped != null) {
        sb.write(mapped);
      } else {
        sb.writeCharCode(cu);
      }
    }
    return sb.toString().toLowerCase().trim();
  }

  static String _normTight(String input) {
    return PlayRecordMatcher.normalizeMediaTitle(_preNormalize(input));
  }

  static RegExp _boundaryRegexForShortToken(String preTok) {
    final cached = _shortTokenBoundaryCache.remove(preTok);
    if (cached != null) {
      _shortTokenBoundaryCache[preTok] = cached;
      return cached;
    }
    final escaped = RegExp.escape(preTok);
    final compiled = RegExp('(?:^|[^a-z0-9])$escaped(?:\$|[^a-z0-9])');
    _shortTokenBoundaryCache[preTok] = compiled;
    if (_shortTokenBoundaryCache.length > 256) {
      _shortTokenBoundaryCache.remove(_shortTokenBoundaryCache.keys.first);
    }
    return compiled;
  }

  static bool _matchesToken(String preNote, String normNote, String rawToken) {
    final preTok = _preNormalize(rawToken);
    if (preTok.isEmpty) return false;
    if (_shortAlnumRe.hasMatch(preTok)) {
      return _boundaryRegexForShortToken(preTok).hasMatch(preNote);
    }
    final normTok = _normTight(preTok);
    if (normTok.isEmpty) return false;
    return normNote.contains(normTok);
  }

  static String _stripOptionalMetadata(String raw) {
    var s = _preNormalize(raw);
    s = s.replaceAll(_seasonPartRe, ' ');

    final tokens = s.split(_tokenSplitRe).where((t) => t.isNotEmpty).toList();
    final kept =
        tokens.where((t) => !_optionalQueryModifiers.contains(t)).toList();
    s = kept.join(' ').trim();

    // Strip standalone year only if remaining core has >= 2 chars (preserves "1917")
    final withoutYear = s.replaceAll(_yearTokenRe, ' ').trim();
    if (_normTight(withoutYear).length >= 2) {
      s = withoutYear;
    }

    // Strip trailing sequel digits after 2+ CJK chars
    final seqMatch = _trailingSequelRe.firstMatch(s);
    if (seqMatch != null) {
      s = s.replaceFirst(_trailingSequelRe, seqMatch.group(1)!).trim();
    }

    return s;
  }

  static bool _isSpecificEnough(
    String raw, {
    int minCjk = 2,
    int minAscii = 4,
  }) {
    final norm = _normTight(raw);
    if (norm.isEmpty || _optionalQueryModifiers.contains(norm)) return false;
    final cjkCount = _cjkCharRe.allMatches(norm).length;
    if (cjkCount >= minCjk) return true;
    return norm.length >= minAscii;
  }

  static _PreparedKeywordQuery _prepareQuery(String keyword) {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return const _PreparedKeywordQuery(
        isEmpty: true,
        fullKeyword: '',
        rawTokens: [],
        coreTitle: '',
        coreIsSpecific: false,
        coreTokens: [],
        subtitleSegments: [],
      );
    }

    final cached = _preparedQueryCache.remove(kw);
    if (cached != null) {
      _preparedQueryCache[kw] = cached;
      return cached;
    }

    final rawTokens =
        _preNormalize(kw).split(_tokenSplitRe).where((t) => t.isNotEmpty).toList();
    final core = _stripOptionalMetadata(kw);
    final coreSpecific = _isSpecificEnough(core);
    final coreTokens = coreSpecific
        ? core.split(_tokenSplitRe).where((t) => t.isNotEmpty).toList()
        : const <String>[];

    final subtitleSegments = <String>[];
    if (_subtitleSplitRe.hasMatch(kw)) {
      final rawSegs = kw
          .split(_subtitleSplitRe)
          .map(_stripOptionalMetadata)
          .where((s) => s.isNotEmpty)
          .toList();
      for (var i = 0; i < rawSegs.length; i++) {
        final seg = rawSegs[i];
        final specific = i == 0
            ? _isSpecificEnough(seg, minCjk: 2, minAscii: 4)
            : _isSpecificEnough(seg, minCjk: 3, minAscii: 5);
        if (specific) {
          subtitleSegments.add(seg);
        }
      }
    }

    final prepared = _PreparedKeywordQuery(
      isEmpty: false,
      fullKeyword: kw,
      rawTokens: rawTokens,
      coreTitle: core,
      coreIsSpecific: coreSpecific,
      coreTokens: coreTokens,
      subtitleSegments: subtitleSegments,
    );
    _preparedQueryCache[kw] = prepared;
    if (_preparedQueryCache.length > 64) {
      _preparedQueryCache.remove(_preparedQueryCache.keys.first);
    }
    return prepared;
  }

  static int _scorePreparedNote(_PreparedKeywordQuery query, String note) {
    if (query.isEmpty) return 3;
    final n = note.trim();
    if (n.isEmpty) return 0;

    final preNote = _preNormalize(n);
    final normNote = PlayRecordMatcher.normalizeMediaTitle(preNote);
    if (normNote.isEmpty) return 0;

    // Tier 3: full normalized keyword
    if (_matchesToken(preNote, normNote, query.fullKeyword)) {
      return 3;
    }

    // Tier 2a: multi-token query where every token matches
    if (query.rawTokens.length >= 2 &&
        query.rawTokens.every((t) => _matchesToken(preNote, normNote, t))) {
      return 2;
    }

    // Tier 2b: stripped core title matches directly or via all its tokens
    if (query.coreIsSpecific) {
      if (_matchesToken(preNote, normNote, query.coreTitle)) {
        return 2;
      }
      if (query.coreTokens.length >= 2 &&
          query.coreTokens.every((t) => _matchesToken(preNote, normNote, t))) {
        return 2;
      }
    }

    // Tier 1: explicit subtitle delimiter segments
    for (final seg in query.subtitleSegments) {
      if (_matchesToken(preNote, normNote, seg)) {
        return 1;
      }
    }

    return 0;
  }

  /// 4-tier relevance scorer matching `moontv-desktop/src/lib/pansouRelevance.ts`:
  /// - `3`: Full normalized keyword matches `note` (or keyword is empty)
  /// - `2`: Multi-token ALL-match OR stripped core title matches
  /// - `1`: Explicit subtitle segment (`:`, `—`, ` - `) matches
  /// - `0`: Unrelated (filtered out)
  static int scoreNoteRelevance(String keyword, String note) {
    return _scorePreparedNote(_prepareQuery(keyword), note);
  }

  /// Scores, filters (`score > 0`), and stably sorts links within each cloud
  /// bucket by relevance descending (`3 -> 2 -> 1`), preparing the query plan
  /// once across all links.
  static PansouRelevanceFilterResult filterAndSortByRelevance(
    String keyword,
    Map<String, List<PansouLink>> mergedByType,
  ) {
    final prepared = _prepareQuery(keyword);
    final filteredByType = <String, List<PansouLink>>{};
    final keptUrls = <String>{};
    final droppedUrls = <String>{};

    mergedByType.forEach((cloud, links) {
      final scored = <({PansouLink link, int score, int originalIndex})>[];
      for (var i = 0; i < links.length; i++) {
        final link = links[i];
        final score = _scorePreparedNote(prepared, link.note);
        if (score > 0) {
          scored.add((link: link, score: score, originalIndex: i));
          keptUrls.add(link.url.trim());
        } else {
          droppedUrls.add(link.url.trim());
        }
      }
      scored.sort((a, b) {
        final cmp = b.score.compareTo(a.score);
        return cmp != 0 ? cmp : a.originalIndex.compareTo(b.originalIndex);
      });
      if (scored.isNotEmpty) {
        filteredByType[cloud] = [for (final s in scored) s.link];
      }
    });

    final irrelevantCount = droppedUrls.difference(keptUrls).length;
    return PansouRelevanceFilterResult(
      filteredByType: filteredByType,
      filteredIrrelevantCount: irrelevantCount,
    );
  }

  /// Extracts visual quality & edition tags from a PanSou link note/source
  /// (`moontv-desktop/src/lib/format.ts:extractNoteTags`).
  static List<String> extractNoteTags(String text) {
    if (text.isEmpty) return const [];
    final upper = text.toUpperCase();
    final tags = <String>[];
    void add(String t) {
      if (!tags.contains(t)) tags.add(t);
    }

    if (_remuxTagRe.hasMatch(upper)) add('Remux');
    if (_tag4kRe.hasMatch(upper)) {
      add('4K');
    } else if (upper.contains('1080P')) {
      add('1080P');
    }
    if (_doviTagRe.hasMatch(upper)) {
      add('杜比视界');
    }
    if (upper.contains('HDR10+')) {
      add('HDR10+');
    } else if (_hdrTagRe.hasMatch(upper)) {
      add('HDR');
    }
    if (_highFpsTagRe.hasMatch(upper)) {
      add('高帧率');
    }
    if (_atmosTagRe.hasMatch(upper)) {
      add('全景声');
    }
    if (text.contains('高码')) {
      add('高码率');
    }
    if (_subTagRe.hasMatch(text)) {
      add('中字');
    }
    return tags;
  }

  static bool matchesQualityFilter(PansouLink link, String filter) {
    if (filter.isEmpty || filter == '全部') return true;
    final tags = extractNoteTags('${link.note} ${link.source}');
    if (filter == 'HDR') {
      return tags.contains('HDR') || tags.contains('HDR10+');
    }
    return tags.contains(filter);
  }
}
