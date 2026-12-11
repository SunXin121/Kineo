import 'dart:convert';
import 'dart:typed_data';

import '../models/vod_item.dart';

/// Candidate video descriptor used to associate external subtitle files in a
/// cloud share with their matching video episode.
class VideoSubtitleCandidate {
  const VideoSubtitleCandidate({
    required this.fid,
    required this.fileName,
    this.pdir = '',
    this.season,
    this.episode,
  });

  final String fid;
  final String fileName;
  final String pdir;
  final int? season;
  final int? episode;
}

/// Discovers, scores, matches, and prepares external subtitle files located
/// inside Quark / UC / Baidu cloud-drive share folders.
class CloudSubtitleMatcher {
  CloudSubtitleMatcher._();

  /// Canonical external subtitle extensions (explicitly excluding `.xml` so
  /// NFO/metadata XML files are never misclassified as subtitles).
  static const List<String> subtitleExtensions = [
    '.ass',
    '.ssa',
    '.srt',
    '.vtt',
    '.sup',
    '.pgs',
    '.idx',
    '.mks',
    '.ttml',
    '.dfxp',
    '.sbv',
    '.lrc',
    '.sub',
  ];

  static const Set<String> _subtitleExtensionSet = {
    '.ass',
    '.ssa',
    '.srt',
    '.vtt',
    '.sup',
    '.pgs',
    '.idx',
    '.mks',
    '.ttml',
    '.dfxp',
    '.sbv',
    '.lrc',
    '.sub',
  };

  static const Set<String> binarySubtitleExtensions = {
    '.sup',
    '.pgs',
    '.idx',
    '.mks',
  };

  static const Set<String> _videoExtensionSet = {
    '.mkv',
    '.mp4',
    '.ts',
    '.m2ts',
    '.mov',
    '.avi',
    '.flv',
    '.m4v',
    '.webm',
    '.wmv',
    '.rmvb',
    '.mpg',
    '.mpeg',
  };

  static const List<String> _langSuffixes = [
    '.zh-hans',
    '.zh-hant',
    '.zh-cn',
    '.zh-tw',
    '.chs&eng',
    '.cht&eng',
    '.chs&jpn',
    '.sc&jp',
    '.tc&jp',
    '.chs-eng',
    '.cht-eng',
    '.bilingual',
    '.chs',
    '.cht',
    '.chi',
    '.zho',
    '.zh',
    '.sc',
    '.tc',
    '.cn',
    '.gb',
    '.big5',
    '.en',
    '.eng',
    '.jp',
    '.jpn',
    '.ja',
    '.kor',
    '.ko',
    '.default',
    '.forced',
    '.sdh',
    '.cc',
    '.ass',
  ];

  static final RegExp _sxxExxRegex = RegExp(
    r'(?:^|[^A-Za-z0-9])S(\d{1,2})\s*[._\-\s]*E[P]?(\d{1,4})(?![0-9])',
    caseSensitive: false,
  );
  static final RegExp _epOnlyRegex = RegExp(
    r'(?:^|[^A-Za-z0-9])(?:EP?|Episode)\s*[._\-#]?\s*(\d{1,4})(?![0-9])',
    caseSensitive: false,
  );
  static final RegExp _cnEpRegex = RegExp(
    r'第\s*(\d{1,4})\s*[集话話回期]',
  );
  static final RegExp _cnSeasonRegex = RegExp(
    r'第\s*(\d{1,2})\s*季',
  );
  static final RegExp _bracketEpRegex = RegExp(
    r'[\[\(【\-\s_](\d{2,4})[\]\)】\.\s_]',
  );

  static const Set<int> _nonEpisodeNumbers = {
    264,
    265,
    480,
    576,
    720,
    1080,
    1440,
    2160,
    4320,
  };

  static bool isSubtitleFileName(String fileName) {
    final ext = subtitleExtension(fileName);
    return ext.isNotEmpty && _subtitleExtensionSet.contains(ext);
  }

  static bool isBinarySubtitleFormat(String fileNameOrExt) {
    final trimmed = fileNameOrExt.trim().toLowerCase();
    if (trimmed.startsWith('.') && !trimmed.substring(1).contains('.')) {
      return binarySubtitleExtensions.contains(trimmed);
    }
    final ext = subtitleExtension(trimmed);
    return binarySubtitleExtensions.contains(ext);
  }

