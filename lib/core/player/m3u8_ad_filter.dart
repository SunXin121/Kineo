import 'dart:collection';

/// Configuration for the built-in VOD M3U8 ad-filtering engine.
class M3u8AdFilterConfig {
  const M3u8AdFilterConfig({
    this.enabled = true,
    this.filterDiscontinuityAds = true,
    this.stripDiscontinuity = true,
    this.customKeywords = const [],
    this.customRegexPatterns = const [],
  });

  static const M3u8AdFilterConfig defaults = M3u8AdFilterConfig();

  final bool enabled;

  /// Heuristic detection and removal of short `#EXT-X-DISCONTINUITY`-delimited
  /// ad blocks whose CDN host / directory / filename pattern diverges from the
  /// playlist's dominant main-content signature.
  final bool filterDiscontinuityAds;

  /// Whether to strip `#EXT-X-DISCONTINUITY` tags after filtering so players
  /// transition smoothly without decoder resets.
  final bool stripDiscontinuity;

  /// User-defined case-insensitive substring keywords matching ad segment URIs.
  final List<String> customKeywords;

  /// Optional user-defined regular expressions matching ad segment URIs.
  final List<String> customRegexPatterns;

  M3u8AdFilterConfig copyWith({
    bool? enabled,
    bool? filterDiscontinuityAds,
    bool? stripDiscontinuity,
    List<String>? customKeywords,
    List<String>? customRegexPatterns,
  }) {
    return M3u8AdFilterConfig(
      enabled: enabled ?? this.enabled,
      filterDiscontinuityAds:
          filterDiscontinuityAds ?? this.filterDiscontinuityAds,
      stripDiscontinuity: stripDiscontinuity ?? this.stripDiscontinuity,
      customKeywords: customKeywords ?? this.customKeywords,
      customRegexPatterns: customRegexPatterns ?? this.customRegexPatterns,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'filterDiscontinuityAds': filterDiscontinuityAds,
        'stripDiscontinuity': stripDiscontinuity,
        if (customKeywords.isNotEmpty) 'customKeywords': customKeywords,
        if (customRegexPatterns.isNotEmpty)
          'customRegexPatterns': customRegexPatterns,
      };

  factory M3u8AdFilterConfig.fromJson(Map<String, dynamic> json) {
    List<String> parseList(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }

    return M3u8AdFilterConfig(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      filterDiscontinuityAds: json['filterDiscontinuityAds'] is bool
          ? json['filterDiscontinuityAds'] as bool
          : true,
      stripDiscontinuity: json['stripDiscontinuity'] is bool
          ? json['stripDiscontinuity'] as bool
          : true,
      customKeywords: parseList(json['customKeywords']),
      customRegexPatterns: parseList(json['customRegexPatterns']),
    );
  }
}

/// Filtering summary returned by [M3u8AdFilter.filter].
class M3u8AdFilterResult {
  const M3u8AdFilterResult({
    required this.filtered,
    required this.originalLines,
    required this.filteredLines,
    required this.removedSegments,
    required this.removedDiscontinuities,
    required this.removedDurationSec,
  });

  final String filtered;
  final int originalLines;
  final int filteredLines;
  final int removedSegments;
  final int removedDiscontinuities;
  final double removedDurationSec;

  bool get didModify => removedSegments > 0 || removedDiscontinuities > 0;
}

class _SegmentUnit {
  const _SegmentUnit({
    required this.tags,
    required this.uri,
    required this.duration,
    required this.signature,
    required this.matchesAdRule,
    this.keyLine,
  });

  final List<String> tags;
  final String uri;
  final double duration;
  final String signature;
  final bool matchesAdRule;
  final String? keyLine;
}

class _SegmentBlock {
  const _SegmentBlock({
    required this.precededByDisc,
    required this.segments,
  });

