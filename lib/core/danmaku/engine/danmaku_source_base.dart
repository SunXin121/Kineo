import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../models/site_config.dart';
import '../../utils/http_client.dart';
import '../../utils/traditional_simplified.dart';
import '../danmaku_models.dart';
import 'danmaku_codec.dart';

/// A single episode target discovered by a built-in Danmaku source.
class BuiltInEpisodeLink {
  const BuiltInEpisodeLink({
    required this.episodeId,
    required this.title,
    required this.url,
    required this.platform,
    this.sort = '',
  });

  final int episodeId;
  final String title;

  /// Either an official watch URL (`https://v.qq.com/...`, `https://www.iqiyi.com/...`)
  /// or a source-native episode identifier (`renren:...`, `hanjutv:...`, `lanerc:...`, etc.).
  final String url;

  /// Platform or source key (`qq`, `qiyi`, `youku`, `imgo`, `bilibili1`, `migu`,
  /// `sohu`, `leshi`, `xigua`, `renren`, `hanjutv`, `bahamut`, `dandan`,
  /// `maiduidui`, `aiyifan`, `hongguo`, `animeko`, `lanerc`, `5dm`).
  final String platform;
  final String sort;

  DanmakuEpisode toDanmakuEpisode() => DanmakuEpisode(
        episodeId: episodeId,
        episodeTitle: title,
      );
}

/// Complete anime search result produced by a built-in source along with its
/// discovered episode list.
class BuiltInAnimeEntry {
  const BuiltInAnimeEntry({
    required this.anime,
    required this.episodes,
    this.aliases = const [],
  });

  final DanmakuAnime anime;
  final List<BuiltInEpisodeLink> episodes;
  final List<String> aliases;
}

/// Shared execution context passed into every built-in Danmaku source.
class BuiltInDanmakuContext {
  BuiltInDanmakuContext({
    required this.http,
    required this.settings,
    this.tmdbToken = '',
    this.vodSites = const [],
    this.cancelToken,
    this.isCancelled,
  });

  final HttpClient http;
  final DanmakuSettings settings;
  final String tmdbToken;
  final List<SiteConfig> vodSites;
  final CancelToken? cancelToken;
  final bool Function()? isCancelled;

  static const int _isolateJsonThresholdChars = 49152; // 48 KB

  static const String chromeUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static const String macChromeUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  static const Set<String> vodAllowedPlatforms = {
    'qiyi',
    'bilibili1',
    'imgo',
    'youku',
    'qq',
    'migu',
    'sohu',
    'leshi',
    'xigua',
    'maiduidui',
    'aiyifan',
  };

  bool get cancelled {
    if (cancelToken != null && cancelToken!.isCancelled) return true;
    if (isCancelled != null && isCancelled!()) {
      if (cancelToken != null && !cancelToken!.isCancelled) {
        cancelToken!.cancel('stale danmaku request');
      }
      return true;
    }
    return false;
  }

