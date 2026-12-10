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
    this.keyLine,
  });

  final List<String> tags;
  final String uri;
  final double duration;
  final String signature;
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

  static M3u8AdFilterResult filter(
    String m3u8Content, {
    M3u8AdFilterConfig config = M3u8AdFilterConfig.defaults,
    Uri? baseUri,
  }) {
    final normalizedIn = m3u8Content.replaceAll('\r\n', '\n');
    final origLines = normalizedIn.split('\n');
    final origLineCount = normalizedIn.isEmpty ? 0 : origLines.length;

    if (!config.enabled || normalizedIn.trim().isEmpty) {
      return M3u8AdFilterResult(
        filtered: normalizedIn,
        originalLines: origLineCount,
        filteredLines: origLineCount,
        removedSegments: 0,
        removedDiscontinuities: 0,
        removedDurationSec: 0,
      );
    }

    // Never alter master playlists (#EXT-X-STREAM-INF without #EXTINF media segments).
    if (normalizedIn.contains('#EXT-X-STREAM-INF') &&
        !normalizedIn.contains('#EXTINF:')) {
      return M3u8AdFilterResult(
        filtered: normalizedIn,
        originalLines: origLineCount,
        filteredLines: origLineCount,
        removedSegments: 0,
        removedDiscontinuities: 0,
        removedDurationSec: 0,
      );
    }

    final keywords = <String>[
      for (final kw in defaultAdKeywords) kw.toLowerCase(),
    ];
    for (final raw in config.customKeywords) {
      final low = raw.trim().toLowerCase();
      if (low.isNotEmpty && !keywords.contains(low)) {
        keywords.add(low);
      }
    }

    final customRegexes = <RegExp>[];
    for (final pattern in config.customRegexPatterns) {
      final p = pattern.trim();
      if (p.isEmpty) continue;
      try {
        customRegexes.add(RegExp(p, caseSensitive: false));
      } catch (_) {
        // Ignore invalid user regex safely.
      }
    }

    final headerLines = <String>[];
    final blocks = <_SegmentBlock>[];
    final footerLines = <String>[];

    var seenFirstSegmentOrDisc = false;
    var curBlockDisc = false;
    var curBlock = <_SegmentUnit>[];
    var pendingTags = <String>[];
    String? activeKey;
    var origDiscCount = 0;

    for (final raw in origLines) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;

      if (trimmed.startsWith('#EXT-X-ENDLIST')) {
        footerLines.add(trimmed);
        continue;
      }

      if (_isDiscontinuityTag(trimmed)) {
        origDiscCount++;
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
        continue;
      }

      if (trimmed.startsWith('#EXT-X-KEY:')) {
        activeKey = trimmed;
        if (!seenFirstSegmentOrDisc) {
          headerLines.add(trimmed);
        } else {
          pendingTags.add(trimmed);
        }
        continue;
      }

      if (trimmed.startsWith('#')) {
        if (!seenFirstSegmentOrDisc &&
            !trimmed.startsWith('#EXTINF:') &&
            !trimmed.startsWith('#EXT-X-BYTERANGE:') &&
            !trimmed.startsWith('#EXT-X-PROGRAM-DATE-TIME:')) {
          headerLines.add(trimmed);
        } else {
          seenFirstSegmentOrDisc = true;
          pendingTags.add(trimmed);
        }
        continue;
      }

      // Media segment URI line.
      seenFirstSegmentOrDisc = true;
      double duration = 0.0;
      for (var i = pendingTags.length - 1; i >= 0; i--) {
        if (pendingTags[i].startsWith('#EXTINF:')) {
          duration = parseExtinfDuration(pendingTags[i]);
          break;
        }
      }
      final sig = segmentSignature(trimmed, baseUri: baseUri);
      curBlock.add(
        _SegmentUnit(
          tags: pendingTags,
          uri: trimmed,
          duration: duration,
          signature: sig,
          keyLine: activeKey,
        ),
      );
      pendingTags = <String>[];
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
      footerLines.insertAll(0, pendingTags);
    }

    var totalSegments = 0;
    for (final b in blocks) {
      totalSegments += b.segments.length;
    }

    if (totalSegments == 0) {
      final filteredLinesList = origLines.where((l) {
        final t = l.trim();
        return !(config.stripDiscontinuity && _isDiscontinuityTag(t));
      }).toList();
      final outStr = filteredLinesList.join('\n');
      final finalDiscCount =
          filteredLinesList.where((l) => _isDiscontinuityTag(l.trim())).length;
      return M3u8AdFilterResult(
        filtered: outStr,
        originalLines: origLineCount,
        filteredLines: filteredLinesList.length,
        removedSegments: 0,
        removedDiscontinuities:
            (origDiscCount - finalDiscCount).clamp(0, origDiscCount),
        removedDurationSec: 0,
      );
    }

    // Determine dominant segment signature across the entire playlist by duration.
    final sigDurations = <String, double>{};
    var totalDuration = 0.0;
    for (final b in blocks) {
      for (final seg in b.segments) {
        final d = seg.duration > 0 ? seg.duration : 1.0;
        sigDurations[seg.signature] = (sigDurations[seg.signature] ?? 0.0) + d;
        totalDuration += d;
      }
    }

    String? dominantSig;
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

    final blockCount = blocks.length;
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

    bool matchesAdKeywordOrRegex(String uri) {
      final lower = uri.toLowerCase();
      for (final kw in keywords) {
        if (lower.contains(kw)) return true;
      }
      for (final re in customRegexes) {
        if (re.hasMatch(uri)) return true;
      }
      return false;
    }

    for (var bIdx = 0; bIdx < blocks.length; bIdx++) {
      final block = blocks[bIdx];
      final segs = block.segments;

      // Heuristic: drop short inserted discontinuity ad blocks whose signature
      // diverges completely from the dominant main content signature.
      if (config.filterDiscontinuityAds &&
          blockCount >= 2 &&
          dominantSig != null &&
          (block.precededByDisc || bIdx == 0)) {
        final blockDur = segs.fold<double>(0.0, (sum, s) => sum + s.duration);
        final allDivergent =
            segs.isNotEmpty && segs.every((s) => s.signature != dominantSig);
        final isShortAdBlock = segs.length <= 20 && blockDur <= 65.0;
        final boundedByDisc =
            block.precededByDisc || (bIdx == 0 && blockCount >= 2);
        if (allDivergent && isShortAdBlock && boundedByDisc) {
          removedDurationSec += blockDur;
          continue;
        }
      }

      // Filter individual segments by ad URL keyword / regex.
      final kept = <_SegmentUnit>[];
      for (final seg in segs) {
        if (matchesAdKeywordOrRegex(seg.uri)) {
          removedDurationSec += seg.duration;
        } else {
          kept.add(seg);
        }
      }

      if (kept.isEmpty) continue;

      if (block.precededByDisc &&
          !config.stripDiscontinuity &&
          emittedAnySegment) {
        out.add('#EXT-X-DISCONTINUITY');
        emittedDiscCount++;
      }

      for (final seg in kept) {
        final segHasOwnKey =
            seg.tags.any((t) => t.startsWith('#EXT-X-KEY:'));
        if (!segHasOwnKey && seg.keyLine != lastEmittedKey) {
          final keyLine = seg.keyLine;
          if (keyLine != null) {
            out.add(keyLine);
            lastEmittedKey = keyLine;
          }
        }
        for (final tag in seg.tags) {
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
    final filteredText = out.join('\n');
    return M3u8AdFilterResult(
      filtered: filteredText,
      originalLines: origLineCount,
      filteredLines: out.length,
      removedSegments: (totalSegments - keptSegments).clamp(0, totalSegments),
      removedDiscontinuities:
          (origDiscCount - emittedDiscCount).clamp(0, origDiscCount),
      removedDurationSec: removedDurationSec,
    );
  }

  static bool _isDiscontinuityTag(String trimmed) =>
      trimmed.startsWith('#EXT-X-DISCONTINUITY') &&
      !trimmed.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE');

  static double parseExtinfDuration(String line) {
    final trimmed = line.trimLeft();
    if (!trimmed.startsWith('#EXTINF:')) return 0.0;
    final rest = trimmed.substring('#EXTINF:'.length);
    final numPart = rest.split(',').first.trim();
    final parsed = double.tryParse(numPart);
    if (parsed == null || !parsed.isFinite || parsed < 0) return 0.0;
    return parsed;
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

    final clean = uri.split(RegExp(r'[?#]')).first;
    final slash = clean.lastIndexOf('/');
    final dir = slash >= 0 ? clean.substring(0, slash + 1) : '';
    final file = slash >= 0 ? clean.substring(slash + 1) : clean;
    final prefix = _alphaPrefixOfFile(file);
    return 'rel|${dir.toLowerCase()}|$prefix';
  }

  static String _alphaPrefixOfFile(String file) {
    final dot = file.lastIndexOf('.');
    final stem = dot > 0 ? file.substring(0, dot) : file;
    final buf = StringBuffer();
    for (final code in stem.codeUnits) {
      if (code >= 0x30 && code <= 0x39) break; // stop at first ASCII digit
      buf.writeCharCode(code);
    }
    return buf.toString().toLowerCase();
  }
}