  final bool precededByDisc;
  final List<_SegmentUnit> segments;
}

/// Stateful O(1) memoizing signature extractor across consecutive segments in
/// the same playlist (avoids thousands of `Uri.parse` / `baseUri.resolve` and
/// substring allocations when 5,000+ segments share the same directory/prefix).
class _FastSignatureExtractor {
  _FastSignatureExtractor(this.baseUri) {
    final b = baseUri;
    if (b != null && b.hasScheme && b.host.isNotEmpty) {
      _hasBaseHost = true;
      _baseHost = b.host.toLowerCase();
      final p = b.path;
      final slash = p.lastIndexOf('/');
      _baseDirLower = slash >= 0 ? p.substring(0, slash + 1).toLowerCase() : '/';
    } else {
      _hasBaseHost = false;
      _baseHost = '';
      _baseDirLower = '';
    }
  }

  final Uri? baseUri;
  late final bool _hasBaseHost;
  late final String _baseHost;
  late final String _baseDirLower;

  String? _lastRawPrefixSlice;
  String? _lastSignature;

  String extract(String uri) {
    final cleanEnd = M3u8AdFilter._stripQueryAndHashIndex(uri);
    final clean = cleanEnd == uri.length ? uri : uri.substring(0, cleanEnd);

    // Fast path for standard relative segment filenames/paths without `./`,
    // `../`, `//`, or scheme colons (covers >99.9% of HLS media playlists).
    if (!clean.startsWith('//') &&
        !clean.startsWith('.') &&
        !clean.contains('/.') &&
        !M3u8AdFilter._hasSchemePrefix(clean)) {
      final slash = clean.lastIndexOf('/');
      final fileStart = slash >= 0 ? slash + 1 : 0;
      final prefixEnd = M3u8AdFilter._alphaPrefixEndIndex(clean, fileStart);
      final rawPrefixSlice = clean.substring(0, prefixEnd);
      if (rawPrefixSlice == _lastRawPrefixSlice && _lastSignature != null) {
        return _lastSignature!;
      }

      final alphaLower = clean.substring(fileStart, prefixEnd).toLowerCase();
      String sig;
      if (_hasBaseHost) {
        final String dirLower;
        if (clean.startsWith('/')) {
          dirLower = slash >= 0 ? clean.substring(0, slash + 1).toLowerCase() : '/';
        } else if (slash >= 0) {
          dirLower = '$_baseDirLower${clean.substring(0, slash + 1).toLowerCase()}';
        } else {
          dirLower = _baseDirLower;
        }
        sig = '$_baseHost|$dirLower|$alphaLower';
      } else {
        final dirLower =
            slash >= 0 ? clean.substring(0, slash + 1).toLowerCase() : '';
        sig = 'rel|$dirLower|$alphaLower';
      }
      _lastRawPrefixSlice = rawPrefixSlice;
      _lastSignature = sig;
      return sig;
    }

    // Fast path for standard absolute `http://` or `https://` segment URLs
    // without dot-segments.
    if ((clean.startsWith('https://') ||
            clean.startsWith('http://') ||
            clean.startsWith('HTTPS://') ||
            clean.startsWith('HTTP://')) &&
        !clean.contains('/.')) {
      final hostStart =
          (clean.codeUnitAt(4) == 0x73 || clean.codeUnitAt(4) == 0x53) ? 8 : 7;
      final firstSlash = clean.indexOf('/', hostStart);
      final authEnd = firstSlash >= 0 ? firstSlash : clean.length;
      if (authEnd > hostStart) {
        final lastSlash = firstSlash >= 0 ? clean.lastIndexOf('/') : -1;
        final fileStart = lastSlash >= 0 ? lastSlash + 1 : clean.length;
        final prefixEnd = M3u8AdFilter._alphaPrefixEndIndex(clean, fileStart);
        final rawPrefixSlice = clean.substring(0, prefixEnd);
        if (rawPrefixSlice == _lastRawPrefixSlice && _lastSignature != null) {
          return _lastSignature!;
        }

        // Strip optional `:port` (preserving IPv6 `[::1]` brackets if present).
        var hostEnd = authEnd;
        final bracketClose = clean.lastIndexOf(']', authEnd - 1);
        final colonSearchStart =
            bracketClose >= hostStart ? bracketClose + 1 : hostStart;
        final colon = clean.indexOf(':', colonSearchStart);
        if (colon >= colonSearchStart && colon < authEnd) {
          hostEnd = colon;
        }
        if (hostEnd > hostStart) {
          final hostLower = clean.substring(hostStart, hostEnd).toLowerCase();
          final dirLower = lastSlash >= firstSlash && firstSlash >= 0
              ? clean.substring(firstSlash, lastSlash + 1).toLowerCase()
              : '/';
          final alphaLower =
              clean.substring(fileStart, prefixEnd).toLowerCase();
          final sig = '$hostLower|$dirLower|$alphaLower';
          _lastRawPrefixSlice = rawPrefixSlice;
          _lastSignature = sig;
          return sig;
        }
      }
    }

    return M3u8AdFilter.segmentSignature(uri, baseUri: baseUri);
  }
}

/// Built-in VOD M3U8 ad-filtering engine combining:
/// 1. Heuristic detection & removal of short inserted `#EXT-X-DISCONTINUITY`
///    ad blocks whose segment `host|dir|alphaPrefix` signature diverges from
///    the playlist's dominant (`>= 65%` duration) main content signature.
/// 2. Keyword & optional regex filtering of individual `#EXTINF` + URI pairs.
/// 3. Active `#EXT-X-KEY` continuity preservation across dropped ad blocks.
/// 4. Optional `#EXT-X-DISCONTINUITY` tag cleanup (preserving
///    `#EXT-X-DISCONTINUITY-SEQUENCE`).
class M3u8AdFilter {
  M3u8AdFilter._();