  CancelToken? _resolveCancelToken() {
    if (cancelled) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: ''),
        reason: 'stale danmaku request',
      );
    }
    return cancelToken;
  }

  static bool _defaultValidateStatus(int? status) =>
      status != null && status >= 200 && status < 400;

  Future<dynamic> _decodeJsonPayload(String text) {
    if (text.length >= _isolateJsonThresholdChars) {
      return Isolate.run(() => HttpClient.decodeLenientJson(text));
    }
    return Future<dynamic>.value(HttpClient.decodeLenientJson(text));
  }

  Future<Response<String>> getRaw(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
    bool followRedirects = true,
    bool Function(int?)? validateStatus,
  }) {
    final token = _resolveCancelToken();
    return http.dio.get<String>(
      url,
      cancelToken: token,
      options: Options(
        headers: headers == null
            ? const {'User-Agent': chromeUa}
            : <String, String>{'User-Agent': chromeUa, ...headers},
        responseType: ResponseType.plain,
        sendTimeout: timeout,
        receiveTimeout: timeout,
        followRedirects: followRedirects,
        validateStatus: validateStatus ?? _defaultValidateStatus,
      ),
    );
  }

  Future<String> getText(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final resp = await getRaw(url, headers: headers, timeout: timeout);
    return resp.data ?? '';
  }

  Future<dynamic> getJson(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final text = await getText(url, headers: headers, timeout: timeout);
    if (text.trim().isEmpty) return null;
    return _decodeJsonPayload(text);
  }

  Future<Response<List<int>>> getBytesRaw(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
    bool Function(int?)? validateStatus,
  }) {
    final token = _resolveCancelToken();
    return http.dio.get<List<int>>(
      url,
      cancelToken: token,
      options: Options(
        headers: headers == null
            ? const {'User-Agent': chromeUa}
            : <String, String>{'User-Agent': chromeUa, ...headers},
        responseType: ResponseType.bytes,
        sendTimeout: timeout,
        receiveTimeout: timeout,
        validateStatus: validateStatus ?? _defaultValidateStatus,
      ),
    );
  }

  Future<Uint8List> getBytes(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final resp = await getBytesRaw(url, headers: headers, timeout: timeout);
    final raw = resp.data;
    if (raw == null) return Uint8List(0);
    return raw is Uint8List ? raw : Uint8List.fromList(raw);
  }

  Future<Response<String>> postRaw(
    String url,
    dynamic data, {
    Map<String, String>? headers,
    String contentType = 'application/json',
    Duration timeout = const Duration(seconds: 12),
    bool followRedirects = true,
    bool Function(int?)? validateStatus,
  }) {
    final token = _resolveCancelToken();
    return http.dio.post<String>(
      url,
      data: data,
      cancelToken: token,
      options: Options(
        headers: <String, String>{
          'User-Agent': chromeUa,
          'Content-Type': contentType,
          ...?headers,
        },
        responseType: ResponseType.plain,
        sendTimeout: timeout,
        receiveTimeout: timeout,
        followRedirects: followRedirects,
        validateStatus: validateStatus ?? _defaultValidateStatus,
      ),
    );
  }

  Future<dynamic> postJson(
    String url,
    dynamic body, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final payload = body is String ? body : jsonEncode(body);
    final resp = await postRaw(
      url,
      payload,
      headers: headers,
      contentType: 'application/json',
      timeout: timeout,
    );
    final text = resp.data ?? '';
    if (text.trim().isEmpty) return null;
    return _decodeJsonPayload(text);
  }

  Future<dynamic> postForm(
    String url,
    String encodedForm, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
    bool followRedirects = false,
  }) async {
    final resp = await postRaw(
      url,
      encodedForm,
      headers: headers,
      contentType: 'application/x-www-form-urlencoded',
      timeout: timeout,
      followRedirects: followRedirects,
    );
    final text = resp.data ?? '';
    if (text.trim().isEmpty) return null;
    return _decodeJsonPayload(text);
  }
}

/// Abstract base interface for every built-in Danmaku source.
abstract class BuiltInDanmakuSource {
  String get key;
  String get displayName;
  bool get isAggregator => false;

  /// Searches for animes matching [keyword] and populates their episode lists.
  Future<List<BuiltInAnimeEntry>> searchAnimes(
    String keyword,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async =>
      const [];

  /// Fetches and normalizes all danmaku comments for [episodeUrlOrId].
  Future<List<DanmakuComment>> fetchEpisodeDanmu(
    String episodeUrlOrId,
    BuiltInDanmakuContext ctx,
  ) async =>
      const [];

  /// Optional direct re-fetch by [bangumiId] (used when restoring a remembered
  /// anime across app restarts).
  Future<List<BuiltInEpisodeLink>> fetchEpisodesByBangumiId(
    String bangumiId,
    BuiltInDanmakuContext ctx, {
    int? targetSeason,
  }) async =>
      const [];
}

/// Shared title/season matching, sorting, and comment normalization utilities
/// ported cleanly from `danmu_api/utils/common-util.js` & `danmu-util.js`.
abstract final class DanmakuSourceHelpers {
  static const int _isolateDedupThreshold = 2000;

  static final RegExp _nonTitleRe = RegExp(
    r'''[\s\-_.:：·、,，。!！?？()（）【】\[\]「」『』《》〈〉'"“”‘’/\\|｜+~`@#$%^&*=;；]+''',
  );

