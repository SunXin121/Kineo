import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math';

import '../models/live_models.dart';
import '../utils/http_client.dart';

/// Live TV playlist engine supporting both `#EXTM3U` (including `x-tvg-url` /
/// `url-tvg` EPG header extraction) and TVBox `#genre#` `.txt` formats,
/// automatically grouping channels, merging duplicate channel names into
/// multi-line failover `urls`, and batch-probing stream latency & throughput.
class LiveEngine {
  LiveEngine({HttpClient? httpClient}) : _http = httpClient ?? HttpClient();

  static const String defaultProbeUa = 'AptvPlayer/1.4.10';
  static final RegExp _extinfAttrRegex = RegExp(r'([\w-]+)="([^"]*)"');
  static final RegExp _genreMarkerRegex =
      RegExp(r',\s*#genre#\s*$', caseSensitive: false);

  final HttpClient _http;

  Future<List<LiveGroup>> fetchFromUrl(String url) async {
    final data = await fetchWithMeta(url);
    return data.groups;
  }

  /// Fetches and parses a live playlist URL, returning both grouped channels
  /// and any EPG URL declared via `#EXTM3U x-tvg-url="..."` / `url-tvg="..."`.
  Future<LivePlaylistData> fetchWithMeta(String url) async {
    final text = await _http.getText(url.trim());
    return parseWithMeta(text);
  }

  /// Auto-detects `#EXTM3U` vs `#genre#` `.txt` format and parses into grouped
  /// channels with aggregated backup stream URLs.
  List<LiveGroup> parse(String rawContent) {
    return parseWithMeta(rawContent).groups;
  }

  /// Auto-detects `#EXTM3U` vs `#genre#` `.txt` format and returns grouped
  /// channels alongside any `#EXTM3U` EPG URL metadata.
  LivePlaylistData parseWithMeta(String rawContent) {
    var text = rawContent;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const LivePlaylistData();

    if (trimmed.startsWith('#EXTM3U') || trimmed.contains('#EXTINF:')) {
      return parseM3uWithMeta(trimmed);
    }
    return LivePlaylistData(groups: parseGenreTxt(trimmed));
  }

  List<LiveGroup> parseM3u(String content) => parseM3uWithMeta(content).groups;

  LivePlaylistData parseM3uWithMeta(String content) {
    final groups = <String, _GroupBuilder>{};
    final lines = const LineSplitter().convert(content);

    var tvgUrl = '';
    String? pendingName;
    String pendingGroup = '默认分组';
    String pendingLogo = '';
    String pendingEpgId = '';
    var pendingHeaders = <String, String>{};

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#EXTM3U')) {
        if (tvgUrl.isEmpty) {
          for (final m in _extinfAttrRegex.allMatches(line)) {
            final k = (m.group(1) ?? '').toLowerCase();
            final v = (m.group(2) ?? '').trim();
            if ((k == 'x-tvg-url' || k == 'url-tvg') && v.isNotEmpty) {
              // Some playlists list comma-separated EPG URLs; pick first valid HTTP(S).
              final first = v
                  .split(',')
                  .map((s) => s.trim())
                  .firstWhere((s) => s.isNotEmpty, orElse: () => '');
              if (first.isNotEmpty) {
                tvgUrl = first;
                break;
              }
            }
          }
        }
        continue;
      }

      if (line.startsWith('#EXTINF:')) {
        final commaIdx = line.lastIndexOf(',');
        final metaPart = commaIdx >= 0 ? line.substring(8, commaIdx) : line.substring(8);
        final displayName = commaIdx >= 0 ? line.substring(commaIdx + 1).trim() : '';

        final attrs = <String, String>{};
        for (final m in _extinfAttrRegex.allMatches(metaPart)) {
          attrs[(m.group(1) ?? '').toLowerCase()] = (m.group(2) ?? '').trim();
        }

        pendingName = displayName.isNotEmpty
            ? displayName
            : (attrs['tvg-name'] ?? '未知频道');
        pendingGroup = (attrs['group-title'] ?? '').isNotEmpty
            ? attrs['group-title']!
            : '默认分组';
        pendingLogo = attrs['tvg-logo'] ?? '';
        pendingEpgId = attrs['tvg-id'] ?? '';
        pendingHeaders = <String, String>{};
        continue;
      }

