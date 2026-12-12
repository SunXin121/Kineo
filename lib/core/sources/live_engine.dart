import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:isolate';
import 'dart:math';

import '../models/live_models.dart';
import '../utils/http_client.dart';

export '../models/live_models.dart' show buildCatchupUrl;

/// Live TV playlist engine supporting both `#EXTM3U` (including `x-tvg-url` /
/// `url-tvg` EPG header extraction) and TVBox `#genre#` `.txt` formats,
/// automatically grouping channels, merging duplicate channel names into
/// multi-line failover `urls`, and batch-probing stream latency & throughput.
///
/// Optimized with zero-`LineSplitter` single-pass cursor scanning, zero-Map
/// `#EXTINF` attribute scanning, O(1) duplicate URL deduplication, and
/// `Isolate.run` background parsing for large playlists.
class LiveEngine {
  LiveEngine({HttpClient? httpClient}) : _http = httpClient ?? HttpClient();

  static const String defaultProbeUa = 'AptvPlayer/1.4.10';
  static const int isolateParseThresholdChars = 65536;

  final HttpClient _http;

  Future<List<LiveGroup>> fetchFromUrl(String url) async {
    final data = await fetchWithMeta(url);
    return data.groups;
  }

  /// Fetches and parses a live playlist URL, returning both grouped channels
  /// and any EPG URL declared via `#EXTM3U x-tvg-url="..."` / `url-tvg="..."`.
  /// Large playlists (>= 64 KiB) are parsed off the UI isolate via [Isolate.run].
  Future<LivePlaylistData> fetchWithMeta(String url) async {
    final text = await _http.getText(url.trim());
    if (text.length >= isolateParseThresholdChars) {
      return Isolate.run(() => _parseStaticWithMeta(text));
    }
    return _parseStaticWithMeta(text);
  }

  /// Auto-detects `#EXTM3U` vs `#genre#` `.txt` format and parses into grouped
  /// channels with aggregated backup stream URLs.
  List<LiveGroup> parse(String rawContent) {
    return _parseStaticWithMeta(rawContent).groups;
  }

  /// Auto-detects `#EXTM3U` vs `#genre#` `.txt` format and returns grouped
  /// channels alongside any `#EXTM3U` EPG URL metadata.
  LivePlaylistData parseWithMeta(String rawContent) {
    return _parseStaticWithMeta(rawContent);
  }

  static LivePlaylistData _parseStaticWithMeta(String rawContent) {
    if (rawContent.isEmpty) return const LivePlaylistData();
    var start = rawContent.codeUnitAt(0) == 0xFEFF ? 1 : 0;
    var end = rawContent.length;
    while (start < end && rawContent.codeUnitAt(start) <= 0x20) {
      start++;
    }
    while (end > start && rawContent.codeUnitAt(end - 1) <= 0x20) {
      end--;
    }
    if (start >= end) return const LivePlaylistData();

    if (rawContent.startsWith('#EXTM3U', start) ||
        rawContent.indexOf('#EXTINF:', start) >= 0) {
      return _parseM3uSlice(rawContent, start, end);
    }
    return LivePlaylistData(groups: _parseGenreTxtSlice(rawContent, start, end));
  }

  List<LiveGroup> parseM3u(String content) => parseM3uWithMeta(content).groups;

  LivePlaylistData parseM3uWithMeta(String content) {
    if (content.isEmpty) return const LivePlaylistData();
    final start = content.codeUnitAt(0) == 0xFEFF ? 1 : 0;
    return _parseM3uSlice(content, start, content.length);
  }

  /// Convenience wrapper around top-level `buildCatchupUrl` for generating a
  /// catch-up / timeshift stream URL from [channel] over `[start, end]`.
  static String? buildCatchupUrl(
    LiveChannel channel,
    DateTime start,
    DateTime end, {
    int lineIndex = 0,
    DateTime? now,
  }) =>
      channel.buildReplayUrl(start, end, lineIndex: lineIndex, now: now);