  static final RegExp _explicitSeasonRe = RegExp(
    r'(?:第\s*([0-9一二三四五六七八九十百千万]+)\s*[季期部])|(?:S(?:eason)?\s*(\d+))|(?:Part\s*(\d+))',
    caseSensitive: false,
  );

  static final RegExp _specialSeasonRe = RegExp(
    r'(?:特别篇|特別篇|番外篇?|(?<![A-Za-z])(?:OVA|OAD|SP|Specials?))\s*(?:\d{1,2}|[一二三四五六七八九十]{1,3})?$',
    caseSensitive: false,
  );

  static final RegExp _zeroWidthRe = RegExp(r'[\u200B-\u200F\uFEFF]');
  static final RegExp _htmlTagRe = RegExp(r'<[^>]+>');
  static final RegExp _yearParenRe = RegExp(r'\((\d{4})\)');

  static const Map<String, String> _knownSourceTags = {
    'qq': '[qq]',
    'qiyi': '[qiyi]',
    'youku': '[youku]',
    'imgo': '[imgo]',
    'bilibili1': '[bilibili1]',
    'migu': '[migu]',
    'sohu': '[sohu]',
    'leshi': '[leshi]',
    'xigua': '[xigua]',
    'renren': '[renren]',
    '韩小圈': '[韩小圈]',
    '极速版': '[极速版]',
    'bahamut': '[bahamut]',
    'dandan': '[dandan]',
    'animeko': '[animeko]',
    'lanerc': '[lanerc]',
    '5dm': '[5dm]',
    'maiduidui': '[maiduidui]',
    'aiyifan': '[aiyifan]',
    'hongguo': '[hongguo]',
  };

  static String sanitizeKeyword(String raw) {
    if (raw.isEmpty) return raw;
    var hasZw = false;
    for (var i = 0; i < raw.length; i++) {
      final cu = raw.codeUnitAt(i);
      if ((cu >= 0x200B && cu <= 0x200F) || cu == 0xFEFF) {
        hasZw = true;
        break;
      }
    }
    return (hasZw ? raw.replaceAll(_zeroWidthRe, '') : raw).trim();
  }

  static String normalizeTitle(String raw) {
    if (raw.isEmpty) return raw;
    final simplified = TraditionalSimplifiedConverter.toSimplified(raw);
    return simplified.replaceAll(_nonTitleRe, '').toLowerCase();
  }

  static int _cnDigitValue(int cu) {
    return switch (cu) {
      0x96F6 /* 零 */ => 0,
      0x4E00 /* 一 */ || 0x58F9 /* 壹 */ => 1,
      0x4E8C /* 二 */ || 0x8CB3 /* 貳 */ || 0x8D30 /* 贰 */ => 2,
      0x4E09 /* 三 */ || 0x53C3 /* 參 */ || 0x53C1 /* 叁 */ => 3,
      0x56DB /* 四 */ || 0x8086 /* 肆 */ => 4,
      0x4E94 /* 五 */ || 0x4F0D /* 伍 */ => 5,
      0x516D /* 六 */ || 0x9678 /* 陸 */ || 0x9646 /* 陆 */ => 6,
      0x4E03 /* 七 */ || 0x67D2 /* 柒 */ => 7,
      0x516B /* 八 */ || 0x634C /* 捌 */ => 8,
      0x4E5D /* 九 */ || 0x7396 /* 玖 */ => 9,
      _ => -1,
    };
  }

  static int _cnUnitValue(int cu) {
    return switch (cu) {
      0x5341 /* 十 */ || 0x62FE /* 拾 */ => 10,
      0x767E /* 百 */ || 0x4F70 /* 佰 */ => 100,
      0x5343 /* 千 */ => 1000,
      0x4E07 /* 万 */ || 0x842C /* 萬 */ => 10000,
      _ => -1,
    };
  }

  static int convertChineseNumber(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return 0;
    final direct = int.tryParse(trimmed);
    if (direct != null) return direct;

    var result = 0;
    var current = 0;
    var lastUnit = 1;
    for (var i = 0; i < trimmed.length; i++) {
      final cu = trimmed.codeUnitAt(i);
      final d = _cnDigitValue(cu);
      if (d >= 0) {
        current = d;
      } else {
        final u = _cnUnitValue(cu);
        if (u > 0) {
          if (current == 0) current = 1;
          if (u >= lastUnit) {
            result = current * u;
          } else {
            result += current * u;
          }
          lastUnit = u;
          current = 0;
        }
      }
    }
    return result + current;
  }

