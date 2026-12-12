import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import '../models/vod_item.dart';
import 'download_manager.dart';

/// Live decoder, color, and buffer telemetry snapshot polled from `libmpv` for
/// the "Stats for Nerds" HUD overlay.
class PlayerTechStats {
  const PlayerTechStats({
    this.videoCodec = '',
    this.audioCodec = '',
    this.videoBitrateBps = 0,
    this.audioBitrateBps = 0,
    this.fps = 0.0,
    this.droppedFrames = 0,
    this.hwdec = '',
    this.width = 0,
    this.height = 0,
    this.colormatrix = '',
    this.primaries = '',
    this.sigPeak = 0.0,
    this.demuxerCacheDurationSec = 0.0,
    this.cacheSpeedBps = 0.0,
    this.proxySpeedBps = 0.0,
  });

  static const PlayerTechStats empty = PlayerTechStats();

  final String videoCodec;
  final String audioCodec;
  final int videoBitrateBps;
  final int audioBitrateBps;
  final double fps;
  final int droppedFrames;
  final String hwdec;
  final int width;
  final int height;
  final String colormatrix;
  final String primaries;
  final double sigPeak;
  final double demuxerCacheDurationSec;
  final double cacheSpeedBps;
  final double proxySpeedBps;

  bool get hasResolution => width > 0 && height > 0;

  String get resolutionLabel => hasResolution ? '${width}x$height' : '—';

  String get videoBitrateLabel => _formatBitrate(videoBitrateBps);

  String get audioBitrateLabel => _formatBitrate(audioBitrateBps);

  String get fpsLabel => fps > 0 ? '${fps.toStringAsFixed(2)} fps' : '—';

  String get hwdecLabel =>
      hwdec.trim().isEmpty || hwdec.trim().toLowerCase() == 'no'
          ? '软解 (SW)'
          : hwdec.trim();

  bool get isHdr {
    final p = primaries.toLowerCase();
    final m = colormatrix.toLowerCase();
    return sigPeak > 1.05 ||
        p.contains('bt.2020') ||
        m.contains('bt.2020') ||
        m.contains('dolby');
  }

  String get colorInfoLabel {
    final parts = <String>[
      if (colormatrix.isNotEmpty) colormatrix,
      if (primaries.isNotEmpty) primaries,
      if (sigPeak > 1.05) 'HDR (${sigPeak.toStringAsFixed(1)}x)',
    ];
    return parts.isEmpty ? 'SDR' : parts.join(' / ');
  }

  String get cacheDurationLabel =>
      '${demuxerCacheDurationSec.toStringAsFixed(1)}s';

  String get cacheSpeedLabel => cacheSpeedBps > 0
      ? '${DownloadManager.formatBytes(cacheSpeedBps.round())}/s'
      : '—';

  String get proxySpeedLabel => proxySpeedBps > 0
      ? '${DownloadManager.formatBytes(proxySpeedBps.round())}/s'
      : '';

  /// Builds a [PlayerTechStats] snapshot from raw `libmpv` property strings.
  factory PlayerTechStats.fromPropertyMap(
    Map<String, String> props, {
    double proxySpeedBps = 0.0,
  }) {
    String clean(String key) {
      final v = (props[key] ?? '').trim();
      if (v.isEmpty || v == 'unavailable' || v == 'null' || v == 'nil') {
        return '';
      }
      return v;
    }

    int parseInt(String key) =>
        (double.tryParse(clean(key)) ?? 0.0).round().clamp(0, 1 << 62);

    double parseDouble(String key) {
      final v = double.tryParse(clean(key)) ?? 0.0;
      return v.isFinite && v > 0 ? v : 0.0;
    }

    final vfFps = parseDouble('estimated-vf-fps');
    final containerFps = parseDouble('container-fps');
    final resolvedFps = vfFps > 0 ? vfFps : containerFps;

    return PlayerTechStats(
      videoCodec: clean('video-codec'),
      audioCodec: clean('audio-codec'),
      videoBitrateBps: parseInt('video-bitrate'),
      audioBitrateBps: parseInt('audio-bitrate'),
      fps: resolvedFps,
      droppedFrames: parseInt('frame-drop-count'),
      hwdec: clean('hwdec-current'),
      width: parseInt('video-params/w'),
      height: parseInt('video-params/h'),
      colormatrix: clean('video-params/colormatrix'),
      primaries: clean('video-params/primaries'),
      sigPeak: parseDouble('video-params/sig-peak'),
      demuxerCacheDurationSec: parseDouble('demuxer-cache-duration'),
      cacheSpeedBps: parseDouble('cache-speed'),
      proxySpeedBps: proxySpeedBps > 0 ? proxySpeedBps : 0.0,
    );
  }