  static LivePlaylistData _parseM3uSlice(String content, int start, int end) {
    final groups = <String, _GroupBuilder>{};

    var tvgUrl = '';
    var headerCatchup = '';
    var headerCatchupSource = '';
    var headerCatchupDays = 0;

    String? pendingName;
    String pendingGroup = '默认分组';
    String pendingLogo = '';
    String pendingEpgId = '';
    String pendingCatchup = '';
    String pendingCatchupSource = '';
    int pendingCatchupDays = 0;
    Map<String, String>? pendingHeaders;

    var pos = start;
    while (pos < end) {
      var lineEnd = content.indexOf('\n', pos);
      if (lineEnd < 0 || lineEnd > end) lineEnd = end;

      var ls = pos;
      var le = lineEnd;
      pos = lineEnd + 1;

      while (ls < le && content.codeUnitAt(ls) <= 0x20) {
        ls++;
      }
      while (le > ls && content.codeUnitAt(le - 1) <= 0x20) {
        le--;
      }
      if (ls >= le) continue;

      if (content.codeUnitAt(ls) == 0x23 /* # */) {
        if (content.startsWith('#EXTINF:', ls)) {
          // Locate last comma outside double-quoted attributes.
          var commaIdx = -1;
          var inQuotes = false;
          for (var i = ls + 8; i < le; i++) {
            final c = content.codeUnitAt(i);
            if (c == 0x22 /* " */) {
              inQuotes = !inQuotes;
            } else if (c == 0x2C /* , */ && !inQuotes) {
              commaIdx = i;
            }
          }
          // Fallback to plain lastIndexOf if unmatched quote existed.
          if (commaIdx < 0) {
            for (var i = le - 1; i >= ls + 8; i--) {
              if (content.codeUnitAt(i) == 0x2C) {
                commaIdx = i;
                break;
              }
            }
          }

          final metaEnd = commaIdx >= 0 ? commaIdx : le;
          var displayName = '';
          if (commaIdx >= 0 && commaIdx + 1 < le) {
            displayName = content.substring(commaIdx + 1, le).trim();
          }

          var tvgName = '';
          var groupTitle = '';
          var tvgLogo = '';
          var tvgId = '';
          var catchup = '';
          var catchupSource = '';
          var catchupDays = 0;
          var fallbackRecDays = 0;

          // Single-pass `key="value"` scanner without allocating a Map per channel.
          var ai = ls + 8;
          while (ai < metaEnd) {
            while (ai < metaEnd && content.codeUnitAt(ai) <= 0x20) {
              ai++;
            }
            if (ai >= metaEnd) break;
            final kStart = ai;
            while (ai < metaEnd) {
              final c = content.codeUnitAt(ai);
              if (c == 0x3D /* = */ || c <= 0x20) break;
              ai++;
            }
            final kEnd = ai;
            while (ai < metaEnd && content.codeUnitAt(ai) <= 0x20) {
              ai++;
            }
            if (ai >= metaEnd || content.codeUnitAt(ai) != 0x3D /* = */) {
              if (ai == kStart) ai++;
              continue;
            }
            ai++; // skip '='
            while (ai < metaEnd && content.codeUnitAt(ai) <= 0x20) {
              ai++;
            }
            if (ai >= metaEnd) break;
            final q = content.codeUnitAt(ai);
            int vStart;
            int vEnd;
            if (q == 0x22 /* " */ || q == 0x27 /* ' */) {
              vStart = ai + 1;
              vEnd = vStart;
              while (vEnd < metaEnd && content.codeUnitAt(vEnd) != q) {
                vEnd++;
              }
              ai = vEnd < metaEnd ? vEnd + 1 : metaEnd;
            } else {
              vStart = ai;
              vEnd = vStart;
              while (vEnd < metaEnd && content.codeUnitAt(vEnd) > 0x20) {
                vEnd++;
              }
              ai = vEnd;
            }

            final kLen = kEnd - kStart;
            if (kLen == 6 && _eqAsciiLower(content, kStart, 'tvg-id')) {
              tvgId = content.substring(vStart, vEnd).trim();
            } else if (kLen == 8 &&
                _eqAsciiLower(content, kStart, 'tvg-logo')) {
              tvgLogo = content.substring(vStart, vEnd).trim();
            } else if (kLen == 8 &&
                _eqAsciiLower(content, kStart, 'tvg-name')) {
              tvgName = content.substring(vStart, vEnd).trim();
            } else if (kLen == 11 &&
                _eqAsciiLower(content, kStart, 'group-title')) {
              groupTitle = content.substring(vStart, vEnd).trim();
            } else if (kLen == 7 &&
                _eqAsciiLower(content, kStart, 'catchup')) {
              catchup = content.substring(vStart, vEnd).trim();
            } else if (kLen == 14 &&
                _eqAsciiLower(content, kStart, 'catchup-source')) {
              catchupSource = content.substring(vStart, vEnd).trim();
            } else if (kLen == 12 &&
                _eqAsciiLower(content, kStart, 'catchup-days')) {
              final parsed = int.tryParse(
                content.substring(vStart, vEnd).trim(),
              );
              if (parsed != null && parsed > 0) {
                catchupDays = parsed.clamp(0, 3650);
              }
            } else if ((kLen == 7 &&
                    _eqAsciiLower(content, kStart, 'tvg-rec')) ||
                (kLen == 9 && _eqAsciiLower(content, kStart, 'timeshift'))) {
              final parsed = int.tryParse(
                content.substring(vStart, vEnd).trim(),
              );
              if (parsed != null && parsed > 0) {
                fallbackRecDays = parsed.clamp(0, 3650);
              }
            }
          }

          pendingName = displayName.isNotEmpty
              ? displayName
              : (tvgName.isNotEmpty ? tvgName : '未知频道');
          pendingGroup = groupTitle.isNotEmpty ? groupTitle : '默认分组';
          pendingLogo = tvgLogo;
          pendingEpgId = tvgId;
          pendingCatchup = catchup.isNotEmpty ? catchup : headerCatchup;
          pendingCatchupSource = catchupSource.isNotEmpty
              ? catchupSource
              : headerCatchupSource;
          pendingCatchupDays = catchupDays > 0
              ? catchupDays
              : (fallbackRecDays > 0 ? fallbackRecDays : headerCatchupDays);
          pendingHeaders = null;
          continue;
        }

        if (content.startsWith('#EXTM3U', ls)) {
          final headerMeta = _extractExtM3uHeaderMeta(content, ls + 7, le);
          if (tvgUrl.isEmpty && headerMeta.tvgUrl.isNotEmpty) {
            tvgUrl = headerMeta.tvgUrl;
          }
          if (headerCatchup.isEmpty && headerMeta.catchup.isNotEmpty) {
            headerCatchup = headerMeta.catchup;
          }
          if (headerCatchupSource.isEmpty &&
              headerMeta.catchupSource.isNotEmpty) {
            headerCatchupSource = headerMeta.catchupSource;
          }
          if (headerCatchupDays == 0 && headerMeta.catchupDays > 0) {
            headerCatchupDays = headerMeta.catchupDays;
          }
          continue;
        }

        if (content.startsWith('#EXTVLCOPT:', ls)) {
          final optStart = ls + 11;
          final eq = _indexOfCharBounded(content, 0x3D /* = */, optStart, le);
          if (eq > optStart && eq < le) {
            final k = content.substring(optStart, eq).trim().toLowerCase();
            final v = content.substring(eq + 1, le).trim();
            if (k == 'http-user-agent') {
              (pendingHeaders ??= <String, String>{})['User-Agent'] = v;
            } else if (k == 'http-referrer') {
              (pendingHeaders ??= <String, String>{})['Referer'] = v;
            }
          }
          continue;
        }

        if (content.startsWith('#EXTHTTP:', ls)) {
          try {
            final parsed =
                jsonDecode(content.substring(ls + 9, le).trim());
            if (parsed is Map && parsed.isNotEmpty) {
              final hdrs = pendingHeaders ??= <String, String>{};
              parsed.forEach((k, v) {
                hdrs[k.toString()] = (v ?? '').toString();
              });
            }
          } catch (_) {
            // Ignore malformed EXTHTTP.
          }
          continue;
        }

        continue;
      }

      // Stream URL line.
      final streamUrl = _cleanStreamUrlRange(content, ls, le);
      if (streamUrl.isEmpty) continue;
      final channelName = (pendingName != null && pendingName.isNotEmpty)
          ? pendingName
          : streamUrl;

      final groupBuilder = groups.putIfAbsent(
        pendingGroup,
        () => _GroupBuilder(pendingGroup),
      );
      groupBuilder.addChannel(
        name: channelName,
        url: streamUrl,
        logoUrl: pendingLogo,
        epgId: pendingEpgId,
        headers: pendingHeaders ?? const {},
        catchup: pendingCatchup,
        catchupSource: pendingCatchupSource,
        catchupDays: pendingCatchupDays,
      );

      pendingName = null;
      pendingLogo = '';
      pendingEpgId = '';
      pendingCatchup = '';
      pendingCatchupSource = '';
      pendingCatchupDays = 0;
      pendingHeaders = null;
    }

    return LivePlaylistData(
      groups: groups.values.map((b) => b.build()).toList(),
      tvgUrl: tvgUrl,
    );
  }