  static int? extractExplicitSeason(String text) {
    if (text.isEmpty) return null;
    final m = _explicitSeasonRe.firstMatch(text);
    if (m != null) {
      final token = m.group(1) ?? m.group(2) ?? m.group(3);
      if (token != null && token.isNotEmpty) {
        return convertChineseNumber(token);
      }
    }
    if (_specialSeasonRe.hasMatch(text.trim())) return 0;
    return null;
  }

  /// Fuzzy + containment title matcher with season compatibility check.
  static bool titleMatches(
    String? candidateTitle,
    String queryTitle, {
    int? targetSeason,
    double threshold = 0.72,
  }) {
    if (candidateTitle == null || candidateTitle.isEmpty) return false;
    final cleanCand = candidateTitle.contains('<')
        ? candidateTitle.replaceAll(_htmlTagRe, '').trim()
        : candidateTitle.trim();
    if (cleanCand.isEmpty) return false;

    final t = normalizeTitle(cleanCand);
    final q = normalizeTitle(queryTitle);
    if (t.isEmpty || q.isEmpty) return false;

    final effectiveSeason = targetSeason ?? extractExplicitSeason(queryTitle);
    if (effectiveSeason != null) {
      final candSeason = extractExplicitSeason(cleanCand);
      if (candSeason != null && candSeason != effectiveSeason) {
        return false;
      }
    }

    if (t == q || t.contains(q) || q.contains(t)) return true;

    return _similarity(t, q, threshold: threshold) >= threshold;
  }

  static double _similarity(String a, String b, {double threshold = 0.0}) {
    final aLen = a.length;
    final bLen = b.length;
    final maxLen = aLen > bLen ? aLen : bLen;
    if (maxLen == 0) return 1.0;

    // O(1) length-difference upper-bound check skips ~80%+ of non-matches
    // without allocating DP arrays.
    if (threshold > 0.0) {
      final maxAllowedDist = ((1.0 - threshold) * maxLen + 1e-9).floor();
      if ((aLen - bLen).abs() > maxAllowedDist) return 0.0;
    }

    // Use smaller string as DP column vector to minimize memory.
    final String s1;
    final String s2;
    if (aLen >= bLen) {
      s1 = a;
      s2 = b;
    } else {
      s1 = b;
      s2 = a;
    }
    final n = s1.length;
    final m = s2.length;

    final row = Int32List(m + 1);
    for (var j = 0; j <= m; j++) {
      row[j] = j;
    }

    for (var i = 1; i <= n; i++) {
      var prevDiag = row[0];
      row[0] = i;
      final c1 = s1.codeUnitAt(i - 1);
      for (var j = 1; j <= m; j++) {
        final old = row[j];
        final cost = c1 == s2.codeUnitAt(j - 1) ? 0 : 1;
        final ins = row[j - 1] + 1;
        final del = old + 1;
        final sub = prevDiag + cost;
        row[j] = ins < del ? (ins < sub ? ins : sub) : (del < sub ? del : sub);
        prevDiag = old;
      }
    }
    return 1.0 - (row[m] / maxLen);
  }

  static int? extractYearFromTitle(String title) {
    if (!title.contains('(')) return null;
    final m = _yearParenRe.firstMatch(title);
    if (m != null) return int.tryParse(m.group(1) ?? '');
    return null;
  }