  static String subtitleExtension(String fileName) {
    final trimmed = fileName.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot < 0 || dot == trimmed.length - 1) return '';
    return trimmed.substring(dot).toLowerCase();
  }

  static String stripMediaExtension(String fileName) {
    final trimmed = fileName.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot > 0) {
      final ext = trimmed.substring(dot).toLowerCase();
      if (_subtitleExtensionSet.contains(ext) ||
          _videoExtensionSet.contains(ext)) {
        return trimmed.substring(0, dot);
      }
    }
    return trimmed;
  }

  /// Priority score (higher = preferred):
  /// ASS/SSA (400) > SRT (300) > VTT (220) > SUP/PGS (160) > TTML/LRC/SBV (120)
  /// plus language bonus: 双语 (90) > 简中 (80) > 繁中 (65) > 中文 (55).
  static int subtitlePriorityScore(String fileName) {
    final lower = fileName.trim().toLowerCase();
    int extScore;
    if (lower.endsWith('.ass') || lower.endsWith('.ssa')) {
      extScore = 400;
    } else if (lower.endsWith('.srt')) {
      extScore = 300;
    } else if (lower.endsWith('.vtt')) {
      extScore = 220;
    } else if (lower.endsWith('.sup') || lower.endsWith('.pgs')) {
      extScore = 160;
    } else if (lower.endsWith('.ttml') ||
        lower.endsWith('.dfxp') ||
        lower.endsWith('.lrc') ||
        lower.endsWith('.sbv')) {
      extScore = 120;
    } else {
      extScore = 50;
    }

    int langScore;
    if (lower.contains('双语') ||
        lower.contains('雙語') ||
        lower.contains('bilingual') ||
        lower.contains('chs&') ||
        lower.contains('cht&') ||
        lower.contains('sc&') ||
        lower.contains('tc&') ||
        lower.contains('chs-eng') ||
        lower.contains('中英') ||
        lower.contains('中日')) {
      langScore = 90;
    } else if (lower.contains('chs') ||
        lower.contains('.sc.') ||
        lower.contains('_sc.') ||
        lower.contains('-sc.') ||
        lower.contains('zh-cn') ||
        lower.contains('zh-hans') ||
        lower.contains('简') ||
        lower.contains('.gb.')) {
      langScore = 80;
    } else if (lower.contains('cht') ||
        lower.contains('.tc.') ||
        lower.contains('_tc.') ||
        lower.contains('-tc.') ||
        lower.contains('zh-tw') ||
        lower.contains('zh-hant') ||
        lower.contains('繁') ||
        lower.contains('big5')) {
      langScore = 65;
    } else if (lower.contains('zh') ||
        lower.contains('chi') ||
        lower.contains('zho') ||
        lower.contains('中')) {
      langScore = 55;
    } else {
      langScore = 0;
    }

    return extScore + langScore;
  }

  static String inferLanguageCode(String fileName) {
    final lower = fileName.trim().toLowerCase();
    if (lower.contains('zh-hans') ||
        lower.contains('zh-cn') ||
        lower.contains('chs') ||
        lower.contains('.sc.') ||
        lower.contains('简')) {
      return 'zh-Hans';
    }
    if (lower.contains('zh-hant') ||
        lower.contains('zh-tw') ||
        lower.contains('cht') ||
        lower.contains('.tc.') ||
        lower.contains('繁') ||
        lower.contains('big5')) {
      return 'zh-Hant';
    }
    if (lower.contains('zh') ||
        lower.contains('chi') ||
        lower.contains('zho') ||
        lower.contains('中')) {
      return 'zh';
    }
    if (lower.contains('.eng') ||
        lower.contains('.en.') ||
        lower.contains('english')) {
      return 'en';
    }
    if (lower.contains('.jpn') ||
        lower.contains('.ja.') ||
        lower.contains('.jp.') ||
        lower.contains('日')) {
      return 'ja';
    }
    if (lower.contains('.kor') || lower.contains('.ko.')) {
      return 'ko';
    }
    return '';
  }

  static String buildDisplayLabel(String fileName) {
    final lower = fileName.trim().toLowerCase();
    final ext = subtitleExtension(fileName).replaceFirst('.', '').toUpperCase();
    String langTag = '';
    if (lower.contains('双语') ||
        lower.contains('雙語') ||
        lower.contains('bilingual') ||
        lower.contains('chs&') ||
        lower.contains('cht&') ||
        lower.contains('sc&') ||
        lower.contains('tc&') ||
        lower.contains('中英') ||
        lower.contains('中日')) {
      langTag = '双语';
    } else if (lower.contains('chs') ||
        lower.contains('.sc.') ||
        lower.contains('zh-cn') ||
        lower.contains('zh-hans') ||
        lower.contains('简')) {
      langTag = '简体中文';
    } else if (lower.contains('cht') ||
        lower.contains('.tc.') ||
        lower.contains('zh-tw') ||
        lower.contains('zh-hant') ||
        lower.contains('繁') ||
        lower.contains('big5')) {
      langTag = '繁体中文';
    } else if (lower.contains('zh') ||
        lower.contains('chi') ||
        lower.contains('中')) {
      langTag = '中文';
    } else if (lower.contains('.eng') ||
        lower.contains('.en.') ||
        lower.contains('english')) {
      langTag = 'English';
    } else if (lower.contains('.jpn') ||
        lower.contains('.ja.') ||
        lower.contains('.jp.')) {
      langTag = '日本語';
    }

    if (langTag.isNotEmpty && ext.isNotEmpty) {
      return '外挂 · $langTag ($ext)';
    }
    final stem = stripMediaExtension(fileName);
    final shortStem =
        stem.length > 26 ? '${stem.substring(0, 26)}…' : stem;
    return ext.isNotEmpty ? '外挂 · $shortStem ($ext)' : '外挂 · $shortStem';
  }

  static ({int? season, int? episode}) parseSeasonEpisode(String fileName) {
    final stem = stripMediaExtension(fileName);
    final se = _sxxExxRegex.firstMatch(stem);
    if (se != null) {
      return (
        season: int.tryParse(se.group(1) ?? ''),
        episode: int.tryParse(se.group(2) ?? ''),
      );
    }

    int? season;
    final cnS = _cnSeasonRegex.firstMatch(stem);
    if (cnS != null) {
      season = int.tryParse(cnS.group(1) ?? '');
    }

    final cnE = _cnEpRegex.firstMatch(stem);
    if (cnE != null) {
      return (season: season, episode: int.tryParse(cnE.group(1) ?? ''));
    }

    final ep = _epOnlyRegex.firstMatch(stem);
    if (ep != null) {
      return (season: season, episode: int.tryParse(ep.group(1) ?? ''));
    }

    for (final m in _bracketEpRegex.allMatches(stem)) {
      final n = int.tryParse(m.group(1) ?? '');
      if (n != null && _isPlausibleEpisode(n)) {
        return (season: season, episode: n);
      }
    }

    return (season: season, episode: null);
  }

  static bool _isPlausibleEpisode(int n) {
    if (n <= 0 || n >= 5000) return false;
    if (_nonEpisodeNumbers.contains(n)) return false;
    if (n >= 1900 && n <= 2099) return false;
    return true;
  }

  static String _stripLangSuffix(String stem) {
    var cur = stem.toLowerCase();
    for (var pass = 0; pass < 3; pass++) {
      var changed = false;
      for (final suffix in _langSuffixes) {
        if (cur.endsWith(suffix)) {
          cur = cur.substring(0, cur.length - suffix.length);
          changed = true;
        }
      }
      if (!changed) break;
    }
    return cur;
  }

  /// Matches a single subtitle file to its best candidate video FID in the share.
  static String? matchSubtitleToVideo({
    required String subtitleName,
    required String subtitlePdir,
    required List<VideoSubtitleCandidate> videos,
  }) {
    if (videos.isEmpty) return null;
    final subStem = stripMediaExtension(subtitleName).toLowerCase();
    final subClean = _stripLangSuffix(subStem);

    // 1. Exact stem / language-stripped stem / prefix match (same folder first).
    for (final preferSameDir in const [true, false]) {
      for (final v in videos) {
        if (preferSameDir && v.pdir != subtitlePdir) continue;
        final vStem = stripMediaExtension(v.fileName).toLowerCase();
        if (subStem == vStem ||
            subClean == vStem ||
            subStem.startsWith('$vStem.') ||
            subStem.startsWith('${vStem}_') ||
            subStem.startsWith('$vStem-')) {
          return v.fid;
        }
      }
    }

    // 2. Parsed (season, episode) match (same folder first).
    final subSe = parseSeasonEpisode(subtitleName);
    if (subSe.episode != null) {
      for (final preferSameDir in const [true, false]) {
        for (final v in videos) {
          if (preferSameDir && v.pdir != subtitlePdir) continue;
          final vEp = v.episode ?? parseSeasonEpisode(v.fileName).episode;
          final vSeason = v.season ?? parseSeasonEpisode(v.fileName).season;
          if (vEp == subSe.episode &&
              (subSe.season == null ||
                  vSeason == null ||
                  subSe.season == vSeason)) {
            return v.fid;
          }
        }
      }
    }

    // 3. Single video share fallback.
    if (videos.length == 1) {
      return videos.first.fid;
    }

    return null;
  }

  /// Associates all discovered subtitles in a share with their corresponding
  /// video FIDs in O(V + S) indexed time, sorted by [subtitlePriorityScore]
  /// descending (capped per video).
  static Map<String, List<CloudSubtitleRef>> matchSubtitlesForVideos({
    required List<VideoSubtitleCandidate> videos,
    required List<CloudSubtitleRef> subtitles,
    int maxPerVideo = 5,
  }) {
    if (videos.isEmpty || subtitles.isEmpty) return const {};

    // Pre-index all videos once: stem, pdir, and parsed (season, episode).
    final prepared = <_PreparedVideoCandidate>[];
    final exactByDirAndStem = <(String, String), String>{};
    final exactByStem = <String, String>{};
    final byDir = <String, List<_PreparedVideoCandidate>>{};
    final byDirAndEp = <(String, int), List<_PreparedVideoCandidate>>{};
    final byEp = <int, List<_PreparedVideoCandidate>>{};

    for (var i = 0; i < videos.length; i++) {
      final v = videos[i];
      final stem = stripMediaExtension(v.fileName).toLowerCase();
      final int? season;
      final int? episode;
      if (v.episode != null || v.season != null) {
        season = v.season;
        episode = v.episode;
      } else {
        final se = parseSeasonEpisode(v.fileName);
        season = se.season;
        episode = se.episode;
      }
      final pv = _PreparedVideoCandidate(
        fid: v.fid,
        pdir: v.pdir,
        stem: stem,
        season: season,
        episode: episode,
      );
      prepared.add(pv);
      exactByDirAndStem.putIfAbsent((v.pdir, stem), () => v.fid);
      exactByStem.putIfAbsent(stem, () => v.fid);
      byDir.putIfAbsent(v.pdir, () => <_PreparedVideoCandidate>[]).add(pv);
      if (episode != null) {
        byDirAndEp
            .putIfAbsent((v.pdir, episode), () => <_PreparedVideoCandidate>[])
            .add(pv);
        byEp.putIfAbsent(episode, () => <_PreparedVideoCandidate>[]).add(pv);
      }
    }

    String? matchFast(CloudSubtitleRef sub) {
      final subStem = stripMediaExtension(sub.fileName).toLowerCase();
      final subClean = _stripLangSuffix(subStem);
      final pdir = sub.pdir;

      // 1a. Same-dir exact stem / language-stripped stem / prefix match.
      final sameDirExact = exactByDirAndStem[(pdir, subStem)] ??
          exactByDirAndStem[(pdir, subClean)];
      if (sameDirExact != null) return sameDirExact;

      final sameDirList = byDir[pdir];
      if (sameDirList != null) {
        for (var i = 0; i < sameDirList.length; i++) {
          final v = sameDirList[i];
          if (_hasDelimiterPrefix(subStem, v.stem)) {
            return v.fid;
          }
        }
      }

      // 1b. Cross-dir exact stem / language-stripped stem / prefix match.
      final crossExact = exactByStem[subStem] ?? exactByStem[subClean];
      if (crossExact != null) return crossExact;

      for (var i = 0; i < prepared.length; i++) {
        final v = prepared[i];
        if (v.pdir == pdir) continue;
        if (_hasDelimiterPrefix(subStem, v.stem)) {
          return v.fid;
        }
      }

      // 2. O(1) indexed (season, episode) match (same folder first).
      final subSe = parseSeasonEpisode(sub.fileName);
      final subEp = subSe.episode;
      if (subEp != null) {
        final sameDirEp = byDirAndEp[(pdir, subEp)];
        if (sameDirEp != null) {
          for (var i = 0; i < sameDirEp.length; i++) {
            final v = sameDirEp[i];
            if (subSe.season == null ||
                v.season == null ||
                subSe.season == v.season) {
              return v.fid;
            }
          }
        }
        final anyDirEp = byEp[subEp];
        if (anyDirEp != null) {
          for (var i = 0; i < anyDirEp.length; i++) {
            final v = anyDirEp[i];
            if (subSe.season == null ||
                v.season == null ||
                subSe.season == v.season) {
              return v.fid;
            }
          }
        }
      }

      // 3. Single video share fallback.
      if (prepared.length == 1) {
        return prepared.first.fid;
      }
      return null;
    }

    final grouped = <String, List<({CloudSubtitleRef ref, int score})>>{};
    for (var i = 0; i < subtitles.length; i++) {
      final sub = subtitles[i];
      final matchedFid = matchFast(sub);
      if (matchedFid == null || matchedFid.isEmpty) continue;
      final enriched = sub.copyWith(
        language: sub.language.isNotEmpty
            ? sub.language
            : inferLanguageCode(sub.fileName),
        label: sub.label.isNotEmpty
            ? sub.label
            : buildDisplayLabel(sub.fileName),
      );
      grouped.putIfAbsent(matchedFid, () => []).add((
        ref: enriched,
        score: subtitlePriorityScore(sub.fileName),
      ));
    }

    final result = <String, List<CloudSubtitleRef>>{};
    grouped.forEach((fid, list) {
      list.sort((a, b) {
        final cmp = b.score.compareTo(a.score);
        if (cmp != 0) return cmp;
        return a.ref.fileName.compareTo(b.ref.fileName);
      });
      final seen = <String>{};
      final deduped = <CloudSubtitleRef>[];
      for (var i = 0; i < list.length; i++) {
        final s = list[i].ref;
        if (seen.add('${s.fid}::${s.fileName.toLowerCase()}')) {
          deduped.add(s);
          if (deduped.length >= maxPerVideo) break;
        }
      }
      result[fid] = deduped;
    });
    return result;
  }

  static bool _hasDelimiterPrefix(String subStem, String videoStem) {
    final vLen = videoStem.length;
    if (vLen == 0 || subStem.length <= vLen) return false;
    final nextCu = subStem.codeUnitAt(vLen);
    // Must be '.', '_', or '-' immediately after `videoStem`.
    if (nextCu != 0x2E && nextCu != 0x5F && nextCu != 0x2D) return false;
    return subStem.startsWith(videoStem);
  }

  /// Normalizes downloaded subtitle bytes for `libmpv`:
  /// - Binary subtitles (`.sup` / `.pgs` / `.idx` / `.mks`) are returned untouched.
  /// - UTF-16LE / UTF-16BE text subtitles are decoded and re-encoded as clean UTF-8.
  /// - UTF-8 BOM is stripped so parsers don't choke on the leading BOM.
  static Uint8List normalizeSubtitleBytes(Uint8List raw, String fileName) {
    if (raw.isEmpty || isBinarySubtitleFormat(fileName)) return raw;
    if (raw.length >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF) {
      return Uint8List.sublistView(raw, 3);
    }
    if (raw.length >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) {
      // UTF-16 LE -> unboxed Uint16List
      final unitCount = (raw.length - 2) >> 1;
      final codeUnits = Uint16List(unitCount);
      for (var u = 0, i = 2; u < unitCount; u++, i += 2) {
        codeUnits[u] = raw[i] | (raw[i + 1] << 8);
      }
      return Uint8List.fromList(utf8.encode(String.fromCharCodes(codeUnits)));
    }
    if (raw.length >= 2 && raw[0] == 0xFE && raw[1] == 0xFF) {
      // UTF-16 BE -> unboxed Uint16List
      final unitCount = (raw.length - 2) >> 1;
      final codeUnits = Uint16List(unitCount);
      for (var u = 0, i = 2; u < unitCount; u++, i += 2) {
        codeUnits[u] = (raw[i] << 8) | raw[i + 1];
      }
      return Uint8List.fromList(utf8.encode(String.fromCharCodes(codeUnits)));
    }
    return raw;
  }
}

class _PreparedVideoCandidate {
  const _PreparedVideoCandidate({
    required this.fid,
    required this.pdir,
    required this.stem,
    required this.season,
    required this.episode,
  });

  final String fid;
  final String pdir;
  final String stem;
  final int? season;
  final int? episode;
}