  static ({
    String tvgUrl,
    String catchup,
    String catchupSource,
    int catchupDays,
  }) _extractExtM3uHeaderMeta(String src, int start, int end) {
    var tvgUrl = '';
    var catchup = '';
    var catchupSource = '';
    var catchupDays = 0;
    var i = start;
    while (i < end) {
      while (i < end && src.codeUnitAt(i) <= 0x20) {
        i++;
      }
      if (i >= end) break;
      final kStart = i;
      while (i < end && src.codeUnitAt(i) != 0x3D && src.codeUnitAt(i) > 0x20) {
        i++;
      }
      final kEnd = i;
      while (i < end && src.codeUnitAt(i) <= 0x20) {
        i++;
      }
      if (i >= end || src.codeUnitAt(i) != 0x3D) {
        if (i == kStart) i++;
        continue;
      }
      i++;
      while (i < end && src.codeUnitAt(i) <= 0x20) {
        i++;
      }
      if (i >= end) break;
      final q = src.codeUnitAt(i);
      int vStart;
      int vEnd;
      if (q == 0x22 || q == 0x27) {
        vStart = i + 1;
        vEnd = vStart;
        while (vEnd < end && src.codeUnitAt(vEnd) != q) {
          vEnd++;
        }
        i = vEnd < end ? vEnd + 1 : end;
      } else {
        vStart = i;
        vEnd = vStart;
        while (vEnd < end && src.codeUnitAt(vEnd) > 0x20) {
          vEnd++;
        }
        i = vEnd;
      }

      final kLen = kEnd - kStart;
      if ((kLen == 9 && _eqAsciiLower(src, kStart, 'x-tvg-url')) ||
          (kLen == 7 && _eqAsciiLower(src, kStart, 'url-tvg'))) {
        if (tvgUrl.isEmpty) {
          final rawVal = src.substring(vStart, vEnd).trim();
          if (rawVal.isNotEmpty) {
            for (final part in rawVal.split(',')) {
              final t = part.trim();
              if (t.isNotEmpty) {
                tvgUrl = t;
                break;
              }
            }
          }
        }
      } else if (kLen == 7 && _eqAsciiLower(src, kStart, 'catchup')) {
        catchup = src.substring(vStart, vEnd).trim();
      } else if (kLen == 14 && _eqAsciiLower(src, kStart, 'catchup-source')) {
        catchupSource = src.substring(vStart, vEnd).trim();
      } else if (kLen == 12 && _eqAsciiLower(src, kStart, 'catchup-days')) {
        final parsed = int.tryParse(src.substring(vStart, vEnd).trim());
        if (parsed != null && parsed > 0) {
          catchupDays = parsed.clamp(0, 3650);
        }
      }
    }
    return (
      tvgUrl: tvgUrl,
      catchup: catchup,
      catchupSource: catchupSource,
      catchupDays: catchupDays,
    );
  }