      if (line.startsWith('#EXTVLCOPT:')) {
        final opt = line.substring('#EXTVLCOPT:'.length).trim();
        final eq = opt.indexOf('=');
        if (eq > 0) {
          final k = opt.substring(0, eq).trim().toLowerCase();
          final v = opt.substring(eq + 1).trim();
          if (k == 'http-user-agent') {
            pendingHeaders['User-Agent'] = v;
          } else if (k == 'http-referrer') {
            pendingHeaders['Referer'] = v;
          }
        }
        continue;
      }

      if (line.startsWith('#EXTHTTP:')) {
        try {
          final parsed = jsonDecode(line.substring('#EXTHTTP:'.length).trim());
          if (parsed is Map) {
            parsed.forEach((k, v) {
              pendingHeaders[k.toString()] = (v ?? '').toString();
            });
          }
        } catch (_) {
          // Ignore malformed EXTHTTP.
        }
        continue;
      }

      if (line.startsWith('#')) continue;

      // Stream URL line.
      final streamUrl = _cleanStreamUrl(line);
      if (streamUrl.isEmpty) continue;
      final channelName = (pendingName ?? '').trim().isNotEmpty
          ? pendingName!.trim()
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
        headers: Map<String, String>.from(pendingHeaders),
      );

      pendingName = null;
      pendingLogo = '';
      pendingEpgId = '';
      pendingHeaders = <String, String>{};
    }

    return LivePlaylistData(
      groups: groups.values.map((b) => b.build()).toList(),
      tvgUrl: tvgUrl,
    );
  }

  List<LiveGroup> parseGenreTxt(String content) {
    final groups = <String, _GroupBuilder>{};
    final lines = const LineSplitter().convert(content);
    var currentGroup = '默认分组';

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) {
        continue;
      }

      if (_genreMarkerRegex.hasMatch(line)) {
        final name = line.replaceFirst(_genreMarkerRegex, '').trim();
        if (name.isNotEmpty) {
          currentGroup = name;
          groups.putIfAbsent(currentGroup, () => _GroupBuilder(currentGroup));
        }
        continue;
      }

      final commaIdx = line.indexOf(',');
      if (commaIdx <= 0) continue;

      final channelName = line.substring(0, commaIdx).trim();
      final urlPart = line.substring(commaIdx + 1).trim();
      if (channelName.isEmpty || urlPart.isEmpty) continue;

      final groupBuilder = groups.putIfAbsent(
        currentGroup,
        () => _GroupBuilder(currentGroup),
      );

      // TVBox txt supports multiple backup URLs separated by `#` on the same line.
      for (final candidate in urlPart.split('#')) {
        final cleaned = _cleanStreamUrl(candidate);
        if (cleaned.isNotEmpty) {
          groupBuilder.addChannel(name: channelName, url: cleaned);
        }
      }
    }

    return groups.values
        .map((b) => b.build())
        .where((g) => g.channels.isNotEmpty)
        .toList();
  }

  static String _cleanStreamUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    // Strip optional TVBox `$label` display suffix on stream URLs.
    final dollarIdx = s.indexOf(r'$');
    if (dollarIdx > 0) {
      s = s.substring(0, dollarIdx).trim();
    }
    return s;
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
          if (best == null || (r.ok && !best.ok) || (r.ok && best.ok && r.latencyMs < best.latencyMs)) {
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
      } catch (e) {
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
  }) {
    final builder = _channels.putIfAbsent(
      name,
      () => _ChannelBuilder(name: name, groupName: this.name),
    );
    builder.addUrl(url);
    if (builder.logoUrl.isEmpty && logoUrl.isNotEmpty) {
      builder.logoUrl = logoUrl;
    }
    if (builder.epgId.isEmpty && epgId.isNotEmpty) {
      builder.epgId = epgId;
    }
    if (builder.headers.isEmpty && headers.isNotEmpty) {
      builder.headers.addAll(headers);
    }
  }

  LiveGroup build() {
    return LiveGroup(
      name: name,
      channels: _channels.values.map((c) => c.build()).toList(),
    );
  }
}

class _ChannelBuilder {
  _ChannelBuilder({required this.name, required this.groupName});

  final String name;
  final String groupName;
  final List<String> urls = [];
  String logoUrl = '';
  String epgId = '';
  final Map<String, String> headers = {};

  void addUrl(String url) {
    if (url.isNotEmpty && !urls.contains(url)) {
      urls.add(url);
    }
  }

  LiveChannel build() {
    return LiveChannel(
      name: name,
      urls: List<String>.unmodifiable(urls),
      logoUrl: logoUrl,
      groupName: groupName,
      epgId: epgId,
      headers: Map<String, String>.unmodifiable(headers),
    );
  }
}