  static String _formatBitrate(int bps) {
    if (bps <= 0) return '—';
    final kbps = bps / 1000.0;
    if (kbps >= 1000.0) {
      return '${(kbps / 1000.0).toStringAsFixed(2)} Mbps';
    }
    return '${kbps.toStringAsFixed(0)} kbps';
  }
}

/// Chapter marker parsed from `libmpv`'s `chapter-list` property (MKV / MP4).
class PlayerChapter {
  const PlayerChapter({
    required this.index,
    required this.title,
    required this.start,
    this.end,
  });

  final int index;
  final String title;
  final Duration start;
  final Duration? end;

  double get startSeconds => start.inMilliseconds / 1000.0;

  String get formattedStart => formatDurationClock(start);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is PlayerChapter &&
            other.index == index &&
            other.title == title &&
            other.start == start &&
            other.end == end);
  }

  @override
  int get hashCode => Object.hash(index, title, start, end);
}

/// Allowed FFmpeg / `libmpv` protocols passed to `media_kit`'s
/// `PlayerConfiguration.protocolWhitelist`.
///
/// Includes `'httpproxy'` alongside `media_kit`'s default protocol list so
/// `libavformat`'s HLS demuxer can open `#EXT-X-KEY:METHOD=AES-128` keys,
/// sub-playlists, and encrypted `crypto+https://` segments when desktop
/// `HTTP_PROXY` / `HTTPS_PROXY` environment variables are set (instead of
/// failing `avformat_open_input()` with `Protocol 'httpproxy' not on whitelist`
/// and falling back to plain playlist parsing -> `Failed to recognize file format`).
const List<String> kMpvProtocolWhitelist = [
  'udp',
  'rtp',
  'tcp',
  'tls',
  'data',
  'file',
  'http',
  'https',
  'httpproxy',
  'crypto',
];

/// Default FFmpeg HTTP stream options passed to `libmpv`'s `stream-lavf-o`.
///
/// Intentionally omits `reconnect_streamed=1`, which causes FFmpeg 6.x to enter
/// an EOF reconnect loop on `Transfer-Encoding: chunked` HLS sub-playlists
/// served without `Content-Length` (e.g. 360高清 Express/nginx origins).
const String kMpvStreamLavfOptions = 'reconnect=1,reconnect_delay_max=5';

/// Property keys queried by [collectMpvStats].
const List<String> kMpvTechStatProperties = [
  'video-codec',
  'audio-codec',
  'video-bitrate',
  'audio-bitrate',
  'estimated-vf-fps',
  'container-fps',
  'frame-drop-count',
  'hwdec-current',
  'video-params/w',
  'video-params/h',
  'video-params/colormatrix',
  'video-params/primaries',
  'video-params/sig-peak',
  'demuxer-cache-duration',
  'cache-speed',
];

/// Collects live decoder / color / buffer telemetry from [platform].
/// Individual unreadable properties are ignored safely so it never throws.
Future<PlayerTechStats> collectMpvStats(
  NativePlayer platform, {
  double proxySpeedBps = 0.0,
}) async {
  final map = <String, String>{};
  await Future.wait(
    kMpvTechStatProperties.map((prop) async {
      try {
        map[prop] = await platform.getProperty(prop);
      } catch (_) {
        map[prop] = '';
      }
    }),
  );
  return PlayerTechStats.fromPropertyMap(map, proxySpeedBps: proxySpeedBps);
}