  static int _indexOfCharBounded(String src, int charCode, int start, int end) {
    for (var i = start; i < end; i++) {
      if (src.codeUnitAt(i) == charCode) return i;
    }
    return -1;
  }

  static bool _eqAsciiLower(String src, int offset, String lowerTarget) {
    for (var i = 0; i < lowerTarget.length; i++) {
      var cu = src.codeUnitAt(offset + i);
      if (cu >= 0x41 && cu <= 0x5A) cu += 0x20;
      if (cu != lowerTarget.codeUnitAt(i)) return false;
    }
    return true;
  }

  List<LiveGroup> parseGenreTxt(String content) {
    if (content.isEmpty) return const [];
    final start = content.codeUnitAt(0) == 0xFEFF ? 1 : 0;
    return _parseGenreTxtSlice(content, start, content.length);
  }

  static List<LiveGroup> _parseGenreTxtSlice(String content, int start, int end) {
    final groups = <String, _GroupBuilder>{};
    var currentGroup = '默认分组';
    _GroupBuilder? currentBuilder;

    var pos = start;
    while (pos < end) {
      var lineEnd = content.indexOf('\n', pos);
      if (lineEnd < 0 || lineEnd > end) lineEnd = end;

      var ls = pos;
      var le = lineEnd;
      pos = lineEnd + 1;

      while (ls < le && content.codeUnitAt(ls) <= 0x20) {
        ls++;
      }
      while (le > ls && content.codeUnitAt(le - 1) <= 0x20) {
        le--;
      }
      if (ls >= le) continue;

      final firstCu = content.codeUnitAt(ls);
      if (firstCu == 0x23 /* # */ ||
          (firstCu == 0x2F /* / */ &&
              ls + 1 < le &&
              content.codeUnitAt(ls + 1) == 0x2F)) {
        continue;
      }

      // Fast check for `...,#genre#` tail without running RegExp on every channel line.
      if (le - ls >= 8 &&
          content.codeUnitAt(le - 1) == 0x23 /* # */ &&
          _eqAsciiLower(content, le - 7, '#genre#')) {
        var beforeGenre = le - 7;
        while (beforeGenre > ls && content.codeUnitAt(beforeGenre - 1) <= 0x20) {
          beforeGenre--;
        }
        if (beforeGenre > ls &&
            content.codeUnitAt(beforeGenre - 1) == 0x2C /* , */) {
          final name = content.substring(ls, beforeGenre - 1).trim();
          if (name.isNotEmpty) {
            currentGroup = name;
            currentBuilder =
                groups.putIfAbsent(currentGroup, () => _GroupBuilder(currentGroup));
          }
          continue;
        }
      }

      final commaIdx = _indexOfCharBounded(content, 0x2C /* , */, ls, le);
      if (commaIdx <= ls || commaIdx >= le) continue;

      final channelName = content.substring(ls, commaIdx).trim();
      if (channelName.isEmpty) continue;

      var us = commaIdx + 1;
      while (us < le && content.codeUnitAt(us) <= 0x20) {
        us++;
      }
      if (us >= le) continue;

      final groupBuilder = currentBuilder ??=
          groups.putIfAbsent(currentGroup, () => _GroupBuilder(currentGroup));

      // TVBox txt supports multiple backup URLs separated by `#` on the same line.
      var segStart = us;
      while (segStart < le) {
        var hashIdx = _indexOfCharBounded(content, 0x23 /* # */, segStart, le);
        if (hashIdx < 0) hashIdx = le;
        final cleaned = _cleanStreamUrlRange(content, segStart, hashIdx);
        if (cleaned.isNotEmpty) {
          groupBuilder.addChannel(name: channelName, url: cleaned);
        }
        segStart = hashIdx + 1;
      }
    }

    return groups.values
        .map((b) => b.build())
        .where((g) => g.channels.isNotEmpty)
        .toList();
  }

