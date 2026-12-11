import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../cloud/baidu_drive.dart';
import '../cloud/quark_drive.dart';
import '../cloud/uc_drive.dart';
import '../storage/storage_service.dart';
import '../utils/http_client.dart';
import 'pansou_models.dart';

class ShareVideoInput {
  const ShareVideoInput({
    required this.name,
    this.folderPath = '',
    this.size = 0,
  });

  final String name;
  final String folderPath;
  final int size;
}

class ShareCompletenessReport {
  const ShareCompletenessReport({
    required this.contentStatus,
    required this.episodeCount,
    required this.videoFileCount,
    required this.versionCount,
    this.episodeRange,
    this.missingEpisodes = const [],
    this.missingSummary,
    this.truncated = false,
  });

  final PancheckContentStatus contentStatus;
  final int episodeCount;
  final int videoFileCount;
  final int versionCount;
  final String? episodeRange;
  final List<int> missingEpisodes;
  final String? missingSummary;
  final bool truncated;
}

class _ParsedShareVideo {
  const _ParsedShareVideo({
    required this.season,
    required this.episode,
    required this.episodeEnd,
    required this.isOva,
    required this.qualityKey,
  });

  final int? season;
  final int? episode;
  final int? episodeEnd;
  final bool isOva;
  final String qualityKey;
}

/// Video filename parsing & share completeness analyzer ported from
/// `moontv-desktop/src-tauri/src/filename.rs`.
abstract final class ShareCompletenessAnalyzer {
  static const Set<String> videoExtensions = {
    '.mp4', '.mkv', '.avi', '.m3u8', '.flv', '.ts', '.m2ts', '.mov',
    '.wmv', '.webm', '.rmvb', '.rm', '.mpg', '.mpeg', '.3gp', '.f4v',
    '.m4v', '.vob',
  };

  static final RegExp _ongoingRe = RegExp(
    r'(?:更新至|更至|更到|连载中?|連載中?|每周更新|追更)',
    caseSensitive: false,
  );
  static final RegExp _fullCountRe = RegExp(r'全\s*(\d{1,4})\s*[集话話期]');
  static final RegExp _ovaRe = RegExp(
    r'(?:^|[\s.\-_\[【（(/\\]|[\u4e00-\u9fff])(OVA\d*|OAD\d*|SP\d*|NCOP\d*|NCED\d*|PV\d*|CM\d*|OP\d+|ED\d+|TRAILER|SAMPLE|TEASER|PREVIEW|FEATURETTE|BONUS|EXTRAS?|SPECIALS?|MAKING)(?:$|[\s.\-_\]】）)/\\]|[\u4e00-\u9fff])|(预告|花絮|彩蛋|特典|番外|先导|宣传片|片花|幕后|防失联|公众号|二维码|扫码)',
    caseSensitive: false,
  );
  static final RegExp _seasonRe = RegExp(
    r'(?:^|[\s.\-_\[【（(/\\]|[\u4e00-\u9fff])(?:S|Season[\s._\-]*)(\d{1,2})(?:$|[\s.\-_\]】）)/\\]|[\u4e00-\u9fff])|第\s*(\d{1,2}|[一二三四五六七八九十两兩]{1,3})\s*季',
    caseSensitive: false,
  );
  static final RegExp _quality4kRe =
      RegExp(r'(?:^|[^A-Z0-9])4K(?:$|[^A-Z0-9])');
  static final RegExp _quality2kRe =
      RegExp(r'(?:^|[^A-Z0-9])2K(?:$|[^A-Z0-9])');
  static final RegExp _dvBracketQualityRe = RegExp(r'[\s.\[\(（【]DV[\s.\]\)）】]');
  static final RegExp _hdrQualityRe =
      RegExp(r'(?:^|[^A-Z0-9])HDR(?:10)?(?:$|[^A-Z0-9])');
  static final RegExp _sdrQualityRe = RegExp(r'(?:^|[^A-Z0-9])SDR(?:$|[^A-Z0-9])');
  static final RegExp _sxxExxRangeRe = RegExp(
    r'S(\d{1,2})\s*[.\-_ ]?\s*E(?:P)?(\d{1,4})(?:\s*[-~]\s*(?:E(?:P)?)?(\d{1,4})|E(?:P)?(\d{1,4}))?',
    caseSensitive: false,
  );
  static final RegExp _cnEpRangeRe =
      RegExp(r'第\s*(\d{1,4})(?:\s*[-~至到]\s*第?\s*(\d{1,4}))?\s*[集话話期回]');
  static final RegExp _epWordRangeRe = RegExp(
    r'(?:^|[\s.\-_\[【（(])Episode[\s._\-]*(\d{1,4})(?:\s*[-~]\s*(\d{1,4}))?(?:$|[\s.\-_\]】）)vV])',
    caseSensitive: false,
  );
  static final RegExp _epPrefixRangeRe = RegExp(
    r'(?:^|[\s.\-_\[【（(]|[\u4e00-\u9fff])(?:EP?|#)(\d{1,4})(?:\s*[-~]\s*(?:EP?)?(\d{1,4}))?(?:$|[\s.\-_\]】）)vV]|[\u4e00-\u9fff])',
    caseSensitive: false,
  );
  static final RegExp _dashEpRe =
      RegExp(r'\s-\s(\d{1,4})(?:v\d)?(?:\s|\[|\(|$)');
  static final RegExp _bracketEpRe =
      RegExp(r'[\[\(【（]\s*(\d{1,4})(?:v\d)?\s*[\]\)】）]');
  static final RegExp _pureEpRe = RegExp(r'^\s*(\d{1,3})\s*$');

  static bool isVideoFile(String name) {
    final lower = name.trim().toLowerCase();
    for (final ext in videoExtensions) {
      if (lower.endsWith(ext)) return true;
    }
    return false;
  }