  /// Sorts discovered animes by descending release year, breaking ties by
  /// shorter base title first (O(N) key precomputation + O(N log N) sort).
  static List<BuiltInAnimeEntry> sortByYearDescending(
    List<BuiltInAnimeEntry> items,
  ) {
    if (items.length <= 1) return items;
    final keyed = <({int? year, int baseLen, BuiltInAnimeEntry entry})>[];
    for (var i = 0; i < items.length; i++) {
      final entry = items[i];
      final title = entry.anime.animeTitle;
      final startDate = entry.anime.startDate;
      final year = extractYearFromTitle(title) ??
          (startDate.length >= 4 ? int.tryParse(startDate.substring(0, 4)) : null);
      final parenIdx = title.indexOf('(');
      final baseEnd = parenIdx >= 0 ? parenIdx : title.length;
      var trimmedLen = baseEnd;
      while (trimmedLen > 0 && title.codeUnitAt(trimmedLen - 1) <= 0x20) {
        trimmedLen--;
      }
      keyed.add((year: year, baseLen: trimmedLen, entry: entry));
    }

    keyed.sort((a, b) {
      final ya = a.year;
      final yb = b.year;
      if (ya != null && yb != null) {
        if (yb != ya) return yb.compareTo(ya);
        return a.baseLen.compareTo(b.baseLen);
      }
      if (ya != null) return -1;
      if (yb != null) return 1;
      return 0;
    });

    return [for (var i = 0; i < keyed.length; i++) keyed[i].entry];
  }

  static String _sanitizeCommentText(String raw) {
    final decoded =
        raw.contains('&') ? DanmakuCodec.decodeHtmlEntities(raw) : raw;
    final hasCrLf = decoded.contains('\n') || decoded.contains('\r');
    if (!hasCrLf) return decoded.trim();
    return decoded.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
  }

  /// Builds a standard 4-field DanDanPlay `p` string (`time,mode,color,[source]`).
  static DanmakuComment buildComment({
    required double timeSec,
    required String text,
    int mode = 1,
    int colorRgb = 0xFFFFFF,
    String sourceTag = '',
    int cid = 0,
  }) {
    final safeTime = timeSec.isFinite && timeSec >= 0 ? timeSec : 0.0;
    final safeMode = (mode == 4 || mode == 5) ? mode : 1;
    final safeColor = colorRgb & 0x00FFFFFF;
    final cleanText = _sanitizeCommentText(text);
    final tag = sourceTag.isEmpty
        ? '0'
        : (_knownSourceTags[sourceTag] ?? '[$sourceTag]');
    return DanmakuComment(
      p: '${safeTime.toStringAsFixed(2)},$safeMode,$safeColor,$tag',
      m: cleanText,
      cid: cid,
    );
  }

  /// Runs [worker] over [items] with bounded concurrency [maxConcurrent].
  static Future<List<R>> runBatched<T, R>(
    List<T> items,
    Future<R> Function(T item) worker, {
    int maxConcurrent = 16,
    bool Function()? isCancelled,
  }) async {
    if (items.isEmpty) return const [];
    final out = <R>[];
    final step = maxConcurrent.clamp(1, 64);
    for (var i = 0; i < items.length; i += step) {
      if (isCancelled != null && isCancelled()) break;
      final end = math.min(i + step, items.length);
      final futures = <Future<R?>>[
        for (var j = i; j < end; j++)
          () async {
            try {
              return await worker(items[j]);
            } catch (_) {
              return null;
            }
          }(),
      ];
      final batch = await Future.wait(futures);
      for (var k = 0; k < batch.length; k++) {
        final r = batch[k];
        if (r != null) out.add(r);
      }
    }
    return out;
  }

  /// Zero-allocation parser for the leading timestamp field of a `p` attribute
  /// (`"12.50,1,16777215,..."`). Returns `-1.0` if malformed or negative.
  @pragma('vm:prefer-inline')
  static double parseLeadingTimestamp(String p) {
    final len = p.length;
    var i = 0;
    while (i < len && p.codeUnitAt(i) <= 0x20) {
      i++;
    }
    final end = p.indexOf(',', i);
    final limit = end >= 0 ? end : len;
    var stop = limit;
    while (stop > i && p.codeUnitAt(stop - 1) <= 0x20) {
      stop--;
    }
    if (i >= stop) return -1.0;

    if (p.codeUnitAt(i) == 0x2D /* - */) return -1.0;
    if (p.codeUnitAt(i) == 0x2B /* + */) i++;
    if (i >= stop) return -1.0;

    var intPart = 0;
    var hasDigits = false;
    while (i < stop) {
      final cu = p.codeUnitAt(i);
      if (cu >= 0x30 && cu <= 0x39) {
        intPart = intPart * 10 + (cu - 0x30);
        hasDigits = true;
        i++;
      } else {
        break;
      }
    }

    var fracPart = 0.0;
    if (i < stop && p.codeUnitAt(i) == 0x2E /* . */) {
      i++;
      var scale = 0.1;
      while (i < stop) {
        final cu = p.codeUnitAt(i);
        if (cu >= 0x30 && cu <= 0x39) {
          fracPart += (cu - 0x30) * scale;
          scale *= 0.1;
          hasDigits = true;
          i++;
        } else {
          break;
        }
      }
    }

    if (i < stop) {
      // Scientific notation or unusual format fallback
      final v = double.tryParse(p.substring(0, stop).trim());
      return (v != null && v.isFinite && v >= 0.0) ? v : -1.0;
    }
    return hasDigits ? (intPart + fracPart) : -1.0;
  }