/// Lightweight live-stream video resolution & frame-rate snapshot read from
/// `libmpv` (`estimated-vf-fps` with `container-fps` fallback, plus optional
/// `video-params/w` & `video-params/h` fallback).
Future<({int width, int height, double fps})> collectLiveStreamMetrics(
  NativePlayer platform, {
  bool includeDimensions = true,
}) async {
  Future<String> readProp(String prop) async {
    try {
      final raw = (await platform.getProperty(prop)).trim();
      if (raw.isEmpty || raw == 'unavailable' || raw == 'null' || raw == 'nil') {
        return '';
      }
      return raw;
    } catch (_) {
      return '';
    }
  }

  final props = <String>[
    'estimated-vf-fps',
    'container-fps',
    if (includeDimensions) 'video-params/w',
    if (includeDimensions) 'video-params/h',
  ];
  final values = await Future.wait(props.map(readProp));

  double parseFps(String raw) {
    final v = double.tryParse(raw) ?? 0.0;
    return v.isFinite && v > 0.5 && v <= 240.0 ? v : 0.0;
  }

  int parseDim(String raw) {
    final v = (double.tryParse(raw) ?? 0.0).round();
    return v > 0 ? v : 0;
  }

  final vfFps = parseFps(values[0]);
  final containerFps = parseFps(values[1]);
  final w = includeDimensions ? parseDim(values[2]) : 0;
  final h = includeDimensions ? parseDim(values[3]) : 0;

  return (
    width: w,
    height: h,
    fps: vfFps > 0 ? vfFps : containerFps,
  );
}

/// Reads and parses MKV / MP4 chapters directly from [platform]'s `chapter-list`.
Future<List<PlayerChapter>> readMpvChapters(NativePlayer platform) async {
  try {
    final raw = await platform.getProperty('chapter-list');
    return parseMpvChapters(raw);
  } catch (_) {
    return const [];
  }
}

/// Parses `libmpv`'s `chapter-list` (either a JSON string or a decoded [List])
/// into sorted [PlayerChapter] markers with inferred `end` boundaries.
List<PlayerChapter> parseMpvChapters(dynamic raw) {
  if (raw == null) return const [];
  dynamic decoded = raw;
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return const [];
    }
  }
  if (decoded is! List) return const [];

  final parsed = <({String title, int startMs})>[];
  for (var i = 0; i < decoded.length; i++) {
    final item = decoded[i];
    if (item is! Map) continue;
    final rawTime = item['time'];
    final timeSec = rawTime is num
        ? rawTime.toDouble()
        : double.tryParse(rawTime?.toString() ?? '');
    if (timeSec == null || !timeSec.isFinite || timeSec < 0) continue;
    final rawTitle = (item['title'] ?? '').toString().trim();
    parsed.add((
      title: rawTitle.isNotEmpty ? rawTitle : '第 ${parsed.length + 1} 章',
      startMs: (timeSec * 1000).round(),
    ));
  }

  if (parsed.isEmpty) return const [];
  parsed.sort((a, b) => a.startMs.compareTo(b.startMs));

  final out = <PlayerChapter>[];
  for (var i = 0; i < parsed.length; i++) {
    final cur = parsed[i];
    final nextEnd = i + 1 < parsed.length
        ? Duration(milliseconds: parsed[i + 1].startMs)
        : null;
    out.add(
      PlayerChapter(
        index: i,
        title: cur.title,
        start: Duration(milliseconds: cur.startMs),
        end: nextEnd,
      ),
    );
  }
  return List<PlayerChapter>.unmodifiable(out);
}

/// Captures a PNG screenshot from [platform] into the user's Pictures /
/// Downloads / Documents / AppSupport screenshots folder and returns the saved
/// file path, or `null` if no video frame could be captured.
Future<String?> captureMpvScreenshot(
  NativePlayer platform, {
  bool includeSubtitles = true,
  Directory? directoryOverride,
  String fileNamePrefix = 'kineo_shot',
}) async {
  final dir = await _resolveCaptureDirectory(directoryOverride);
  final stamp = _formatTimestamp(DateTime.now());
  final target = File(
    '${dir.path}${Platform.pathSeparator}${fileNamePrefix}_$stamp.png',
  );

  Uint8List? pngBytes;
  try {
    pngBytes = await platform.screenshot(
      format: 'image/png',
      includeLibassSubtitles: includeSubtitles,
    );
  } catch (_) {
    pngBytes = null;
  }

  if (pngBytes != null && pngBytes.isNotEmpty) {
    await target.writeAsBytes(pngBytes, flush: true);
    return target.path;
  }

  // Fallback to mpv's built-in `screenshot-to-file` command.
  try {
    await platform.command([
      'screenshot-to-file',
      target.path,
      includeSubtitles ? 'subtitles' : 'video',
    ]);
    if (target.existsSync() && target.lengthSync() > 0) {
      return target.path;
    }
  } catch (_) {}

  return null;
}