  static String stripExtension(String name) {
    final trimmed = name.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot > 0) {
      final ext = trimmed.substring(dot).toLowerCase();
      if (videoExtensions.contains(ext)) {
        return trimmed.substring(0, dot);
      }
    }
    return trimmed;
  }

  /// Extracts explicit complete-series episode count (`全24集`), returning null
  /// if ongoing upload markers (`更新至`, `连载`) are present.
  static int? extractExpectedEpisodesFromNote(String note) {
    final trimmed = note.trim();
    if (trimmed.isEmpty || _ongoingRe.hasMatch(trimmed)) return null;
    final m = _fullCountRe.firstMatch(trimmed);
    if (m == null) return null;
    final n = int.tryParse(m.group(1) ?? '');
    if (n != null && n >= 2 && n <= 2000) return n;
    return null;
  }

  static int? _parseCnSmallNumber(String raw) {
    final s = raw.trim();
    final direct = int.tryParse(s);
    if (direct != null) return (direct >= 1 && direct <= 50) ? direct : null;
    const map = {
      '一': 1, '二': 2, '两': 2, '兩': 2, '三': 3,
      '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9,
    };
    if (s == '十') return 10;
    if (s.length == 1) return map[s];
    if (s.length == 2 && s[0] == '十' && map[s[1]] != null) {
      return 10 + map[s[1]]!;
    }
    if (s.length == 2 && s[1] == '十' && map[s[0]] != null) {
      return map[s[0]]! * 10;
    }
    if (s.length == 3 && s[1] == '十' && map[s[0]] != null && map[s[2]] != null) {
      final n = map[s[0]]! * 10 + map[s[2]]!;
      return (n >= 1 && n <= 50) ? n : null;
    }
    return null;
  }

  static int? _extractSeason(String text) {
    final m = _seasonRe.firstMatch(text);
    if (m == null) return null;
    if (m.group(1) != null) {
      final n = int.tryParse(m.group(1)!);
      return (n != null && n >= 1 && n <= 50) ? n : null;
    }
    if (m.group(2) != null) {
      return _parseCnSmallNumber(m.group(2)!);
    }
    return null;
  }

  static bool _isPlausibleEpisode(int n) {
    if (n <= 0 || n >= 5000) return false;
    const excluded = {264, 265, 480, 576, 720, 1080, 1440, 2160, 4320};
    if (excluded.contains(n)) return false;
    if (n >= 1900 && n <= 2099) return false;
    return true;
  }

  static int? _validEnd(int start, String? rawEnd) {
    if (rawEnd == null) return null;
    final end = int.tryParse(rawEnd);
    if (end != null && end > start && end - start <= 10 && end < 5000) {
      return end;
    }
    return null;
  }

  static String _coarseQualityKey(String name, String folderPath) {
    final upper = '$folderPath $name'.toUpperCase();
    final parts = <String>[];
    if (upper.contains('REMUX') || upper.contains('原盘') || upper.contains('BDMV')) {
      parts.add('Remux');
    } else if (upper.contains('2160P') || _quality4kRe.hasMatch(upper)) {
      parts.add('4K');
    } else if (upper.contains('1440P') || _quality2kRe.hasMatch(upper)) {
      parts.add('2K');
    } else if (upper.contains('1080P') || upper.contains('1080I')) {
      parts.add('1080P');
    } else if (upper.contains('720P')) {
      parts.add('720P');
    }

    if (upper.contains('DOVI') ||
        upper.contains('DOLBY VISION') ||
        upper.contains('杜比视界') ||
        _dvBracketQualityRe.hasMatch(upper)) {
      parts.add('DV');
    }
    if (upper.contains('HDR10+')) {
      parts.add('HDR10+');
    } else if (_hdrQualityRe.hasMatch(upper)) {
      parts.add('HDR');
    } else if (_sdrQualityRe.hasMatch(upper)) {
      parts.add('SDR');
    }
    if (upper.contains('60FPS') || upper.contains('60帧') || upper.contains('高帧率')) {
      parts.add('60FPS');
    }
    if (parts.isEmpty) {
      final f = folderPath.trim();
      return f.isNotEmpty ? f : 'default';
    }
    return parts.join('+');
  }

  static _ParsedShareVideo _parseVideo(ShareVideoInput input) {
    final stem = stripExtension(input.name);
    final isOva = _ovaRe.hasMatch(stem) || _ovaRe.hasMatch(input.folderPath);
    int? season;
    int? episode;
    int? episodeEnd;

    final sxxexx = _sxxExxRangeRe.firstMatch(stem);
    if (sxxexx != null) {
      season = int.tryParse(sxxexx.group(1) ?? '');
      final ep = int.tryParse(sxxexx.group(2) ?? '');
      if (ep != null && ep < 5000) {
        episode = ep;
        episodeEnd = _validEnd(ep, sxxexx.group(3) ?? sxxexx.group(4));
      }
    }

    if (episode == null) {
      final cn = _cnEpRangeRe.firstMatch(stem);
      if (cn != null) {
        final ep = int.tryParse(cn.group(1) ?? '');
        if (ep != null && ep < 5000) {
          episode = ep;
          episodeEnd = _validEnd(ep, cn.group(2));
        }
      }
    }

    if (episode == null) {
      final epWord = _epWordRangeRe.firstMatch(stem);
      if (epWord != null) {
        final ep = int.tryParse(epWord.group(1) ?? '');
        if (ep != null && ep < 5000) {
          episode = ep;
          episodeEnd = _validEnd(ep, epWord.group(2));
        }
      }
    }

    if (episode == null) {
      final epPrefix = _epPrefixRangeRe.firstMatch(stem);
      if (epPrefix != null) {
        final ep = int.tryParse(epPrefix.group(1) ?? '');
        if (ep != null && ep < 5000) {
          episode = ep;
          episodeEnd = _validEnd(ep, epPrefix.group(2));
        }
      }
    }

    if (episode == null) {
      final dash = _dashEpRe.firstMatch(stem);
      final n = dash != null ? int.tryParse(dash.group(1) ?? '') : null;
      if (n != null && _isPlausibleEpisode(n)) {
        episode = n;
      }
    }

    if (episode == null) {
      for (final m in _bracketEpRe.allMatches(stem)) {
        final n = int.tryParse(m.group(1) ?? '');
        if (n != null && _isPlausibleEpisode(n)) {
          episode = n;
          break;
        }
      }
    }

    if (episode == null) {
      final pure = _pureEpRe.firstMatch(stem);
      final n = pure != null ? int.tryParse(pure.group(1) ?? '') : null;
      if (n != null && _isPlausibleEpisode(n)) {
        episode = n;
      }
    }

    season ??= _extractSeason(stem) ?? _extractSeason(input.folderPath);

    return _ParsedShareVideo(
      season: season,
      episode: episode,
      episodeEnd: episodeEnd,
      isOva: isOva,
      qualityKey: _coarseQualityKey(input.name, input.folderPath),
    );
  }

  static String _formatNumberRanges(List<int> nums, {int maxSegments = 4}) {
    if (nums.isEmpty) return '';
    final ranges = <(int, int)>[];
    var start = nums.first;
    var end = nums.first;
    for (var i = 1; i < nums.length; i++) {
      final n = nums[i];
      if (n == end + 1) {
        end = n;
      } else if (n > end) {
        ranges.add((start, end));
        start = n;
        end = n;
      }
    }
    ranges.add((start, end));

    final shown = ranges
        .take(maxSegments)
        .map((r) => r.$1 == r.$2 ? '${r.$1}' : '${r.$1}-${r.$2}')
        .toList();
    if (ranges.length > maxSegments) {
      return '${shown.join('、')} 等共${nums.length}集';
    }
    return shown.join('、');
  }

  static ShareCompletenessReport analyze(
    List<ShareVideoInput> videos, {
    int? expectedEpisodes,
    bool truncated = false,
  }) {
    if (videos.isEmpty) {
      return ShareCompletenessReport(
        contentStatus: PancheckContentStatus.empty,
        episodeCount: 0,
        videoFileCount: 0,
        versionCount: 0,
        missingSummary: '无视频文件',
        truncated: truncated,
      );
    }

    // Filter tiny unnumbered decoy/ad clips (< 2 MB) when substantial videos (>= 20 MB) exist
    final hasSubstantial = videos.any((v) => v.size >= 20 * 1024 * 1024);
    var filtered = videos;
    if (hasSubstantial) {
      final kept = videos.where((v) {
        if (v.size > 0 && v.size < 2 * 1024 * 1024) {
          return _parseVideo(v).episode != null;
        }
        return true;
      }).toList();
      if (kept.isNotEmpty) filtered = kept;
    }

    final parsed = [for (final v in filtered) _parseVideo(v)];
    final regularIndices = [
      for (var i = 0; i < parsed.length; i++)
        if (!parsed[i].isOva) i,
    ];

    if (regularIndices.isEmpty) {
      return ShareCompletenessReport(
        contentStatus: PancheckContentStatus.incomplete,
        episodeCount: 0,
        videoFileCount: filtered.length,
        versionCount: 1,
        missingSummary: '仅含预告/花絮/特典',
        truncated: truncated,
      );
    }

    // Collect regular positive episodes per season & quality version lines
    final seasonEps = SplayTreeMap<int, SplayTreeSet<int>>();
    final versionBuckets = <String, Set<(int, int)>>{};
    var unnumberedRegular = 0;

    for (final idx in regularIndices) {
      final p = parsed[idx];
      if (p.episode != null) {
        final s = p.season ?? 1;
        final ep = p.episode!;
        final bucket = versionBuckets.putIfAbsent(p.qualityKey, () => {});
        if (ep > 0) {
          final eps = seasonEps.putIfAbsent(s, () => SplayTreeSet<int>());
          final end = (p.episodeEnd ?? ep).clamp(ep, ep + 10);
          for (var e = ep; e <= end; e++) {
            eps.add(e);
            bucket.add((s, e));
          }
        } else {
          bucket.add((s, 0));
        }
      } else {
        unnumberedRegular++;
      }
    }

    // Single movie or unnumbered movie copies (e.g. 1 movie x 4 qualities)
    if (seasonEps.isEmpty) {
      final distinctQualities = <String>{
        for (final idx in regularIndices) parsed[idx].qualityKey,
      };
      final versionCount = distinctQualities.length > 1
          ? distinctQualities.length
          : (unnumberedRegular > 1 ? 1 : 1);
      final epCount = distinctQualities.length > 1 ? 1 : unnumberedRegular;
      return ShareCompletenessReport(
        contentStatus: PancheckContentStatus.complete,
        episodeCount: epCount,
        videoFileCount: filtered.length,
        versionCount: versionCount,
        truncated: truncated,
      );
    }

    final totalCovered =
        seasonEps.values.fold<int>(0, (sum, set) => sum + set.length);
    final versionCount = math.max(1, versionBuckets.length);

    // Format episode range string
    String? episodeRange;
    if (seasonEps.length == 1) {
      final eps = seasonEps.values.first.toList();
      episodeRange = eps.length == 1
          ? '仅第${eps.first}集'
          : '${_formatNumberRanges(eps)}集';
    } else {
      final segs = <String>[];
      seasonEps.forEach((s, set) {
        final eps = set.toList();
        final sTag = 'S${s.toString().padLeft(2, '0')}';
        segs.add('$sTag: ${_formatNumberRanges(eps, maxSegments: 2)}集');
      });
      episodeRange = segs.join(' · ');
    }

    if (truncated) {
      return ShareCompletenessReport(
        contentStatus: PancheckContentStatus.complete,
        episodeCount: totalCovered,
        videoFileCount: filtered.length,
        versionCount: versionCount,
        episodeRange: episodeRange,
        truncated: true,
      );
    }

    // Completeness checks
    final missing = <int>[];
    String? missingSummary;

    if (seasonEps.length == 1) {
      final eps = seasonEps.values.first.toList();
      final minEp = eps.first;
      final maxEp = eps.last;
      if (minEp > 1) {
        if (minEp > 20) {
          missingSummary = '从第$minEp集起';
        } else {
          for (var e = 1; e < minEp && missing.length < 50; e++) {
            missing.add(e);
          }
        }
      }
      for (var i = 1; i < eps.length; i++) {
        if (eps[i] > eps[i - 1] + 1) {
          for (var e = eps[i - 1] + 1; e < eps[i] && missing.length < 50; e++) {
            missing.add(e);
          }
        }
      }
      if (expectedEpisodes != null && maxEp < expectedEpisodes) {
        for (var e = maxEp + 1;
            e <= expectedEpisodes && missing.length < 50;
            e++) {
          missing.add(e);
        }
      }
    } else {
      for (final set in seasonEps.values) {
        final eps = set.toList();
        if (eps.isEmpty) continue;
        if (eps.first > 1 && eps.first <= 20) {
          for (var e = 1; e < eps.first && missing.length < 50; e++) {
            missing.add(e);
          }
        }
        for (var i = 1; i < eps.length; i++) {
          if (eps[i] > eps[i - 1] + 1) {
            for (var e = eps[i - 1] + 1;
                e < eps[i] && missing.length < 50;
                e++) {
              missing.add(e);
            }
          }
        }
      }
      if (expectedEpisodes != null && totalCovered < expectedEpisodes) {
        missingSummary ??= '仅含 $totalCovered / $expectedEpisodes 集';
      }
    }

    if (missingSummary == null && missing.isNotEmpty) {
      missingSummary = '缺第${_formatNumberRanges(missing)}集';
    }

    // Cross-version fragmentation check
    if (missingSummary == null && versionCount > 1 && totalCovered > 1) {
      final hasFullSingleVersion = versionBuckets.values.any(
        (set) => set.where((e) => e.$2 > 0).length >= totalCovered,
      );
      if (!hasFullSingleVersion) {
        missingSummary = '各画质版本均有缺集';
      }
    }

    return ShareCompletenessReport(
      contentStatus: missingSummary != null
          ? PancheckContentStatus.incomplete
          : PancheckContentStatus.complete,
      episodeCount: totalCovered,
      videoFileCount: filtered.length,
      versionCount: versionCount,
      episodeRange: episodeRange,
      missingEpisodes: missing,
      missingSummary: missingSummary,
      truncated: false,
    );
  }
}

class PancheckCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Built-in native PanCheck liveness & episode completeness checker ported from
/// `moontv-desktop/src-tauri/src/pancheck.rs`.
class PancheckService {
  PancheckService({
    required this.storage,
    HttpClient? httpClient,
  }) : _http = httpClient ?? HttpClient();

  static const int _cacheTtlSec = 900; // 15 minutes
  static const int _maxCacheEntries = 2000;
  static const int _maxDirs = 24;
  static const int _maxDepth = 6;
  static const int _maxPagesPerDir = 5;
  static const Duration _listingBudget = Duration(seconds: 15);
  static const int _batchConcurrency = 5;

  static final RegExp _ucInvalidHtmlRe =
      RegExp(r'失效|不存在|违规|删除|已过期|被取消');
  static final RegExp _slashShareKeyRe = RegExp(r'/s/([A-Za-z0-9_-]+)');
  static final RegExp _tianyiShareCodeRe =
      RegExp(r'(?:code=|/t/)([A-Za-z0-9_-]+)');

  final StorageService storage;
  final HttpClient _http;
  final LinkedHashMap<String, PancheckLinkResult> _cache = LinkedHashMap();
  final Map<String, Future<PancheckLinkResult>> _inFlightChecks = {};

  void clearCache() {
    _cache.clear();
  }

