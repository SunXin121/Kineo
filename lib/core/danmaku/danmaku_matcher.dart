import 'danmaku_models.dart';

/// Faithful Dart port of `moontv-desktop/src/lib/danmakuMatch.ts` with all
/// regular expressions precompiled once and zero-allocation fast paths for
/// already-clean titles.
abstract final class DanmakuMatcher {
  static final RegExp _sourceTagRe = RegExp(r'【[^】]*】');
  static final RegExp _wsRe = RegExp(r'\s+');
  static final RegExp _dotUnderscoreRe = RegExp(r'[._]+');
  static final RegExp _videoExtRe = RegExp(
    r'\.(?:mp4|mkv|avi|mov|flv|wmv|webm|ts|m2ts|m4v|rmvb|mpg|mpeg|iso)$',
    caseSensitive: false,
  );
  static final RegExp _extCaptureRe = RegExp(
    r'(\.(?:mp4|mkv|avi|mov|flv|wmv|webm|ts|m2ts|m4v|rmvb|mpg|mpeg|iso))$',
    caseSensitive: false,
  );
  static final RegExp _bracketsRe = RegExp(r'\[[^\]]*\]|\([^)]*\)|（[^）]*）');
  static final RegExp _fromTailRe = RegExp(
    r'\s+from\s+.+$',
    caseSensitive: false,
  );
  static final RegExp _techTailRe = RegExp(
    r'(?:^|[\s._\-])(?:2160p|4k|uhd|1080p|1080i|720p|480p|hdr10\+?|hdr|dv|dovi|dolby|remux|bluray|blu-ray|bdrip|web-dl|webdl|webrip|hdtv|hevc|x265|h\.?265|x264|h\.?264|av1|10bit|60fps|120fps|atmos|truehd|dts(?:-hd)?|aac|flac|高码率?|杜比视界|杜比|全景声|全\d+集|更新至\d+集?|国粤双语|国语|粤语|双语|多音轨|中英?双?字|特效字幕|简繁|内封|内嵌|无删减|未删减|导演剪辑版|加长版|臻彩|高帧率)(?:[\s._\-].*)?$',
    caseSensitive: false,
  );
  static final RegExp _techTokenAllRe = RegExp(
    r'(?:2160p|4k|uhd|1080p|1080i|720p|480p|hdr10\+?|hdr|dv|dovi|dolby|remux|bluray|blu-ray|bdrip|web-dl|webdl|webrip|hdtv|hevc|x265|h\.?265|x264|h\.?264|av1|10bit|60fps|120fps|atmos|truehd|dts(?:-hd)?|aac|flac|高码率?|杜比视界|杜比|全景声|全\d+集|更新至\d+集?|国粤双语|国语|粤语|双语|多音轨|中英?双?字|特效字幕|简繁|内封|内嵌|无删减|未删减|导演剪辑版|加长版|臻彩|高帧率|正片|高清|超清|蓝光|原画|原盘|流畅|标清|完结|合集)',
    caseSensitive: false,
  );
  static final RegExp _seSpanRe = RegExp(
    r'S\d{1,2}\s*[.\-_ ]?\s*E(?:P)?\d{1,4}',
    caseSensitive: false,
  );
  static final RegExp _epSpecialSpanRe = RegExp(
    r'(?:^|[\s._\-])(?:EP?|SP|OVA|OAD)\s*\d{1,4}(?:$|[\s._\-])',
    caseSensitive: false,
  );
  static final RegExp _cnEpisodeSpanRe = RegExp(r'第\s*\d{1,4}\s*[集话話季期部]');
  static final RegExp _digitsRe = RegExp(r'[0-9]+');
  static final RegExp _bracketYearRe = RegExp(r'[（(]\s*(?:19|20)\d{2}\s*[)）]');
  static final RegExp _normStripRe = RegExp(
    r'''[\s\-_.:：·、,，。!！?？()（）【】\[\]「」『』《》〈〉'"“”‘’/\\|｜]+''',
  );
  static final RegExp _cnEpExtractRe = RegExp(r'第\s*(\d{1,4})\s*[集话話期]');
  static final RegExp _enEpExtractRe = RegExp(
    r'(?:^|[\s._\-\[\(])E[P]?\s*(\d{1,4})(?:\b|$)',
    caseSensitive: false,
  );
  static final RegExp _pureEpExtractRe = RegExp(r'^\s*(\d{1,4})\s*$');