/// Captures a short burst of video frames from [platform].
///
/// - When `ffmpeg` is available on the host PATH (desktop), stitches the burst
///   into an animated `.gif` (palette-optimized 480px wide) and returns the
///   saved `.gif` path.
/// - Otherwise cleanly saves a shareable highlight `.png` frame from the burst
///   and returns its path (never throwing if `ffmpeg` is unavailable).
Future<String?> captureMpvGifBurst(
  NativePlayer platform, {
  int frameCount = 6,
  Duration frameInterval = const Duration(milliseconds: 220),
  bool includeSubtitles = false,
  Directory? directoryOverride,
  String fileNamePrefix = 'kineo_burst',
}) async {
  final count = frameCount.clamp(2, 20);
  final outDir = await _resolveCaptureDirectory(directoryOverride);
  final stamp = _formatTimestamp(DateTime.now());
  final tempDir = await Directory.systemTemp.createTemp('kineo_gif_$stamp');
  final capturedFrames = <File>[];

  try {
    for (var i = 0; i < count; i++) {
      final frameFile = File(
        '${tempDir.path}${Platform.pathSeparator}frame_${i.toString().padLeft(2, '0')}.png',
      );
      Uint8List? bytes;
      try {
        bytes = await platform.screenshot(
          format: 'image/png',
          includeLibassSubtitles: includeSubtitles,
        );
      } catch (_) {
        bytes = null;
      }

      if (bytes != null && bytes.isNotEmpty) {
        await frameFile.writeAsBytes(bytes, flush: true);
        capturedFrames.add(frameFile);
      } else {
        try {
          await platform.command([
            'screenshot-to-file',
            frameFile.path,
            includeSubtitles ? 'subtitles' : 'video',
          ]);
          if (frameFile.existsSync() && frameFile.lengthSync() > 0) {
            capturedFrames.add(frameFile);
          }
        } catch (_) {}
      }

      if (i + 1 < count && frameInterval > Duration.zero) {
        await Future<void>.delayed(frameInterval);
      }
    }

    if (capturedFrames.isEmpty) return null;

    // Attempt animated GIF synthesis via system `ffmpeg` when available.
    if (capturedFrames.length >= 2) {
      final ffmpeg = await _findFfmpegBinary();
      if (ffmpeg != null) {
        final fps = (1000 / frameInterval.inMilliseconds.clamp(50, 2000))
            .clamp(2.0, 15.0);
        final gifOut = File(
          '${outDir.path}${Platform.pathSeparator}${fileNamePrefix}_$stamp.gif',
        );
        final inputPattern =
            '${tempDir.path}${Platform.pathSeparator}frame_%02d.png';
        final result = await Process.run(
          ffmpeg,
          [
            '-y',
            '-framerate',
            fps.toStringAsFixed(2),
            '-i',
            inputPattern,
            '-vf',
            'scale=480:-1:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse',
            gifOut.path,
          ],
        ).timeout(const Duration(seconds: 15));
        if (result.exitCode == 0 &&
            gifOut.existsSync() &&
            gifOut.lengthSync() > 0) {
          return gifOut.path;
        }
      }
    }

    // Graceful fallback: persist middle frame as a shareable PNG image.
    final chosen = capturedFrames[capturedFrames.length ~/ 2];
    final pngOut = File(
      '${outDir.path}${Platform.pathSeparator}${fileNamePrefix}_$stamp.png',
    );
    await chosen.copy(pngOut.path);
    return pngOut.path;
  } finally {
    try {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

/// Builds a playable [VodItem] from a local video file path (e.g. picked via
/// `file_picker` or opened from the offline cache tab) so `PlayerPage.vod`
/// can play it seamlessly without any remote site lookup.
VodItem buildLocalFileVodItem(
  String filePath, {
  String? title,
  String? posterUrl,
}) {
  var normalized = filePath.trim();
  if (normalized.isEmpty) {
    throw const FormatException('本地视频路径不能为空');
  }
  final parsedUri = Uri.tryParse(normalized);
  if (parsedUri != null && parsedUri.scheme == 'file') {
    normalized = parsedUri.toFilePath();
  }

  final fileName = _baseName(normalized);
  final dot = fileName.lastIndexOf('.');
  final stem = (dot > 0 ? fileName.substring(0, dot) : fileName).trim();
  final ext = (dot > 0 && dot < fileName.length - 1)
      ? fileName.substring(dot + 1).toUpperCase()
      : '';
  final displayTitle = (title != null && title.trim().isNotEmpty)
      ? title.trim()
      : (stem.isNotEmpty ? stem : '本地视频');

  return VodItem(
    id: 'local_${_fnv1a64Hex(normalized)}',
    siteKey: 'local_file',
    siteName: '本地视频',
    title: displayTitle,
    posterUrl: (posterUrl ?? '').trim(),
    remarks: ext.isNotEmpty ? '本地 $ext' : '本地文件',
    playSources: [
      PlaySource(
        name: '本地文件',
        episodes: [
          PlayEpisode(
            name: displayTitle,
            url: normalized,
          ),
        ],
      ),
    ],
  );
}

/// Builds a playable [VodItem] from any direct stream URL (`http://`,
/// `https://`, `rtsp://`, `rtmp://`, `.m3u8`, `.mp4`, `.mkv`, etc.) so
/// `PlayerPage.vod` plays it seamlessly.
VodItem buildDirectUrlVodItem(
  String url, {
  String? title,
  String? posterUrl,
}) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  const supportedSchemes = {'http', 'https', 'rtsp', 'rtmp', 'mms', 'udp', 'rtp'};
  if (trimmed.isEmpty ||
      uri == null ||
      !supportedSchemes.contains(uri.scheme.toLowerCase()) ||
      uri.host.isEmpty) {
    throw const FormatException('请输入有效的网络流媒体地址 (http/https/rtsp/rtmp)');
  }

  final inferredTitle = _inferTitleFromUrl(uri);
  final displayTitle = (title != null && title.trim().isNotEmpty)
      ? title.trim()
      : inferredTitle;
  final streamTag = _inferStreamTag(uri);

  return VodItem(
    id: 'direct_${_fnv1a64Hex(trimmed)}',
    siteKey: 'direct_url',
    siteName: '网络直链',
    title: displayTitle,
    posterUrl: (posterUrl ?? '').trim(),
    remarks: streamTag,
    playSources: [
      PlaySource(
        name: '直链播放',
        episodes: [
          PlayEpisode(
            name: displayTitle,
            url: trimmed,
          ),
        ],
      ),
    ],
  );
}

/// Formats a [Duration] as `HH:MM:SS` (when >= 1 hour) or `MM:SS`.
String formatDurationClock(Duration duration) {
  final totalSec = duration.isNegative ? 0 : duration.inSeconds;
  final h = totalSec ~/ 3600;
  final m = (totalSec % 3600) ~/ 60;
  final s = totalSec % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (h > 0) return '${two(h)}:${two(m)}:${two(s)}';
  return '${two(m)}:${two(s)}';
}

/// Namespace facade exposing all top-level helpers in `player_utils.dart` as
/// static methods as well.
abstract final class PlayerUtils {
  static Future<PlayerTechStats> collectStats(
    NativePlayer platform, {
    double proxySpeedBps = 0.0,
  }) =>
      collectMpvStats(platform, proxySpeedBps: proxySpeedBps);

  static List<PlayerChapter> parseChapters(dynamic raw) =>
      parseMpvChapters(raw);

  static Future<List<PlayerChapter>> readChapters(NativePlayer platform) =>
      readMpvChapters(platform);

  static Future<String?> captureScreenshot(
    NativePlayer platform, {
    bool includeSubtitles = true,
    Directory? directoryOverride,
    String fileNamePrefix = 'kineo_shot',
  }) =>
      captureMpvScreenshot(
        platform,
        includeSubtitles: includeSubtitles,
        directoryOverride: directoryOverride,
        fileNamePrefix: fileNamePrefix,
      );

  static Future<String?> captureGifBurst(
    NativePlayer platform, {
    int frameCount = 6,
    Duration frameInterval = const Duration(milliseconds: 220),
    bool includeSubtitles = false,
    Directory? directoryOverride,
    String fileNamePrefix = 'kineo_burst',
  }) =>
      captureMpvGifBurst(
        platform,
        frameCount: frameCount,
        frameInterval: frameInterval,
        includeSubtitles: includeSubtitles,
        directoryOverride: directoryOverride,
        fileNamePrefix: fileNamePrefix,
      );

  static VodItem buildLocalFileVod(
    String filePath, {
    String? title,
    String? posterUrl,
  }) =>
      buildLocalFileVodItem(filePath, title: title, posterUrl: posterUrl);

  static VodItem buildDirectUrlVod(
    String url, {
    String? title,
    String? posterUrl,
  }) =>
      buildDirectUrlVodItem(url, title: title, posterUrl: posterUrl);
}

// -----------------------------------------------------------------------------
// Private Helpers
// -----------------------------------------------------------------------------

Future<Directory> _resolveCaptureDirectory(Directory? override) async {
  if (override != null) {
    if (!override.existsSync()) {
      override.createSync(recursive: true);
    }
    return override;
  }

  final candidates = <Directory>[];
  try {
    final dl = await getDownloadsDirectory();
    if (dl != null) {
      candidates.add(Directory('${dl.path}${Platform.pathSeparator}Kineo'));
    }
  } catch (_) {}

  try {
    final docs = await getApplicationDocumentsDirectory();
    candidates.add(
      Directory('${docs.path}${Platform.pathSeparator}KineoScreenshots'),
    );
  } catch (_) {}

  try {
    final support = await getApplicationSupportDirectory();
    candidates.add(
      Directory('${support.path}${Platform.pathSeparator}screenshots'),
    );
  } catch (_) {}

  candidates.add(
    Directory('${Directory.systemTemp.path}${Platform.pathSeparator}kineo_shots'),
  );

  for (final dir in candidates) {
    try {
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return dir;
    } catch (_) {}
  }

  return Directory.systemTemp;
}

Future<String?> _findFfmpegBinary() async {
  if (Platform.isAndroid || Platform.isIOS) return null;
  final candidates = Platform.isWindows ? ['ffmpeg.exe'] : ['ffmpeg'];
  for (final cmd in candidates) {
    try {
      final res = await Process.run(cmd, const ['-version'])
          .timeout(const Duration(seconds: 2));
      if (res.exitCode == 0) return cmd;
    } catch (_) {}
  }
  return null;
}

String _formatTimestamp(DateTime dt) {
  final local = dt.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}${two(local.month)}${two(local.day)}_'
      '${two(local.hour)}${two(local.minute)}${two(local.second)}';
}

String _baseName(String path) {
  final sep = path.lastIndexOf(RegExp(r'[/\\]'));
  return sep >= 0 ? path.substring(sep + 1) : path;
}

String _inferTitleFromUrl(Uri uri) {
  for (var i = uri.pathSegments.length - 1; i >= 0; i--) {
    final seg = Uri.decodeComponent(uri.pathSegments[i]).trim();
    if (seg.isEmpty) continue;
    final lower = seg.toLowerCase();
    if (lower == 'index.m3u8' || lower == 'playlist.m3u8' || lower == 'master.m3u8') {
      continue;
    }
    final dot = seg.lastIndexOf('.');
    final stem = dot > 0 ? seg.substring(0, dot) : seg;
    if (stem.trim().isNotEmpty) return stem.trim();
  }
  return uri.host.isNotEmpty ? uri.host : '网络直链';
}

String _inferStreamTag(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'rtsp') return 'RTSP';
  if (scheme == 'rtmp') return 'RTMP';
  final path = uri.path.toLowerCase();
  if (path.endsWith('.m3u8')) return 'HLS';
  if (path.endsWith('.mpd')) return 'DASH';
  if (path.endsWith('.mkv')) return 'MKV';
  if (path.endsWith('.mp4')) return 'MP4';
  if (path.endsWith('.ts')) return 'TS';
  if (path.endsWith('.flv')) return 'FLV';
  return '网络直链';
}

String _fnv1a64Hex(String input) {
  var hash = 0xcbf29ce484222325;
  for (final unit in utf8.encode(input)) {
    hash ^= unit;
    hash = (hash * 0x100000001b3) & 0x7FFFFFFFFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}