  static String _cleanStreamUrlRange(String src, int start, int end) {
    var s = start;
    var e = end;
    while (s < e && src.codeUnitAt(s) <= 0x20) {
      s++;
    }
    while (e > s && src.codeUnitAt(e - 1) <= 0x20) {
      e--;
    }
    if (s >= e) return '';
    // Strip optional TVBox `$label` display suffix on stream URLs.
    final dollarIdx = _indexOfCharBounded(src, 0x24 /* $ */, s, e);
    if (dollarIdx > s && dollarIdx < e) {
      e = dollarIdx;
      while (e > s && src.codeUnitAt(e - 1) <= 0x20) {
        e--;
      }
    }
    return s < e ? src.substring(s, e) : '';
  }

  /// Concurrently probes a list of live stream URLs (up to [maxUrls], default 24)
  /// to measure connectivity, TTFB latency, and 128 KiB sample throughput.
  Future<List<LiveLineProbeResult>> probeLines(
    List<String> urls, {
    Map<String, String> headers = const {},
    int concurrency = 6,
    int maxUrls = 24,
    Duration timeout = const Duration(seconds: 6),
    void Function(LiveLineProbeResult result)? onResult,
    bool Function()? isCancelled,
  }) async {
    final targets = urls
        .map((u) => u.trim())
        .where((u) => u.isNotEmpty)
        .take(maxUrls)
        .toList();
    if (targets.isEmpty) return const [];

    final results = List<LiveLineProbeResult?>.filled(targets.length, null);
    final client = io.HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 5)
      ..badCertificateCallback = (_, _, _) => true;

    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() == true) return;
        final idx = cursor++;
        if (idx >= targets.length) return;
        final res = await _probeSingleUrl(
          client,
          targets[idx],
          headers: headers,
          timeout: timeout,
          isCancelled: isCancelled,
        );
        results[idx] = res;
        onResult?.call(res);
      }
    }

    try {
      final workerCount = min(concurrency.clamp(1, 12), targets.length);
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } finally {
      client.close(force: true);
    }

    return results.whereType<LiveLineProbeResult>().toList();
  }

  /// Batch-probes every channel in [channels] (testing each channel's primary
  /// URL, or up to [maxLinesPerChannel] backup lines until one succeeds),
  /// invoking [onChannelProbed] as each channel finishes.
  Future<Map<int, LiveLineProbeResult>> probeGroupChannels(
    List<LiveChannel> channels, {
    int concurrency = 6,
    int maxLinesPerChannel = 2,
    Duration timeout = const Duration(seconds: 5),
    void Function(int channelIndex, LiveLineProbeResult result)?
        onChannelProbed,
    bool Function()? isCancelled,
  }) async {
    if (channels.isEmpty) return const {};
    final out = <int, LiveLineProbeResult>{};
    final client = io.HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 5)
      ..badCertificateCallback = (_, _, _) => true;

    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() == true) return;
        final idx = cursor++;
        if (idx >= channels.length) return;
        final ch = channels[idx];
        LiveLineProbeResult? best;
        final candidates = ch.urls.take(maxLinesPerChannel).toList();
        for (final u in candidates) {
          if (isCancelled?.call() == true) return;
          final r = await _probeSingleUrl(
            client,
            u,
            headers: ch.headers,
            timeout: timeout,
            isCancelled: isCancelled,
          );
          if (best == null ||
              (r.ok && !best.ok) ||
              (r.ok && best.ok && r.latencyMs < best.latencyMs)) {
            best = r;
          }
          if (r.ok) break;
        }
        best ??= const LiveLineProbeResult(
          url: '',
          ok: false,
          error: '无可用线路',
        );
        out[idx] = best;
        onChannelProbed?.call(idx, best);
      }
    }

    try {
      final workerCount = min(concurrency.clamp(1, 10), channels.length);
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } finally {
      client.close(force: true);
    }
    return out;
  }

  static Future<LiveLineProbeResult> _probeSingleUrl(
    io.HttpClient client,
    String url, {
    required Map<String, String> headers,
    required Duration timeout,
    bool Function()? isCancelled,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return LiveLineProbeResult(url: url, ok: false, error: '无效地址');
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      // Non-HTTP protocols (rtmp/rtsp/udp/rtp): TCP connect probe when port known.
      final sw = Stopwatch()..start();
      try {
        final port = uri.hasPort
            ? uri.port
            : (scheme == 'rtmp' ? 1935 : (scheme == 'rtsp' ? 554 : 80));
        final sock = await io.Socket.connect(uri.host, port, timeout: timeout);
        final ms = sw.elapsedMilliseconds;
        sock.destroy();
        return LiveLineProbeResult(
          url: url,
          ok: true,
          latencyMs: ms,
          firstByteMs: ms,
          contentType: scheme,
        );
      } on TimeoutException {
        return LiveLineProbeResult(
          url: url,
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          error: '连接超时',
        );
      } catch (_) {
        return LiveLineProbeResult(
          url: url,
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          error: '连接失败',
        );
      }
    }

    final sw = Stopwatch()..start();
    io.HttpClientRequest? req;
    try {
      req = await client.getUrl(uri).timeout(timeout);
      var hasUa = false;
      headers.forEach((k, v) {
        if (k.toLowerCase() == 'user-agent') hasUa = true;
        req!.headers.set(k, v);
      });
      if (!hasUa) {
        req.headers.set(io.HttpHeaders.userAgentHeader, defaultProbeUa);
      }
      req.headers.set(io.HttpHeaders.rangeHeader, 'bytes=0-131071');

      final resp = await req.close().timeout(timeout);
      final status = resp.statusCode;
      final latencyMs = sw.elapsedMilliseconds;
      final contentType = resp.headers.contentType?.mimeType ?? '';

      if (status < 200 || status >= 400) {
        await resp.drain<void>().catchError((_) {});
        return LiveLineProbeResult(
          url: url,
          ok: false,
          statusCode: status,
          latencyMs: latencyMs,
          firstByteMs: latencyMs,
          contentType: contentType,
          error: 'HTTP $status',
        );
      }

      var totalBytes = 0;
      var firstByteMs = latencyMs;
      final dlSw = Stopwatch()..start();
      final completer = Completer<void>();
      late final StreamSubscription<List<int>> sub;
      sub = resp.listen(
        (chunk) {
          if (totalBytes == 0 && chunk.isNotEmpty) {
            firstByteMs = sw.elapsedMilliseconds;
          }
          totalBytes += chunk.length;
          if (isCancelled?.call() == true ||
              totalBytes >= 128 * 1024 ||
              dlSw.elapsedMilliseconds >= 1500) {
            sub.cancel();
            if (!completer.isCompleted) completer.complete();
          }
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        onError: (_) {
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );

      await completer.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          sub.cancel();
        },
      );

      final elapsedSec = max(dlSw.elapsedMicroseconds / 1000000.0, 0.01);
      final speedBps = (totalBytes / elapsedSec).round();
      return LiveLineProbeResult(
        url: url,
        ok: true,
        statusCode: status,
        latencyMs: latencyMs,
        firstByteMs: firstByteMs,
        speedBps: speedBps,
        contentType: contentType,
      );
    } on TimeoutException {
      req?.abort();
      return LiveLineProbeResult(
        url: url,
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        error: '连接超时',
      );
    } catch (_) {
      req?.abort();
      return LiveLineProbeResult(
        url: url,
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        error: '无法连接',
      );
    }
  }
}