  /// Fast zero-allocation check whether [s] contains `'【'` or non-normalized
  /// ASCII/Unicode whitespace.
  static bool _isAlreadyCleanOfSourceAndWs(String s) {
    final len = s.length;
    if (len == 0) return true;
    var prevSpace = true; // Leading space is non-clean
    for (var i = 0; i < len; i++) {
      final cu = s.codeUnitAt(i);
      if (cu == 0x3010 /* 【 */) return false;
      if (cu <= 0x20 || cu == 0x00A0 || cu == 0x3000) {
        if (cu != 0x20 || prevSpace || i == len - 1) return false;
        prevSpace = true;
      } else {
        prevSpace = false;
      }
    }
    return true;
  }

  /// Strips `【...】` source tags and collapses whitespace.
  static String stripDanmakuSource(String title) {
    if (title.isEmpty) return title;
    if (_isAlreadyCleanOfSourceAndWs(title)) return title;
    final stripped =
        title.contains('【') ? title.replaceAll(_sourceTagRe, ' ') : title;
    return stripped.replaceAll(_wsRe, ' ').trim();
  }

  /// Cleans a media title or cloud filename for DanDanPlay search/match.
  static String cleanMediaTitle(String raw) {
    var s = stripDanmakuSource(raw);
    if (s.isEmpty) return s;
    s = s.replaceAll(_videoExtRe, '');
    s = s.replaceAll(_bracketsRe, ' ');
    s = s.replaceAll(_fromTailRe, '');
    s = s.replaceAll(_techTailRe, '');
    s = s.replaceAll(_dotUnderscoreRe, ' ').replaceAll(_wsRe, ' ').trim();
    if (s.startsWith('夸克分享 ')) return '';
    return s;
  }

  /// Aggressive normalization for title comparison in anime candidate scoring.
  static String normalizeForMatch(String raw) {
    var s = stripDanmakuSource(raw);
    if (s.isEmpty) return s;
    s = s.replaceAll(_fromTailRe, '');
    s = s.replaceAll(_bracketYearRe, '');
    return s.replaceAll(_normStripRe, '').toLowerCase();
  }

  /// Prevents sending meaningless filenames like `4K高码率.mp4` or `01.mkv` to
  /// `/api/v2/match`.
  static bool fileNameHasMeaningfulTitle(String fileName) {
    var s = fileName.trim();
    if (s.isEmpty) return false;
    s = s.replaceAll(_videoExtRe, '');
    s = s.replaceAll(_bracketsRe, ' ');
    if (s.contains('【')) s = s.replaceAll(_sourceTagRe, ' ');
    s = s.replaceAll(_seSpanRe, ' ');
    s = s.replaceAll(_epSpecialSpanRe, ' ');
    s = s.replaceAll(_cnEpisodeSpanRe, ' ');
    s = s.replaceAll(_techTokenAllRe, ' ');
    s = s.replaceAll(_digitsRe, '');
    s = s.replaceAll(_normStripRe, '');
    return s.length >= 2;
  }

  /// Generates ordered deduplicated filename candidates for `/api/v2/match`.
  static List<String> buildMatchFileNames({
    required String title,
    String fileName = '',
    int episodeIndex = 0,
    int totalFiles = 1,
    int? season,
    int? episode,
  }) {
    final trimmedFile = fileName.trim();
    final extMatch = _extCaptureRe.firstMatch(trimmedFile);
    final ext = extMatch?.group(1) ?? '.mp4';

    final candidates = <String>[];
    final seen = <String>{};
    void add(String value) {
      final v = value.trim();
      if (v.isNotEmpty && seen.add(v)) {
        candidates.add(v);
      }
    }

    final hasTitleInFile = fileNameHasMeaningfulTitle(trimmedFile);
    if (hasTitleInFile) {
      add(trimmedFile);
    }

    final cleanedTitle = cleanMediaTitle(title);
    if (cleanedTitle.isNotEmpty) {
      final isSeries = totalFiles > 1 || episode != null || season != null;
      if (isSeries) {
        final epNum = episode ?? (episodeIndex + 1);
        final epTag = 'E${epNum.toString().padLeft(2, '0')}';
        final sTag = season != null
            ? 'S${season.toString().padLeft(2, '0')}'
            : 'S01';
        add('$cleanedTitle $sTag$epTag$ext');
        add('$cleanedTitle 第$epNum集$ext');
      } else {
        add('$cleanedTitle$ext');
      }
    }

    if (!hasTitleInFile && candidates.isEmpty && trimmedFile.isNotEmpty) {
      add(trimmedFile);
    }

    return candidates;
  }