  static const List<String> defaultAdKeywords = [
    'sponsor',
    '/ad/',
    '/ads/',
    'advert',
    'advertisement',
    '/adjump',
    'redtraffic',
    'vod-ad',
    'guanggao',
    'pre_ad',
    'commercial',
  ];

  /// Bounded LRU cache of precompiled user custom regex patterns (prevents
  /// recompiling user `RegExp` patterns on every HLS playlist refresh).
  static const int _maxCachedRegexes = 64;
  static final LinkedHashMap<String, RegExp?> _compiledRegexCache =
      LinkedHashMap<String, RegExp?>();

  /// Bounded LRU cache for recently filtered VOD playlists (<= 256 KB).
  static const int _maxCachedResults = 16;
  static const int _maxCacheableContentChars = 256 * 1024;
  static final LinkedHashMap<String, ({String input, M3u8AdFilterResult result})>
      _resultCache =
      LinkedHashMap<String, ({String input, M3u8AdFilterResult result})>();

  static RegExp? _compileCachedCustomRegex(String rawPattern) {
    final p = rawPattern.trim();
    if (p.isEmpty) return null;
    if (_compiledRegexCache.containsKey(p)) {
      final hit = _compiledRegexCache.remove(p);
      _compiledRegexCache[p] = hit;
      return hit;
    }
    RegExp? compiled;
    try {
      compiled = RegExp(p, caseSensitive: false);
    } catch (_) {
      compiled = null;
    }
    if (_compiledRegexCache.length >= _maxCachedRegexes) {
      _compiledRegexCache.remove(_compiledRegexCache.keys.first);
    }
    _compiledRegexCache[p] = compiled;
    return compiled;
  }

  static String _buildCacheKey(
    String content,
    M3u8AdFilterConfig config,
    Uri? baseUri,
  ) {
    return '${content.length}:${content.hashCode}:'
        '${config.enabled ? 1 : 0}${config.filterDiscontinuityAds ? 1 : 0}${config.stripDiscontinuity ? 1 : 0}:'
        '${config.customKeywords.join('\x01')}:'
        '${config.customRegexPatterns.join('\x01')}:'
        '${baseUri?.toString() ?? ''}';
  }