class _GroupBuilder {
  _GroupBuilder(this.name);

  final String name;
  final Map<String, _ChannelBuilder> _channels = {};

  void addChannel({
    required String name,
    required String url,
    String logoUrl = '',
    String epgId = '',
    Map<String, String> headers = const {},
    String catchup = '',
    String catchupSource = '',
    int catchupDays = 0,
  }) {
    final builder = _channels.putIfAbsent(
      name,
      () => _ChannelBuilder(name: name, groupName: this.name),
    );
    final isPrimaryLine = builder.urls.isEmpty;
    builder.addUrl(url);
    if (builder.logoUrl.isEmpty && logoUrl.isNotEmpty) {
      builder.logoUrl = logoUrl;
    }
    if (builder.epgId.isEmpty && epgId.isNotEmpty) {
      builder.epgId = epgId;
    }
    if ((builder.headers == null || builder.headers!.isEmpty) &&
        headers.isNotEmpty) {
      builder.headers = Map<String, String>.unmodifiable(headers);
    }
    var effCatchup = catchup;
    var effCatchupSource = catchupSource;
    var effCatchupDays = catchupDays;
    if (isPrimaryLine &&
        effCatchup.isEmpty &&
        effCatchupSource.isEmpty &&
        isPltvCatchupUrl(url)) {
      effCatchup = 'append';
      effCatchupSource = kDefaultPltvCatchupSource;
      if (effCatchupDays <= 0) {
        effCatchupDays = kDefaultPltvCatchupDays;
      }
    }
    if (builder.catchup.isEmpty && effCatchup.isNotEmpty) {
      builder.catchup = effCatchup;
    }
    if (builder.catchupSource.isEmpty && effCatchupSource.isNotEmpty) {
      builder.catchupSource = effCatchupSource;
    }
    if (builder.catchupDays == 0 && effCatchupDays > 0) {
      builder.catchupDays = effCatchupDays;
    }
  }

  LiveGroup build() {
    return LiveGroup(
      name: name,
      channels: List<LiveChannel>.unmodifiable(
        _channels.values.map((c) => c.build()),
      ),
    );
  }
}

class _ChannelBuilder {
  _ChannelBuilder({required this.name, required this.groupName});

  final String name;
  final String groupName;
  final List<String> urls = [];
  Set<String>? _urlSet;
  String logoUrl = '';
  String epgId = '';
  Map<String, String>? headers;
  String catchup = '';
  String catchupSource = '';
  int catchupDays = 0;

  void addUrl(String url) {
    if (url.isEmpty) return;
    if (_urlSet != null) {
      if (_urlSet!.add(url)) {
        urls.add(url);
      }
      return;
    }
    if (urls.contains(url)) return;
    urls.add(url);
    if (urls.length >= 4) {
      _urlSet = Set<String>.of(urls);
    }
  }

  LiveChannel build() {
    return LiveChannel(
      name: name,
      urls: List<String>.unmodifiable(urls),
      logoUrl: logoUrl,
      groupName: groupName,
      epgId: epgId,
      headers: headers ?? const {},
      catchup: catchup,
      catchupSource: catchupSource,
      catchupDays: catchupDays,
    );
  }
}