  /// Builds a deduplicated, round-robin interleaved batch of PanCheck inputs
  /// across ordered cloud buckets (`maxPerCloud = 100`, `maxTotal = 300`).
  static List<PancheckLinkInput> buildBatchInputs(
    Map<String, List<PansouLink>> byCloud, {
    required List<String> orderedCloudKeys,
    int maxPerCloud = 100,
    int maxTotal = 300,
  }) {
    final queues = <Queue<PancheckLinkInput>>[];
    final globalSeen = <String>{};

    for (final cloud in orderedCloudKeys) {
      if (!PansouCloudCatalog.isCheckableCloud(cloud)) continue;
      final links = byCloud[cloud];
      if (links == null || links.isEmpty) continue;
      final q = Queue<PancheckLinkInput>();
      final cloudSeen = <String>{};
      for (final link in links) {
        if (q.length >= maxPerCloud) break;
        final url = link.url.trim();
        if (url.isEmpty || !cloudSeen.add(url)) continue;
        q.add(
          PancheckLinkInput(
            url: url,
            password: link.password.trim(),
            cloudType: PansouCloudCatalog.checkKindFor(cloud, url: url),
            note: link.note,
          ),
        );
      }
      if (q.isNotEmpty) queues.add(q);
    }

    final result = <PancheckLinkInput>[];
    var progressing = true;
    while (progressing && result.length < maxTotal) {
      progressing = false;
      for (final q in queues) {
        if (q.isEmpty || result.length >= maxTotal) continue;
        final item = q.removeFirst();
        progressing = true;
        if (globalSeen.add(item.url)) {
          result.add(item);
        }
      }
    }
    return result;
  }

  /// Checks a batch of links concurrently (`concurrency = 5`), emitting live
  /// [PancheckBatchProgress] snapshots after each link finishes.
  Stream<PancheckBatchProgress> checkBatch(
    List<PancheckLinkInput> inputs, {
    bool force = false,
    PancheckCancellationToken? cancelToken,
  }) {
    final controller = StreamController<PancheckBatchProgress>();
    final token = cancelToken ?? PancheckCancellationToken();
    controller.onCancel = () => token.cancel();

    () async {
      final total = inputs.length;
      final results = <String, PancheckLinkResult>{};
      var completed = 0;
      var validCount = 0;
      var invalidCount = 0;
      var incompleteCount = 0;

      void emit({required bool done}) {
        if (controller.isClosed) return;
        controller.add(
          PancheckBatchProgress(
            total: total,
            completed: completed,
            validCount: validCount,
            invalidCount: invalidCount,
            incompleteCount: incompleteCount,
            resultsByUrl: Map<String, PancheckLinkResult>.unmodifiable(results),
            done: done,
            cancelled: token.isCancelled,
          ),
        );
      }

      if (total == 0) {
        emit(done: true);
        await controller.close();
        return;
      }

      emit(done: false);

      var nextIdx = 0;
      final workers = math.min(_batchConcurrency, total);

      Future<void> worker() async {
        while (!token.isCancelled) {
          if (nextIdx >= total) return;
          final input = inputs[nextIdx++];
          final res = await checkOne(
            input,
            force: force,
            cancelToken: token,
          );
          if (token.isCancelled) return;
          results[input.url.trim()] = res;
          completed++;
          if (res.isHealthy) {
            validCount++;
          } else if (res.contentStatus == PancheckContentStatus.incomplete) {
            incompleteCount++;
          } else {
            invalidCount++;
          }
          emit(done: false);
        }
      }

      await Future.wait(List.generate(workers, (_) => worker()));
      emit(done: true);
      if (!controller.isClosed) {
        await controller.close();
      }
    }();

    return controller.stream;
  }

  /// Checks a single share link (with 15-min cache unless [force] is true).
  Future<PancheckLinkResult> checkOne(
    PancheckLinkInput input, {
    bool force = false,
    PancheckCancellationToken? cancelToken,
  }) async {
    final cleanUrl = input.url.trim();
    final cleanPwd = input.password.trim();
    final kind = input.cloudType.trim().isNotEmpty
        ? PansouCloudCatalog.checkKindFor(input.cloudType, url: cleanUrl)
        : PansouCloudCatalog.detectCheckKindFromUrl(cleanUrl);
    final effExpected = (input.expectedEpisodes != null &&
            input.expectedEpisodes! >= 2)
        ? input.expectedEpisodes
        : ShareCompletenessAnalyzer.extractExpectedEpisodesFromNote(input.note);

    final cacheKey = '$kind|$cleanUrl|$cleanPwd|${effExpected ?? ''}';
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    if (!force) {
      final cached = _cache.remove(cacheKey);
      if (cached != null && nowSec - cached.checkedAt < _cacheTtlSec) {
        _cache[cacheKey] = cached;
        return PancheckLinkResult(
          url: cached.url,
          cloudType: cached.cloudType,
          valid: cached.valid,
          reason: cached.reason,
          rateLimited: cached.rateLimited,
          fromCache: true,
          checkedAt: cached.checkedAt,
          contentStatus: cached.contentStatus,
          episodeCount: cached.episodeCount,
          videoFileCount: cached.videoFileCount,
          versionCount: cached.versionCount,
          episodeRange: cached.episodeRange,
          missingEpisodes: cached.missingEpisodes,
          missingSummary: cached.missingSummary,
          truncated: cached.truncated,
        );
      }
      final inflight = _inFlightChecks[cacheKey];
      if (inflight != null) {
        return inflight;
      }
    }

    final future = () async {
      PancheckLinkResult res;
      try {
        res = await switch (kind) {
          'quark' => _checkQuark(cleanUrl, cleanPwd, effExpected, cancelToken),
          'uc' => _checkUc(cleanUrl, cleanPwd, effExpected, cancelToken),
          'baidu' => _checkBaidu(cleanUrl, cleanPwd, effExpected, cancelToken),
          'aliyun' => _checkAliyun(cleanUrl, cleanPwd, effExpected, cancelToken),
          'tianyi' => _checkTianyi(cleanUrl, cleanPwd, effExpected, cancelToken),
          'pan115' => _check115(cleanUrl, cleanPwd, effExpected, cancelToken),
          'pan123' => _check123(cleanUrl, cleanPwd, effExpected, cancelToken),
          _ => _checkHttpFallback(cleanUrl, kind),
        };
      } catch (_) {
        res = PancheckLinkResult(
          url: cleanUrl,
          cloudType: kind,
          valid: false,
          reason: '检测请求失败',
          checkedAt: nowSec,
        );
      }

      if (!res.rateLimited) {
        _cache.remove(cacheKey);
        _cache[cacheKey] = res;
        while (_cache.length > _maxCacheEntries) {
          _cache.remove(_cache.keys.first);
        }
      }
      return res;
    }();

    if (!force) {
      _inFlightChecks[cacheKey] = future;
    }
    try {
      return await future;
    } finally {
      if (identical(_inFlightChecks[cacheKey], future)) {
        _inFlightChecks.remove(cacheKey);
      }
    }
  }

  PancheckLinkResult _buildFromVideos({
    required String url,
    required String cloudType,
    required List<ShareVideoInput> videos,
    required int? expectedEpisodes,
    required bool truncated,
  }) {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final report = ShareCompletenessAnalyzer.analyze(
      videos,
      expectedEpisodes: expectedEpisodes,
      truncated: truncated,
    );
    final isEmpty = report.contentStatus == PancheckContentStatus.empty;
    return PancheckLinkResult(
      url: url,
      cloudType: cloudType,
      valid: !isEmpty,
      reason: isEmpty ? '无视频文件' : '',
      checkedAt: nowSec,
      contentStatus: report.contentStatus,
      episodeCount: report.episodeCount,
      videoFileCount: report.videoFileCount,
      versionCount: report.versionCount,
      episodeRange: report.episodeRange,
      missingEpisodes: report.missingEpisodes,
      missingSummary: report.missingSummary,
      truncated: report.truncated,
    );
  }