  /// Deduplicates comments with identical text within a 10ms window, interns
  /// repeated barrage texts to cut heap footprint, and sorts ascending by time.
  ///
  /// Uses contiguous 10ms-bucket tracking after sorting so NO `'$bucket|$text'`
  /// string concatenations or full-episode `Set<String>` tables are allocated.
  static List<DanmakuComment> dedupAndSort(List<DanmakuComment> raw) {
    final n = raw.length;
    if (n == 0) return const [];

    final internPool = <String, String>{};
    const maxInternPool = 2048;

    final parsed = <({double t, String txt, DanmakuComment c})>[];
    var isSorted = true;
    var prevT = -1.0;

    for (var i = 0; i < n; i++) {
      final c = raw[i];
      final trimmed = c.m.trim();
      if (trimmed.isEmpty) continue;
      final t = parseLeadingTimestamp(c.p);
      if (t < 0.0) continue;

      if (t < prevT) isSorted = false;
      prevT = t;

      final canon = internPool[trimmed];
      final String sharedTxt;
      final DanmakuComment comment;
      if (canon != null) {
        sharedTxt = canon;
        comment = identical(c.m, canon)
            ? c
            : DanmakuComment(p: c.p, m: canon, cid: c.cid);
      } else {
        sharedTxt = trimmed;
        if (internPool.length < maxInternPool) {
          internPool[trimmed] = trimmed;
        }
        comment = identical(c.m, trimmed)
            ? c
            : DanmakuComment(p: c.p, m: trimmed, cid: c.cid);
      }
      parsed.add((t: t, txt: sharedTxt, c: comment));
    }

    if (parsed.isEmpty) return const [];
    if (!isSorted) {
      parsed.sort((a, b) => a.t.compareTo(b.t));
    }

    final out = <DanmakuComment>[];
    var currentBucket = -1;
    String? firstTxt;
    Set<String>? bucketOverflow;

    for (var i = 0; i < parsed.length; i++) {
      final entry = parsed[i];
      final bucketMs = (entry.t * 100.0).round();
      final txt = entry.txt;

      if (bucketMs != currentBucket) {
        currentBucket = bucketMs;
        firstTxt = txt;
        bucketOverflow?.clear();
        out.add(entry.c);
      } else if (txt == firstTxt) {
        continue;
      } else {
        final set = bucketOverflow ??= <String>{};
        if (set.isEmpty && firstTxt != null) {
          set.add(firstTxt);
        }
        if (set.add(txt)) {
          out.add(entry.c);
        }
      }
    }
    return out;
  }

  /// Offloads [dedupAndSort] to a background worker isolate when [raw] exceeds
  /// [_isolateDedupThreshold] comments.
  static Future<List<DanmakuComment>> dedupAndSortAsync(
    List<DanmakuComment> raw,
  ) {
    if (raw.length >= _isolateDedupThreshold) {
      return Isolate.run(() => dedupAndSort(raw));
    }
    return Future<List<DanmakuComment>>.value(dedupAndSort(raw));
  }

  /// Helper to create a [BuiltInEpisodeLink] with a deterministic unique episode ID.
  static BuiltInEpisodeLink makeEpisodeLink({
    required String sourceKey,
    required String animeKey,
    required int index,
    required String title,
    required String url,
    required String platform,
    String sort = '',
  }) {
    final epId =
        DanmakuCodec.stableEpisodeId('$sourceKey|$animeKey|$index|$url');
    return BuiltInEpisodeLink(
      episodeId: epId,
      title: title,
      url: url,
      platform: platform,
      sort: sort,
    );
  }
}