  static int _countLinesAndCheckCrLf(
    String s, {
    required void Function() onCrLf,
  }) {
    if (s.isEmpty) return 0;
    var lines = 1;
    var sawCr = false;
    final len = s.length;
    for (var i = 0; i < len; i++) {
      final cu = s.codeUnitAt(i);
      if (cu == 0x0A) {
        lines++;
      } else if (cu == 0x0D) {
        sawCr = true;
      }
    }
    if (sawCr) onCrLf();
    return lines;
  }

  static bool _isAllWhitespace(String s) {
    for (var i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) > 0x20) return false;
    }
    return true;
  }

  static M3u8AdFilterResult filter(
    String m3u8Content, {
    M3u8AdFilterConfig config = M3u8AdFilterConfig.defaults,
    Uri? baseUri,
  }) {
    if (m3u8Content.isEmpty) {
      return const M3u8AdFilterResult(
        filtered: '',
        originalLines: 0,
        filteredLines: 0,
        removedSegments: 0,
        removedDiscontinuities: 0,
        removedDurationSec: 0,
      );
    }

    // Fast path 1: Filter disabled or pure whitespace.
    if (!config.enabled || _isAllWhitespace(m3u8Content)) {
      var hasCr = false;
      final lineCount = _countLinesAndCheckCrLf(
        m3u8Content,
        onCrLf: () => hasCr = true,
      );
      final normalized =
          hasCr ? m3u8Content.replaceAll('\r\n', '\n') : m3u8Content;
      return M3u8AdFilterResult(
        filtered: normalized,
        originalLines: lineCount,
        filteredLines: lineCount,
        removedSegments: 0,
        removedDiscontinuities: 0,
        removedDurationSec: 0,
      );
    }

    // Fast path 2: Master playlists (#EXT-X-STREAM-INF without #EXTINF:).
    if (m3u8Content.contains('#EXT-X-STREAM-INF') &&
        !m3u8Content.contains('#EXTINF:')) {
      var hasCr = false;
      final lineCount = _countLinesAndCheckCrLf(
        m3u8Content,
        onCrLf: () => hasCr = true,
      );
      final normalized =
          hasCr ? m3u8Content.replaceAll('\r\n', '\n') : m3u8Content;
      return M3u8AdFilterResult(
        filtered: normalized,
        originalLines: lineCount,
        filteredLines: lineCount,
        removedSegments: 0,
        removedDiscontinuities: 0,
        removedDurationSec: 0,
      );
    }

    // Fast path 3: Bounded LRU result cache hit for repeated VOD playlists.
    String? cacheKey;
    if (m3u8Content.length <= _maxCacheableContentChars) {
      cacheKey = _buildCacheKey(m3u8Content, config, baseUri);
      final cachedEntry = _resultCache.remove(cacheKey);
      if (cachedEntry != null && cachedEntry.input == m3u8Content) {
        _resultCache[cacheKey] = cachedEntry;
        return cachedEntry.result;
      }
    }

    final List<String> keywords;
    if (config.customKeywords.isEmpty) {
      keywords = defaultAdKeywords;
    } else {
      final merged = <String>[...defaultAdKeywords];
      for (final raw in config.customKeywords) {
        final low = raw.trim().toLowerCase();
        if (low.isNotEmpty && !merged.contains(low)) {
          merged.add(low);
        }
      }
      keywords = merged;
    }

    final customRegexes = <RegExp>[];
    for (final pattern in config.customRegexPatterns) {
      final compiled = _compileCachedCustomRegex(pattern);
      if (compiled != null) {
        customRegexes.add(compiled);
      }
    }

    bool matchesAdKeywordOrRegex(String uri) {
      final lower = uri.toLowerCase();
      for (var i = 0; i < keywords.length; i++) {
        if (lower.contains(keywords[i])) return true;
      }
      for (var i = 0; i < customRegexes.length; i++) {
        if (customRegexes[i].hasMatch(uri)) return true;
      }
      return false;
    }

    final sigExtractor = _FastSignatureExtractor(baseUri);

    final headerLines = <String>[];
    final blocks = <_SegmentBlock>[];
    final footerLines = <String>[];

    var seenFirstSegmentOrDisc = false;
    var curBlockDisc = false;
    var curBlock = <_SegmentUnit>[];
    var pendingTags = <String>[];
    var pendingDuration = 0.0;
    String? activeKey;
    String? prevKeyLine;
    var sawDuplicateConsecutiveKey = false;
    var sawFooterBeforeTail = false;
    var origDiscCount = 0;
    var anyAdRuleMatch = false;
    var canZeroCopyPassthrough = true;

    // Single-pass index-slicing line scan: avoids allocating a massive
    // `replaceAll('\r\n', '\n')` copy and an O(N) `split('\n')` list up-front.
    final len = m3u8Content.length;
    var origLineCount = 0;
    var nonEmptyLineCount = 0;
    var lineStart = 0;

    while (lineStart <= len) {
      origLineCount++;
      final nlIdx = m3u8Content.indexOf('\n', lineStart);
      final rawEnd = nlIdx < 0 ? len : nlIdx;

      var trimStart = lineStart;
      var trimEnd = rawEnd;
      if (trimEnd > trimStart &&
          m3u8Content.codeUnitAt(trimEnd - 1) == 0x0D) {
        trimEnd--;
        canZeroCopyPassthrough = false;
      }
      while (trimStart < trimEnd &&
          m3u8Content.codeUnitAt(trimStart) <= 0x20) {
        trimStart++;
      }
      while (trimEnd > trimStart &&
          m3u8Content.codeUnitAt(trimEnd - 1) <= 0x20) {
        trimEnd--;
      }

      if (trimStart != lineStart || trimEnd != rawEnd) {
        canZeroCopyPassthrough = false;
      }

      if (trimStart == trimEnd) {
        canZeroCopyPassthrough = false;
        if (nlIdx < 0) break;
        lineStart = nlIdx + 1;
        continue;
      }

      nonEmptyLineCount++;
      if (footerLines.isNotEmpty) {
        // Something appeared after #EXT-X-ENDLIST; disable zero-copy shortcut.
        sawFooterBeforeTail = true;
      }

      final firstChar = m3u8Content.codeUnitAt(trimStart);
      final trimmed = (trimStart == 0 && trimEnd == len)
          ? m3u8Content
          : m3u8Content.substring(trimStart, trimEnd);

      if (firstChar == 0x23) {
        // Starts with '#'
        if (trimmed.startsWith('#EXT-X-ENDLIST')) {
          footerLines.add(trimmed);
        } else if (_isDiscontinuityTag(trimmed)) {
          origDiscCount++;
          canZeroCopyPassthrough = false;
          if (curBlock.isNotEmpty) {
            blocks.add(
              _SegmentBlock(
                precededByDisc: curBlockDisc,
                segments: curBlock,
              ),
            );
            curBlock = <_SegmentUnit>[];
          }
          curBlockDisc = true;
          seenFirstSegmentOrDisc = true;
        } else if (trimmed.startsWith('#EXT-X-KEY:')) {
          if (prevKeyLine == trimmed) {
            sawDuplicateConsecutiveKey = true;
          }
          prevKeyLine = trimmed;
          activeKey = trimmed;
          if (!seenFirstSegmentOrDisc) {
            headerLines.add(trimmed);
          } else {
            pendingTags.add(trimmed);
          }
        } else {
          final isExtinf = trimmed.startsWith('#EXTINF:');
          if (isExtinf) {
            pendingDuration = parseExtinfDuration(trimmed);
          }
          if (!seenFirstSegmentOrDisc &&
              !isExtinf &&
              !trimmed.startsWith('#EXT-X-BYTERANGE:') &&
              !trimmed.startsWith('#EXT-X-PROGRAM-DATE-TIME:')) {
            headerLines.add(trimmed);
          } else {
            seenFirstSegmentOrDisc = true;
            pendingTags.add(trimmed);
          }
        }
      } else {
        // Media segment URI line.
        seenFirstSegmentOrDisc = true;
        final sig = sigExtractor.extract(trimmed);
        final matched = matchesAdKeywordOrRegex(trimmed);
        if (matched) {
          anyAdRuleMatch = true;
        }
        curBlock.add(
          _SegmentUnit(
            tags: pendingTags,
            uri: trimmed,
            duration: pendingDuration,
            signature: sig,
            matchesAdRule: matched,
            keyLine: activeKey,
          ),
        );
        pendingTags = <String>[];
        pendingDuration = 0.0;
      }

      if (nlIdx < 0) break;
      lineStart = nlIdx + 1;
    }

    if (curBlock.isNotEmpty) {
      blocks.add(
        _SegmentBlock(
          precededByDisc: curBlockDisc,
          segments: curBlock,
        ),
      );
    }
    if (pendingTags.isNotEmpty) {
      sawFooterBeforeTail = true;
      footerLines.insertAll(0, pendingTags);
    }

    var totalSegments = 0;
    for (var i = 0; i < blocks.length; i++) {
      totalSegments += blocks[i].segments.length;
    }

    if (totalSegments == 0) {
      // No media segments found: preserve non-discontinuity lines identically.
      final keptLines = <String>[];
      var finalDiscCount = 0;
      var pos = 0;
      while (pos <= len) {
        final nl = m3u8Content.indexOf('\n', pos);
        final end = nl < 0 ? len : nl;
        var lineEnd = end;
        if (lineEnd > pos && m3u8Content.codeUnitAt(lineEnd - 1) == 0x0D) {
          lineEnd--;
        }
        final line = m3u8Content.substring(pos, lineEnd);
        final t = line.trim();
        final isDisc = _isDiscontinuityTag(t);
        if (!(config.stripDiscontinuity && isDisc)) {
          keptLines.add(line);
          if (isDisc) finalDiscCount++;
        }
        if (nl < 0) break;
        pos = nl + 1;
      }
      final res = M3u8AdFilterResult(
        filtered: keptLines.join('\n'),
        originalLines: origLineCount,
        filteredLines: keptLines.length,
        removedSegments: 0,
        removedDiscontinuities:
            (origDiscCount - finalDiscCount).clamp(0, origDiscCount),
        removedDurationSec: 0,
      );
      if (cacheKey != null) {
        _storeCachedResult(cacheKey, m3u8Content, res);
      }
      return res;
    }

    // Zero-copy passthrough fast-path: single block (0 discontinuities), 0 ad
    // rule matches, no CRLF/blank/duplicate-key normalization needed!
    if (origDiscCount == 0 &&
        !anyAdRuleMatch &&
        canZeroCopyPassthrough &&
        !sawDuplicateConsecutiveKey &&
        !sawFooterBeforeTail &&
        nonEmptyLineCount == origLineCount) {
      final res = M3u8AdFilterResult(
        filtered: m3u8Content,
        originalLines: origLineCount,
        filteredLines: origLineCount,
        removedSegments: 0,
        removedDiscontinuities: 0,
        removedDurationSec: 0,
      );
      if (cacheKey != null) {
        _storeCachedResult(cacheKey, m3u8Content, res);
      }
      return res;
    }

    // Determine dominant segment signature across the entire playlist by duration
    // (only needed when >= 2 discontinuity blocks exist and heuristic is active).
    final blockCount = blocks.length;
    String? dominantSig;
    if (config.filterDiscontinuityAds && blockCount >= 2) {
      final sigDurations = <String, double>{};
      var totalDuration = 0.0;
      for (var i = 0; i < blockCount; i++) {
        final segs = blocks[i].segments;
        for (var j = 0; j < segs.length; j++) {
          final seg = segs[j];
          final d = seg.duration > 0 ? seg.duration : 1.0;
          sigDurations[seg.signature] =
              (sigDurations[seg.signature] ?? 0.0) + d;
          totalDuration += d;
        }
      }

      var bestDur = -1.0;
      sigDurations.forEach((sig, dur) {
        if (dur > bestDur) {
          bestDur = dur;
          dominantSig = sig;
        }
      });
      if (totalDuration <= 0 || (bestDur / totalDuration) < 0.65) {
        dominantSig = null;
      }
    }

    final out = <String>[...headerLines];
    String? lastEmittedKey;
    for (var i = out.length - 1; i >= 0; i--) {
      if (out[i].startsWith('#EXT-X-KEY:')) {
        lastEmittedKey = out[i];
        break;
      }
    }

    var emittedAnySegment = false;
    var keptSegments = 0;
    var emittedDiscCount = 0;
    var removedDurationSec = 0.0;

    for (var bIdx = 0; bIdx < blockCount; bIdx++) {
      final block = blocks[bIdx];
      final segs = block.segments;

      // Heuristic: drop short inserted discontinuity ad blocks whose signature
      // diverges completely from the dominant main content signature.
      if (config.filterDiscontinuityAds &&
          blockCount >= 2 &&
          dominantSig != null &&
          (block.precededByDisc || bIdx == 0)) {
        var blockDur = 0.0;
        var allDivergent = segs.isNotEmpty;
        for (var j = 0; j < segs.length; j++) {
          final s = segs[j];
          blockDur += s.duration;
          if (s.signature == dominantSig) {
            allDivergent = false;
          }
        }
        final isShortAdBlock = segs.length <= 20 && blockDur <= 65.0;
        final boundedByDisc =
            block.precededByDisc || (bIdx == 0 && blockCount >= 2);
        if (allDivergent && isShortAdBlock && boundedByDisc) {
          removedDurationSec += blockDur;
          continue;
        }
      }

      // Filter individual segments by pre-evaluated ad URL keyword / regex flag.
      List<_SegmentUnit> kept;
      if (!anyAdRuleMatch) {
        kept = segs;
      } else {
        kept = <_SegmentUnit>[];
        for (var j = 0; j < segs.length; j++) {
          final seg = segs[j];
          if (seg.matchesAdRule) {
            removedDurationSec += seg.duration;
          } else {
            kept.add(seg);
          }
        }
      }

      if (kept.isEmpty) continue;

      if (block.precededByDisc &&
          !config.stripDiscontinuity &&
          emittedAnySegment) {
        out.add('#EXT-X-DISCONTINUITY');
        emittedDiscCount++;
      }

      for (var j = 0; j < kept.length; j++) {
        final seg = kept[j];
        final tags = seg.tags;
        var segHasOwnKey = false;
        for (var tIdx = 0; tIdx < tags.length; tIdx++) {
          if (tags[tIdx].startsWith('#EXT-X-KEY:')) {
            segHasOwnKey = true;
            break;
          }
        }
        if (!segHasOwnKey && seg.keyLine != lastEmittedKey) {
          final keyLine = seg.keyLine;
          if (keyLine != null) {
            out.add(keyLine);
            lastEmittedKey = keyLine;
          }
        }
        for (var tIdx = 0; tIdx < tags.length; tIdx++) {
          final tag = tags[tIdx];
          if (tag.startsWith('#EXT-X-KEY:')) {
            if (lastEmittedKey == tag) continue;
            lastEmittedKey = tag;
          }
          out.add(tag);
        }
        out.add(seg.uri);
        emittedAnySegment = true;
        keptSegments++;
      }
    }

    out.addAll(footerLines);
    final res = M3u8AdFilterResult(
      filtered: out.join('\n'),
      originalLines: origLineCount,
      filteredLines: out.length,
      removedSegments: (totalSegments - keptSegments).clamp(0, totalSegments),
      removedDiscontinuities:
          (origDiscCount - emittedDiscCount).clamp(0, origDiscCount),
      removedDurationSec: removedDurationSec,
    );
    if (cacheKey != null) {
      _storeCachedResult(cacheKey, m3u8Content, res);
    }
    return res;
  }

  static void _storeCachedResult(
    String key,
    String input,
    M3u8AdFilterResult result,
  ) {
    if (_resultCache.length >= _maxCachedResults) {
      _resultCache.remove(_resultCache.keys.first);
    }
    _resultCache[key] = (input: input, result: result);
  }

  static bool _isDiscontinuityTag(String trimmed) =>
      trimmed.startsWith('#EXT-X-DISCONTINUITY') &&
      !trimmed.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE');

  static double parseExtinfDuration(String line) {
    var start = 0;
    final len = line.length;
    while (start < len && line.codeUnitAt(start) <= 0x20) {
      start++;
    }
    if (!line.startsWith('#EXTINF:', start)) return 0.0;
    start += 8; // '#EXTINF:'.length
    final comma = line.indexOf(',', start);
    var end = comma >= 0 ? comma : len;
    while (start < end && line.codeUnitAt(start) <= 0x20) {
      start++;
    }
    while (end > start && line.codeUnitAt(end - 1) <= 0x20) {
      end--;
    }
    if (start >= end) return 0.0;
    final parsed = double.tryParse(line.substring(start, end));
    if (parsed == null || !parsed.isFinite || parsed < 0) return 0.0;
    return parsed;
  }

  static int _stripQueryAndHashIndex(String uri) {
    var end = uri.length;
    final q = uri.indexOf('?');
    if (q >= 0 && q < end) end = q;
    final h = uri.indexOf('#');
    if (h >= 0 && h < end) end = h;
    return end;
  }

  static bool _hasSchemePrefix(String clean) {
    final colon = clean.indexOf(':');
    if (colon <= 0) return false;
    final slash = clean.indexOf('/');
    return slash < 0 || colon < slash;
  }

  static int _alphaPrefixEndIndex(String clean, int fileStart) {
    final len = clean.length;
    var dot = -1;
    for (var i = len - 1; i > fileStart; i--) {
      if (clean.codeUnitAt(i) == 0x2E) {
        dot = i;
        break;
      }
    }
    final stemEnd = dot > fileStart ? dot : len;
    for (var i = fileStart; i < stemEnd; i++) {
      final code = clean.codeUnitAt(i);
      if (code >= 0x30 && code <= 0x39) {
        return i;
      }
    }
    return stemEnd;
  }

  /// Extracts a coarse structural signature `host|dir|alphaPrefix` for a
  /// segment URI so inserted CMS ad blocks hosted on different CDNs,
  /// directories, or filename patterns are cleanly distinguished.
  static String segmentSignature(String uri, {Uri? baseUri}) {
    Uri? parsed;
    if (baseUri != null) {
      try {
        parsed = baseUri.resolve(uri);
      } catch (_) {
        parsed = Uri.tryParse(uri);
      }
    } else {
      parsed = Uri.tryParse(uri);
    }

    if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
      final host = parsed.host.toLowerCase();
      final path = parsed.path;
      final slash = path.lastIndexOf('/');
      final dir = slash >= 0 ? path.substring(0, slash + 1) : '/';
      final file = slash >= 0 ? path.substring(slash + 1) : path;
      final prefix = _alphaPrefixOfFile(file);
      return '$host|${dir.toLowerCase()}|$prefix';
    }

    final cleanEnd = _stripQueryAndHashIndex(uri);
    final clean = cleanEnd == uri.length ? uri : uri.substring(0, cleanEnd);
    final slash = clean.lastIndexOf('/');
    final dir = slash >= 0 ? clean.substring(0, slash + 1) : '';
    final fileStart = slash >= 0 ? slash + 1 : 0;
    final prefixEnd = _alphaPrefixEndIndex(clean, fileStart);
    final prefix = clean.substring(fileStart, prefixEnd).toLowerCase();
    return 'rel|${dir.toLowerCase()}|$prefix';
  }

  static String _alphaPrefixOfFile(String file) {
    final prefixEnd = _alphaPrefixEndIndex(file, 0);
    return file.substring(0, prefixEnd).toLowerCase();
  }
}