  // ---------------------------------------------------------------------------
  // 1. Quark Checker
  // ---------------------------------------------------------------------------

  Future<PancheckLinkResult> _checkQuark(
    String url,
    String pwd,
    int? expected,
    PancheckCancellationToken? cancel,
  ) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final parsed = QuarkDriveEngine.parseShareUrl(url);
    if (parsed == null) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'quark',
        valid: false,
        reason: '链接格式无效',
        checkedAt: nowSec,
      );
    }
    final passcode = pwd.isNotEmpty ? pwd : parsed.passcode;
    final cookie = storage.isInitialized ? storage.quarkCookie.trim() : '';
    final headers = <String, String>{
      'Referer': 'https://pan.quark.cn/',
      'Origin': 'https://pan.quark.cn',
      if (cookie.isNotEmpty) 'Cookie': cookie,
    };

    final tokenResp = await _http.postResponse(
      'https://drive-pc.quark.cn/1/clouddrive/share/sharepage/token?pr=ucpro&fr=pc',
      data: {'pwd_id': parsed.pwdId, 'passcode': passcode},
      headers: headers,
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
    );
    if ((tokenResp.statusCode ?? 0) == 429) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'quark',
        valid: false,
        rateLimited: true,
        reason: '触发限流',
        checkedAt: nowSec,
      );
    }
    final tokenJson = _tryDecodeMap(tokenResp.data);
    final code = _toInt(tokenJson['code']);
    if (code == 41008) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'quark',
        valid: true,
        reason: '需要提取码',
        checkedAt: nowSec,
        contentStatus: PancheckContentStatus.unchecked,
      );
    }
    if (code != 0 || tokenJson['data'] is! Map) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'quark',
        valid: false,
        reason: (tokenJson['message'] ?? '分享已失效').toString(),
        checkedAt: nowSec,
      );
    }
    final stoken = ((tokenJson['data'] as Map)['stoken'] ?? '').toString();
    if (stoken.isEmpty) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'quark',
        valid: false,
        reason: '分享已失效',
        checkedAt: nowSec,
      );
    }

    final deadline = DateTime.now().add(_listingBudget);
    final videos = <ShareVideoInput>[];
    final queue = Queue<({String fid, String path, int depth})>()
      ..add((fid: '0', path: '', depth: 0));
    var visitedDirs = 0;
    var truncated = false;

    while (queue.isNotEmpty) {
      if ((cancel?.isCancelled ?? false) || DateTime.now().isAfter(deadline)) {
        truncated = true;
        break;
      }
      if (visitedDirs >= _maxDirs) {
        truncated = true;
        break;
      }
      final dir = queue.removeFirst();
      visitedDirs++;

      for (var page = 1; page <= _maxPagesPerDir; page++) {
        if ((cancel?.isCancelled ?? false) || DateTime.now().isAfter(deadline)) {
          truncated = true;
          break;
        }
        final resp = await _http.getResponse(
          'https://drive-h.quark.cn/1/clouddrive/share/sharepage/detail',
          queryParameters: {
            'pr': 'ucpro',
            'fr': 'pc',
            'pwd_id': parsed.pwdId,
            'stoken': stoken,
            'pdir_fid': dir.fid,
            'force': '0',
            '_page': '$page',
            '_size': '200',
            '_fetch_banner': '0',
            '_fetch_share': '0',
            '_fetch_total': '1',
            '_sort': 'file_type:asc,file_name:asc',
          },
          headers: headers,
          receiveTimeout: const Duration(seconds: 10),
          validateStatus: (_) => true,
        );
        if ((resp.statusCode ?? 0) == 429) {
          return PancheckLinkResult(
            url: url,
            cloudType: 'quark',
            valid: false,
            rateLimited: true,
            reason: '触发限流',
            checkedAt: nowSec,
          );
        }
        final map = _tryDecodeMap(resp.data);
        final c = _toInt(map['code']);
        if (c == 41004 || c == 41006 || c == 41010 || c == 41011) {
          return PancheckLinkResult(
            url: url,
            cloudType: 'quark',
            valid: false,
            reason: '分享已失效',
            checkedAt: nowSec,
          );
        }
        final data = map['data'];
        if (c != 0 || data is! Map) break;
        final list = data['list'];
        if (list is! List || list.isEmpty) break;

        for (final item in list) {
          if (item is! Map) continue;
          final isDir = item['dir'] == true || _toInt(item['file_type']) == 0;
          final name = (item['file_name'] ?? '').toString().trim();
          final fid = (item['fid'] ?? '').toString();
          if (isDir) {
            if (dir.depth + 1 < _maxDepth && fid.isNotEmpty) {
              final nextPath = dir.path.isEmpty ? name : '${dir.path}/$name';
              queue.add((fid: fid, path: nextPath, depth: dir.depth + 1));
            } else {
              truncated = true;
            }
          } else if (ShareCompletenessAnalyzer.isVideoFile(name)) {
            videos.add(
              ShareVideoInput(
                name: name,
                folderPath: dir.path,
                size: _toInt(item['size']),
              ),
            );
          }
        }
        if (list.length < 200) break;
        if (page == _maxPagesPerDir) truncated = true;
      }
    }

    return _buildFromVideos(
      url: url,
      cloudType: 'quark',
      videos: videos,
      expectedEpisodes: expected,
      truncated: truncated,
    );
  }

  // ---------------------------------------------------------------------------
  // 2. UC Checker (API + HTML scrape fallback)
  // ---------------------------------------------------------------------------

  Future<PancheckLinkResult> _checkUc(
    String url,
    String pwd,
    int? expected,
    PancheckCancellationToken? cancel,
  ) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final parsed = UcDriveEngine.parseShareUrl(url);
    if (parsed == null) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'uc',
        valid: false,
        reason: '链接格式无效',
        checkedAt: nowSec,
      );
    }
    final passcode = pwd.isNotEmpty ? pwd : parsed.passcode;
    final cookie = storage.isInitialized ? storage.ucCookie.trim() : '';
    final headers = <String, String>{
      'Referer': 'https://drive.uc.cn/',
      'Origin': 'https://drive.uc.cn',
      if (cookie.isNotEmpty) 'Cookie': cookie,
    };

    try {
      final tokenResp = await _http.postResponse(
        'https://pc-api.uc.cn/1/clouddrive/share/sharepage/token?pr=UCBrowser&fr=pc&sys=darwin&ve=1.8.6',
        data: {'pwd_id': parsed.pwdId, 'passcode': passcode},
        headers: headers,
        receiveTimeout: const Duration(seconds: 10),
        validateStatus: (_) => true,
      );
      if ((tokenResp.statusCode ?? 0) == 429) {
        return PancheckLinkResult(
          url: url,
          cloudType: 'uc',
          valid: false,
          rateLimited: true,
          reason: '触发限流',
          checkedAt: nowSec,
        );
      }
      final map = _tryDecodeMap(tokenResp.data);
      final code = _toInt(map['code']);
      if (code == 41008) {
        return PancheckLinkResult(
          url: url,
          cloudType: 'uc',
          valid: true,
          reason: '需要提取码',
          checkedAt: nowSec,
          contentStatus: PancheckContentStatus.unchecked,
        );
      }
      if (const {41002, 41004, 41006, 41010, 41011}.contains(code)) {
        return PancheckLinkResult(
          url: url,
          cloudType: 'uc',
          valid: false,
          reason: '分享已失效',
          checkedAt: nowSec,
        );
      }
      if (code == 0 && map['data'] is Map) {
        final stoken = ((map['data'] as Map)['stoken'] ?? '').toString();
        if (stoken.isNotEmpty) {
          final deadline = DateTime.now().add(_listingBudget);
          final videos = <ShareVideoInput>[];
          final queue = Queue<({String fid, String path, int depth})>()
            ..add((fid: '0', path: '', depth: 0));
          var visitedDirs = 0;
          var truncated = false;

          while (queue.isNotEmpty) {
            if ((cancel?.isCancelled ?? false) || DateTime.now().isAfter(deadline)) {
              truncated = true;
              break;
            }
            if (visitedDirs >= _maxDirs) {
              truncated = true;
              break;
            }
            final dir = queue.removeFirst();
            visitedDirs++;

            for (var page = 1; page <= _maxPagesPerDir; page++) {
              final resp = await _http.getResponse(
                'https://pc-api.uc.cn/1/clouddrive/share/sharepage/detail',
                queryParameters: {
                  'pr': 'UCBrowser',
                  'fr': 'pc',
                  'pwd_id': parsed.pwdId,
                  'stoken': stoken,
                  'pdir_fid': dir.fid,
                  '_page': '$page',
                  '_size': '100',
                  '_fetch_total': '1',
                },
                headers: headers,
                receiveTimeout: const Duration(seconds: 10),
                validateStatus: (_) => true,
              );
              final dMap = _tryDecodeMap(resp.data);
              if (_toInt(dMap['code']) != 0 || dMap['data'] is! Map) break;
              final list = (dMap['data'] as Map)['list'];
              if (list is! List || list.isEmpty) break;
              for (final item in list) {
                if (item is! Map) continue;
                final isDir = item['dir'] == true || _toInt(item['file_type']) == 0;
                final name = (item['file_name'] ?? '').toString().trim();
                final fid = (item['fid'] ?? '').toString();
                if (isDir) {
                  if (dir.depth + 1 < _maxDepth && fid.isNotEmpty) {
                    queue.add((
                      fid: fid,
                      path: dir.path.isEmpty ? name : '${dir.path}/$name',
                      depth: dir.depth + 1,
                    ));
                  } else {
                    truncated = true;
                  }
                } else if (ShareCompletenessAnalyzer.isVideoFile(name)) {
                  videos.add(
                    ShareVideoInput(
                      name: name,
                      folderPath: dir.path,
                      size: _toInt(item['size']),
                    ),
                  );
                }
              }
              if (list.length < 100) break;
              if (page == _maxPagesPerDir) truncated = true;
            }
          }

          return _buildFromVideos(
            url: url,
            cloudType: 'uc',
            videos: videos,
            expectedEpisodes: expected,
            truncated: truncated,
          );
        }
      }
    } catch (_) {
      // Fallback to HTML scrape below.
    }

    // Fallback: HTML scrape
    final htmlResp = await _http.getResponse(
      'https://drive.uc.cn/s/${parsed.pwdId}',
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
    );
    final html = htmlResp.data ?? '';
    if (_ucInvalidHtmlRe.hasMatch(html)) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'uc',
        valid: false,
        reason: '分享已失效',
        checkedAt: nowSec,
      );
    }
    final ok = (htmlResp.statusCode ?? 0) == 200 &&
        (html.contains('文件') || html.contains('分享'));
    return PancheckLinkResult(
      url: url,
      cloudType: 'uc',
      valid: ok,
      reason: ok ? '' : '分享已失效',
      checkedAt: nowSec,
      contentStatus: PancheckContentStatus.unchecked,
    );
  }

  // ---------------------------------------------------------------------------
  // 3. Baidu Checker
  // ---------------------------------------------------------------------------

  Future<PancheckLinkResult> _checkBaidu(
    String url,
    String pwd,
    int? expected,
    PancheckCancellationToken? cancel,
  ) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final parsed = BaiduDriveEngine.parseShareUrl(url);
    if (parsed == null) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'baidu',
        valid: false,
        reason: '链接格式无效',
        checkedAt: nowSec,
      );
    }
    final passcode = pwd.isNotEmpty ? pwd : parsed.passcode;
    final shortSurl =
        parsed.surl.startsWith('1') ? parsed.surl.substring(1) : parsed.surl;
    var cookie = storage.isInitialized ? storage.baiduCookie.trim() : '';

    if (passcode.isNotEmpty) {
      final verifyResp = await _http.postResponse(
        'https://pan.baidu.com/share/verify?surl=${Uri.encodeQueryComponent(shortSurl)}&pwd=${Uri.encodeQueryComponent(passcode)}',
        data: 'pwd=${Uri.encodeQueryComponent(passcode)}&vcode=&vcode_str=',
        contentType: Headers.formUrlEncodedContentType,
        headers: {
          'Referer': 'https://pan.baidu.com/share/init?surl=$shortSurl',
          if (cookie.isNotEmpty) 'Cookie': cookie,
        },
        receiveTimeout: const Duration(seconds: 10),
        validateStatus: (_) => true,
      );
      final vMap = _tryDecodeMap(verifyResp.data);
      final randsk = (vMap['randsk'] ?? '').toString().trim();
      if (randsk.isNotEmpty) {
        cookie = cookie.isEmpty
            ? 'BDCLND=$randsk'
            : '$cookie; BDCLND=$randsk';
      }
      cookie = HttpClient.mergeSetCookieHeaders(
        verifyResp.headers['set-cookie'],
        existingCookie: cookie,
      );
    }

    final deadline = DateTime.now().add(_listingBudget);
    final videos = <ShareVideoInput>[];
    final queue = Queue<({String dir, int depth, bool isRoot})>()
      ..add((dir: '', depth: 0, isRoot: true));
    var visitedDirs = 0;
    var truncated = false;

    while (queue.isNotEmpty) {
      if ((cancel?.isCancelled ?? false) || DateTime.now().isAfter(deadline)) {
        truncated = true;
        break;
      }
      if (visitedDirs >= _maxDirs) {
        truncated = true;
        break;
      }
      final current = queue.removeFirst();
      visitedDirs++;

      for (var page = 1; page <= _maxPagesPerDir; page++) {
        final resp = await _http.getResponse(
          'https://pan.baidu.com/share/list',
          queryParameters: {
            'web': '5',
            'app_id': '250528',
            'shorturl': shortSurl,
            'root': current.isRoot ? '1' : '0',
            if (!current.isRoot) 'dir': current.dir,
            'page': '$page',
            'num': '100',
            'order': 'name',
          },
          headers: {
            'Referer': 'https://pan.baidu.com/s/${parsed.surl}',
            if (cookie.isNotEmpty) 'Cookie': cookie,
          },
          receiveTimeout: const Duration(seconds: 10),
          validateStatus: (_) => true,
        );
        final map = _tryDecodeMap(resp.data);
        final errno = _toInt(map['errno']);
        if (errno == -12 || errno == 115) {
          return PancheckLinkResult(
            url: url,
            cloudType: 'baidu',
            valid: true,
            reason: '需要提取码',
            checkedAt: nowSec,
            contentStatus: PancheckContentStatus.unchecked,
          );
        }
        if (errno == -9 || errno == 105 || errno == 117 || errno == 145) {
          return PancheckLinkResult(
            url: url,
            cloudType: 'baidu',
            valid: false,
            reason: '分享已失效',
            checkedAt: nowSec,
          );
        }
        if (errno != 0) {
          if (current.isRoot && page == 1) {
            return PancheckLinkResult(
              url: url,
              cloudType: 'baidu',
              valid: false,
              reason: '分享不可用 (errno $errno)',
              checkedAt: nowSec,
            );
          }
          break;
        }
        final list = map['list'];
        if (list is! List || list.isEmpty) break;
        for (final item in list) {
          if (item is! Map) continue;
          final isDir = _toInt(item['isdir']) == 1;
          final name = (item['server_filename'] ?? '').toString().trim();
          final path = (item['path'] ?? '').toString();
          if (isDir) {
            if (current.depth + 1 < _maxDepth && path.isNotEmpty) {
              queue.add((dir: path, depth: current.depth + 1, isRoot: false));
            } else {
              truncated = true;
            }
          } else if (ShareCompletenessAnalyzer.isVideoFile(name)) {
            videos.add(
              ShareVideoInput(
                name: name,
                folderPath: current.dir,
                size: _toInt(item['size']),
              ),
            );
          }
        }
        if (list.length < 100) break;
        if (page == _maxPagesPerDir) truncated = true;
      }
    }

    return _buildFromVideos(
      url: url,
      cloudType: 'baidu',
      videos: videos,
      expectedEpisodes: expected,
      truncated: truncated,
    );
  }

  // ---------------------------------------------------------------------------
  // 4. Aliyun / Tianyi / 115 / 123 / HTTP Checkers
  // ---------------------------------------------------------------------------

  Future<PancheckLinkResult> _checkAliyun(
    String url,
    String pwd,
    int? expected,
    PancheckCancellationToken? cancel,
  ) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final m = _slashShareKeyRe.firstMatch(url);
    final shareId = m?.group(1) ?? '';
    if (shareId.isEmpty) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'aliyun',
        valid: false,
        reason: '链接格式无效',
        checkedAt: nowSec,
      );
    }
    final resp = await _http.postResponse(
      'https://api.aliyundrive.com/adrive/v3/share_link/get_share_by_anonymous?share_id=$shareId',
      data: {'share_id': shareId},
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
    );
    if ((resp.statusCode ?? 0) == 429) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'aliyun',
        valid: false,
        rateLimited: true,
        reason: '触发限流',
        checkedAt: nowSec,
      );
    }
    if ((resp.statusCode ?? 0) != 200) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'aliyun',
        valid: false,
        reason: '分享已失效',
        checkedAt: nowSec,
      );
    }
    final map = _tryDecodeMap(resp.data);
    final fileInfos = map['file_infos'];
    if (fileInfos is List &&
        fileInfos.length < 10 &&
        !fileInfos.any((f) => f is Map && f['type'] == 'folder')) {
      final videos = <ShareVideoInput>[];
      for (final f in fileInfos) {
        if (f is! Map) continue;
        final name = (f['file_name'] ?? '').toString();
        if (ShareCompletenessAnalyzer.isVideoFile(name)) {
          videos.add(ShareVideoInput(name: name, size: _toInt(f['size'])));
        }
      }
      return _buildFromVideos(
        url: url,
        cloudType: 'aliyun',
        videos: videos,
        expectedEpisodes: expected,
        truncated: false,
      );
    }

    final tokResp = await _http.postResponse(
      'https://api.aliyundrive.com/v2/share_link/get_share_token',
      data: {'share_id': shareId, 'share_pwd': pwd},
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
    );
    final tokMap = _tryDecodeMap(tokResp.data);
    final shareToken = (tokMap['share_token'] ?? '').toString();
    if (shareToken.isEmpty) {
      final code = (tokMap['code'] ?? '').toString();
      if (code.contains('ShareLinkTokenInvalid') || code.contains('Password')) {
        return PancheckLinkResult(
          url: url,
          cloudType: 'aliyun',
          valid: true,
          reason: '需要提取码',
          checkedAt: nowSec,
          contentStatus: PancheckContentStatus.unchecked,
        );
      }
      return PancheckLinkResult(
        url: url,
        cloudType: 'aliyun',
        valid: true,
        checkedAt: nowSec,
        contentStatus: PancheckContentStatus.unchecked,
      );
    }

    final videos = <ShareVideoInput>[];
    final queue = Queue<({String fid, String path, int depth})>()
      ..add((fid: 'root', path: '', depth: 0));
    final deadline = DateTime.now().add(_listingBudget);
    var visitedDirs = 0;
    var truncated = false;

    while (queue.isNotEmpty) {
      if ((cancel?.isCancelled ?? false) ||
          DateTime.now().isAfter(deadline) ||
          visitedDirs >= _maxDirs) {
        truncated = true;
        break;
      }
      final dir = queue.removeFirst();
      visitedDirs++;
      var marker = '';
      for (var page = 0; page < _maxPagesPerDir; page++) {
        final lResp = await _http.postResponse(
          'https://api.aliyundrive.com/adrive/v2/file/list_by_share',
          data: {
            'share_id': shareId,
            'parent_file_id': dir.fid,
            'limit': 100,
            if (marker.isNotEmpty) 'marker': marker,
          },
          headers: {'x-share-token': shareToken},
          receiveTimeout: const Duration(seconds: 10),
          validateStatus: (_) => true,
        );
        final lMap = _tryDecodeMap(lResp.data);
        final items = lMap['items'];
        if (items is! List || items.isEmpty) break;
        for (final it in items) {
          if (it is! Map) continue;
          final name = (it['name'] ?? '').toString();
          final fid = (it['file_id'] ?? '').toString();
          if (it['type'] == 'folder') {
            if (dir.depth + 1 < _maxDepth && fid.isNotEmpty) {
              queue.add((
                fid: fid,
                path: dir.path.isEmpty ? name : '${dir.path}/$name',
                depth: dir.depth + 1,
              ));
            } else {
              truncated = true;
            }
          } else if (ShareCompletenessAnalyzer.isVideoFile(name)) {
            videos.add(
              ShareVideoInput(
                name: name,
                folderPath: dir.path,
                size: _toInt(it['size']),
              ),
            );
          }
        }
        marker = (lMap['next_marker'] ?? '').toString();
        if (marker.isEmpty) break;
        if (page + 1 == _maxPagesPerDir) truncated = true;
      }
    }

    return _buildFromVideos(
      url: url,
      cloudType: 'aliyun',
      videos: videos,
      expectedEpisodes: expected,
      truncated: truncated,
    );
  }

  Future<PancheckLinkResult> _checkTianyi(
    String url,
    String pwd,
    int? expected,
    PancheckCancellationToken? cancel,
  ) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final m = _tianyiShareCodeRe.firstMatch(url);
    final shareCode = m?.group(1) ?? '';
    if (shareCode.isEmpty) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'tianyi',
        valid: false,
        reason: '链接格式无效',
        checkedAt: nowSec,
      );
    }

    final resp = await _http.getResponse(
      'https://cloud.189.cn/api/open/share/getShareInfoByCodeV2.action',
      queryParameters: {'shareCode': shareCode},
      headers: const {'Sign-Type': '1', 'Accept': 'application/json;charset=UTF-8'},
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
    );
    final map = _tryDecodeMap(resp.data);
    final resCode = _toInt(map['res_code']);
    if (resCode != 0 && map['shareId'] == null) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'tianyi',
        valid: false,
        reason: (map['res_message'] ?? '分享已失效').toString(),
        checkedAt: nowSec,
      );
    }
    if (_toInt(map['needAccessCode']) == 1 && pwd.isEmpty) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'tianyi',
        valid: true,
        reason: '需要提取码',
        checkedAt: nowSec,
        contentStatus: PancheckContentStatus.unchecked,
      );
    }
    return PancheckLinkResult(
      url: url,
      cloudType: 'tianyi',
      valid: true,
      checkedAt: nowSec,
      contentStatus: PancheckContentStatus.unchecked,
    );
  }

  Future<PancheckLinkResult> _check115(
    String url,
    String pwd,
    int? expected,
    PancheckCancellationToken? cancel,
  ) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final m = _slashShareKeyRe.firstMatch(url);
    final shareCode = m?.group(1) ?? '';
    if (shareCode.isEmpty) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan115',
        valid: false,
        reason: '链接格式无效',
        checkedAt: nowSec,
      );
    }
    final resp = await _http.getResponse(
      'https://webapi.115.com/share/snap',
      queryParameters: {
        'share_code': shareCode,
        'receive_code': pwd,
        'cid': '0',
        'offset': '0',
        'limit': '200',
      },
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
    );
    final map = _tryDecodeMap(resp.data);
    if (map['state'] != true) {
      final err = (map['error'] ?? '').toString();
      if (err.contains('访问码')) {
        return PancheckLinkResult(
          url: url,
          cloudType: 'pan115',
          valid: true,
          reason: '需要提取码',
          checkedAt: nowSec,
          contentStatus: PancheckContentStatus.unchecked,
        );
      }
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan115',
        valid: false,
        reason: err.isNotEmpty ? err : '分享已失效',
        checkedAt: nowSec,
      );
    }
    final data = map['data'];
    final list = data is Map ? data['list'] : null;
    if (list is! List) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan115',
        valid: true,
        checkedAt: nowSec,
        contentStatus: PancheckContentStatus.unchecked,
      );
    }
    final videos = <ShareVideoInput>[];
    for (final it in list) {
      if (it is! Map) continue;
      final name = (it['n'] ?? '').toString();
      if (ShareCompletenessAnalyzer.isVideoFile(name)) {
        videos.add(ShareVideoInput(name: name, size: _toInt(it['s'])));
      }
    }
    if (videos.isEmpty && list.any((e) => e is Map && e['fid'] == null)) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan115',
        valid: true,
        checkedAt: nowSec,
        contentStatus: PancheckContentStatus.unchecked,
      );
    }
    return _buildFromVideos(
      url: url,
      cloudType: 'pan115',
      videos: videos,
      expectedEpisodes: expected,
      truncated: list.length >= 200,
    );
  }

  Future<PancheckLinkResult> _check123(
    String url,
    String pwd,
    int? expected,
    PancheckCancellationToken? cancel,
  ) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final m = _slashShareKeyRe.firstMatch(url);
    final shareKey = m?.group(1) ?? '';
    if (shareKey.isEmpty) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan123',
        valid: false,
        reason: '链接格式无效',
        checkedAt: nowSec,
      );
    }
    final resp = await _http.getResponse(
      'https://www.123684.com/b/api/share/get',
      queryParameters: {
        'limit': '100',
        'next': '1',
        'orderBy': 'file_name',
        'orderDirection': 'asc',
        'shareKey': shareKey,
        'SharePwd': pwd,
        'ParentFileId': '0',
        'Page': '1',
      },
      receiveTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
    );
    final map = _tryDecodeMap(resp.data);
    final code = _toInt(map['code']);
    if (code != 0) {
      final msg = (map['message'] ?? '').toString();
      if (msg.contains('提取码')) {
        return PancheckLinkResult(
          url: url,
          cloudType: 'pan123',
          valid: true,
          reason: '需要提取码',
          checkedAt: nowSec,
          contentStatus: PancheckContentStatus.unchecked,
        );
      }
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan123',
        valid: false,
        reason: msg.isNotEmpty ? msg : '分享已失效',
        checkedAt: nowSec,
      );
    }
    final data = map['data'];
    final list = data is Map ? data['InfoList'] : null;
    if (list is! List) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan123',
        valid: true,
        checkedAt: nowSec,
        contentStatus: PancheckContentStatus.unchecked,
      );
    }
    final videos = <ShareVideoInput>[];
    var hasSubDir = false;
    for (final it in list) {
      if (it is! Map) continue;
      if (_toInt(it['Type']) == 1) {
        hasSubDir = true;
        continue;
      }
      final name = (it['FileName'] ?? '').toString();
      if (ShareCompletenessAnalyzer.isVideoFile(name)) {
        videos.add(ShareVideoInput(name: name, size: _toInt(it['Size'])));
      }
    }
    if (videos.isEmpty && hasSubDir) {
      return PancheckLinkResult(
        url: url,
        cloudType: 'pan123',
        valid: true,
        checkedAt: nowSec,
        contentStatus: PancheckContentStatus.unchecked,
      );
    }
    return _buildFromVideos(
      url: url,
      cloudType: 'pan123',
      videos: videos,
      expectedEpisodes: expected,
      truncated: hasSubDir || list.length >= 100,
    );
  }

  Future<PancheckLinkResult> _checkHttpFallback(String url, String kind) async {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    try {
      final resp = await _http.dio.head<String>(
        url,
        options: Options(
          receiveTimeout: const Duration(seconds: 8),
          validateStatus: (_) => true,
        ),
      );
      final code = resp.statusCode ?? 0;
      if (code >= 200 && code < 400) {
        return PancheckLinkResult(
          url: url,
          cloudType: kind,
          valid: true,
          checkedAt: nowSec,
          contentStatus: PancheckContentStatus.unchecked,
        );
      }
      if (code == 405) {
        final getResp = await _http.getResponse(
          url,
          headers: const {'Range': 'bytes=0-1'},
          receiveTimeout: const Duration(seconds: 8),
          validateStatus: (_) => true,
        );
        final gCode = getResp.statusCode ?? 0;
        final ok = gCode == 200 || gCode == 206;
        return PancheckLinkResult(
          url: url,
          cloudType: kind,
          valid: ok,
          reason: ok ? '' : 'HTTP $gCode',
          checkedAt: nowSec,
          contentStatus: PancheckContentStatus.unchecked,
        );
      }
      return PancheckLinkResult(
        url: url,
        cloudType: kind,
        valid: false,
        reason: 'HTTP $code',
        checkedAt: nowSec,
      );
    } catch (_) {
      return PancheckLinkResult(
        url: url,
        cloudType: kind,
        valid: false,
        reason: '链接无法访问',
        checkedAt: nowSec,
      );
    }
  }

  static Map<String, dynamic> _tryDecodeMap(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final d = HttpClient.decodeLenientJson(raw);
      if (d is Map) return Map<String, dynamic>.from(d);
    } catch (_) {}
    return const {};
  }

  static int _toInt(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? 0;
  }
}