  /// Scores and picks the best matching anime from `/api/v2/search/anime`
  /// results. Returns `null` if no candidate meets the minimum match bar.
  static DanmakuAnime? pickBestDanmakuAnime(
    List<DanmakuAnime> animes,
    String rawTitle, {
    String year = '',
    int totalFiles = 1,
  }) {
    if (animes.isEmpty) return null;
    final cleaned = cleanMediaTitle(rawTitle);
    final queryNorm =
        normalizeForMatch(cleaned.isNotEmpty ? cleaned : rawTitle.trim());
    if (queryNorm.isEmpty) return null;

    final cleanYear = year.trim();
    final queryLen = queryNorm.length;
    DanmakuAnime? best;
    var bestScore = -1;

    for (var i = 0; i < animes.length; i++) {
      final anime = animes[i];
      final candNorm = normalizeForMatch(anime.animeTitle);
      if (candNorm.isEmpty) continue;

      int score;
      if (candNorm == queryNorm) {
        score = 120;
      } else if (candNorm.startsWith(queryNorm) ||
          candNorm.endsWith(queryNorm)) {
        score = 85;
      } else if (candNorm.contains(queryNorm)) {
        score = 70;
      } else if (queryLen >= 3 &&
          candNorm.length >= 2 &&
          queryNorm.contains(candNorm)) {
        score = 55;
      } else {
        continue;
      }

      final lenDiff = (candNorm.length - queryLen).abs();
      score -= lenDiff > 20 ? 20 : lenDiff;

      if (cleanYear.isNotEmpty &&
          (anime.animeTitle.contains(cleanYear) ||
              anime.startDate.startsWith(cleanYear))) {
        score += 20;
      }

      if (anime.episodeCount > 0) {
        if (totalFiles == 1 && anime.episodeCount == 1) {
          score += 15;
        } else if (totalFiles > 1 && anime.episodeCount >= totalFiles) {
          score += 12;
        }
      }

      if (score > bestScore) {
        bestScore = score;
        best = anime;
      }
    }
    return best;
  }

  /// Extracts a numeric episode index from a DanDanPlay episode title.
  static int? extractEpisodeNumFromTitle(String title) {
    final clean = stripDanmakuSource(title);
    if (clean.isEmpty) return null;
    final cn = _cnEpExtractRe.firstMatch(clean);
    if (cn != null) return int.tryParse(cn.group(1) ?? '');
    final ep = _enEpExtractRe.firstMatch(clean);
    if (ep != null) return int.tryParse(ep.group(1) ?? '');
    final pure = _pureEpExtractRe.firstMatch(clean);
    if (pure != null) return int.tryParse(pure.group(1) ?? '');
    return null;
  }

  /// Selects the best episode from a bangumi episode list.
  static DanmakuEpisode? pickBestDanmakuEpisode(
    List<DanmakuEpisode> episodes, {
    int episodeIndex = 0,
    int? episodeNumber,
    int totalFiles = 1,
  }) {
    if (episodes.isEmpty) return null;
    if (episodes.length == 1 && totalFiles == 1) return episodes.first;

    final targetEp = episodeNumber ?? (episodeIndex + 1);
    for (var i = 0; i < episodes.length; i++) {
      final ep = episodes[i];
      final num = extractEpisodeNumFromTitle(ep.episodeTitle);
      if (num != null && num == targetEp) {
        return ep;
      }
    }
    if (episodeNumber != null &&
        episodeNumber >= 1 &&
        episodeNumber - 1 < episodes.length) {
      return episodes[episodeNumber - 1];
    }
    if (episodeIndex >= 0 && episodeIndex < episodes.length) {
      return episodes[episodeIndex];
    }
    if (totalFiles == 1) return episodes.first;
    return null;
  }
}
