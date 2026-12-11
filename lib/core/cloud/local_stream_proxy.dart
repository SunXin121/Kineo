import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../player/m3u8_ad_filter.dart';
import '../utils/doh_resolver.dart';
import '../utils/http_client.dart' as kineo_http;

/// Live telemetry snapshot for a registered [LocalStreamProxy] stream.
class ProxyStreamStats {
  const ProxyStreamStats({
    required this.bytesPerSecond,
    required this.activeWorkers,
    required this.bufferedBytes,
    required this.totalBytes,
    this.strippedPrefixBytes = 0,
    this.doviProfile,
    this.container,
  });

  final double bytesPerSecond;
  final int activeWorkers;
  final int bufferedBytes;
  final int totalBytes;
  final int strippedPrefixBytes;
  final int? doviProfile;
  final String? container;

  static const ProxyStreamStats empty = ProxyStreamStats(
    bytesPerSecond: 0,
    activeWorkers: 0,
    bufferedBytes: 0,
    totalBytes: 0,
  );
}

/// Detected container format and optional camouflage prefix offset.
class DetectedMediaContainer {
  const DetectedMediaContainer({
    required this.headerOffset,
    required this.contentType,
  });

  /// Byte offset where the real video container begins (0 for normal files,
  /// e.g. 8 for 8-byte PNG-camouflaged Matroska/MP4 cloud-drive files).
  final int headerOffset;

  /// Canonical MIME type for the detected container (`video/x-matroska`, etc.).
  final String? contentType;
}

/// Cross-platform pure-Dart `dart:io` loopback HTTP proxy (`127.0.0.1:0`) that
/// accelerates single-connection rate-limited cloud direct links (Quark / UC 4K
/// MKV/MP4) using 8-way concurrent HTTP `Range` sliding-window prefetching.
///
/// Key guarantees:
/// - Listens strictly on `127.0.0.1` (never exposed to LAN).
/// - 512 KB first-chunk sprint for <1s time-to-first-frame, followed by 2 MB
///   parallel chunks across up to 8 concurrent connections.
/// - Automatic camouflage-header stripping: transparently detects and skips
///   fake PNG/GIF/JPEG/BMP prefixes prepended to Quark/UC 4K MKV/MP4 files so
///   `libmpv` sees a pure container at virtual byte 0 with exact seek offsets.
/// - Strict validation & adaptive concurrency backoff: rejects non-200/206 or
///   `text/*` / `application/json` risk-control error payloads, halves
///   concurrency (8 -> 4 -> 2 -> 1) on 403/429/503 with exponential backoff,
///   and never commits `200/206` headers until chunk 0 is verified.
/// - Dual concurrent Range tolerance: allows simultaneous header + EOF
///   `moov`/`Cues` probes without mutual cancellation or chunk mix-up.
/// - Strict sliding-window memory ceiling (<= 24 MB, max 10 buffered chunks).
class LocalStreamProxy {
  LocalStreamProxy({
    this.firstChunkSize = defaultFirstChunkSize,
    this.chunkSize = defaultChunkSize,
    this.maxConcurrency = defaultMaxConcurrency,
    this.multiMirrorConcurrency = defaultMultiMirrorConcurrency,
    this.maxBufferedChunks = defaultMaxBufferedChunks,
    this.maxMemoryBytes = defaultMaxMemoryBytes,
    this.maxRedirects = 6,
    this.maxChunkRetries = 4,
    this.connectTimeout = const Duration(seconds: 12),
    this.chunkTimeout = const Duration(seconds: 25),
    this.probeReadBytes = defaultProbeReadBytes,
    DohResolver? dohResolver,
  })  : dohResolver = dohResolver ?? DohResolver(),
        assert(firstChunkSize > 0),
        assert(chunkSize > 0),
        assert(maxConcurrency > 0),
        assert(multiMirrorConcurrency > 0),
        assert(maxBufferedChunks > 0),
        assert(maxMemoryBytes > 0),
        assert(probeReadBytes > 0);

  static const int defaultFirstChunkSize = 512 * 1024; // 512 KB first-frame sprint
  static const int defaultChunkSize = 1 * 1024 * 1024; // 1 MB per concurrent piece
  static const int defaultMaxConcurrency = 8; // 8 parallel TCP connections (single host)
  static const int defaultMultiMirrorConcurrency = 16; // 16 parallel across CDN mirrors
  static const int defaultMaxBufferedChunks = 20; // ~20 MB forward window
  static const int defaultMaxMemoryBytes = 32 * 1024 * 1024; // 32 MB hard cap
  static const int defaultProbeReadBytes = 64 * 1024; // 64 KB initial probe + camouflage scan

  static const Set<String> _knownVideoExtensions = {
    'mkv',
    'mp4',
    'mov',
    'ts',
    'm2ts',
    'avi',
    'flv',
    'm4v',
    'webm',
  };

  static const Set<String> _knownMp4Brands = {
    'isom',
    'iso2',
    'iso3',
    'iso4',
    'iso5',
    'iso6',
    'mp41',
    'mp42',
    'avc1',
    'hev1',
    'hvc1',
    'M4V ',
    'M4A ',
    'qt  ',
    'MSNV',
    'dash',
    '3gp4',
    '3gp5',
    'f4v ',
    'dby1',
  };

  static final RegExp _m3u8UriAttrRegex = RegExp(r'URI="([^"]+)"');
  static final RegExp _contentRangeTotalRegex =
      RegExp(r'bytes\s+\d+-\d+/(\d+)', caseSensitive: false);
  static final RegExp _contentRangeStartRegex =
      RegExp(r'bytes\s+(\d+)-\d+/(?:\d+|\*)', caseSensitive: false);
  static final RegExp _byteRangeRegex =
      RegExp(r'bytes\s*=\s*(\d*)\s*-\s*(\d*)', caseSensitive: false);

  static const int _passthroughFlushThresholdBytes = 256 * 1024;
  static const int _maxCachedVodPlaylistsPerStream = 16;
  static const int _maxCachedVodPlaylistBytesPerStream = 2 * 1024 * 1024;
  static const int _vodPlaylistCacheTtlMs = 60 * 1000;
  static const int _maxCachedHlsKeysPerStream = 32;
  static const int _maxCacheableHlsKeyBytes = 4096;
  static const int _hlsKeyCacheTtlMs = 5 * 60 * 1000;

  final int firstChunkSize;
  final int chunkSize;
  final int maxConcurrency;
  final int multiMirrorConcurrency;
  final int maxBufferedChunks;
  final int maxMemoryBytes;
  final int maxRedirects;
  final int maxChunkRetries;
  final Duration connectTimeout;
  final Duration chunkTimeout;
  final int probeReadBytes;
  final DohResolver dohResolver;

  final Random _random = Random.secure();
  final Map<String, _RegisteredStream> _streams = {};

  HttpServer? _server;
  Future<HttpServer>? _startFuture;
  HttpClient? _client;
  bool _disposed = false;

  int _currentBufferedBytes = 0;
  int _peakBufferedBytes = 0;

  bool get isRunning => _server != null && !_disposed;
  int? get port => _server?.port;
  int get currentBufferedBytes => _currentBufferedBytes;
  int get peakBufferedBytes => _peakBufferedBytes;

  /// Returns true when [url] points to an HLS / DASH playlist (including
  /// Baidu Netdisk `/api/streaming?...&type=M3U8_*`) that should never be
  /// split into fixed byte-range segments.
  static bool isPlaylistUrl(String url) {
    final uri = Uri.tryParse(url);
    final path = (uri?.path ?? url).toLowerCase();
    if (path.endsWith('.m3u8') || path.endsWith('.mpd')) return true;
    if (path.contains('/api/streaming') &&
        url.toLowerCase().contains('m3u8')) {
      return true;
    }
    return false;
  }

  /// Extracts the registered stream token from a proxy URL generated by
  /// [registerStream], supporting `/s/<token>`, `/s/<token>/media.<ext>`,
  /// `/stream.mp4?token=<token>`, `/hls.m3u8?token=<token>`, and
  /// `/hls/seg?token=<token>`.
  static String? tokenFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    if (uri.host != '127.0.0.1' && uri.host != 'localhost') return null;
    final segs = uri.pathSegments;
    if (segs.length == 1 &&
        (segs[0] == 'stream.mp4' || segs[0] == 'hls.m3u8')) {
      final qp = (uri.queryParameters['token'] ?? '').trim();
      return qp.isEmpty ? null : qp;
    }
    if (segs.length == 2 && segs[0] == 'hls' && segs[1] == 'seg') {
      final qp = (uri.queryParameters['token'] ?? '').trim();
      return qp.isEmpty ? null : qp;
    }
    if (segs.length >= 2 && segs.length <= 3 && segs[0] == 's') {
      final token = segs[1].trim();
      return token.isEmpty ? null : token;
    }
    return null;
  }

  /// Rewrites an HLS playlist (master or media) so every sub-playlist (and when
  /// [proxySegments] is true, every TS/fMP4 segment, `#EXT-X-KEY`, `#EXT-X-MAP`,
  /// `#EXT-X-PART`, and `#EXT-X-PRELOAD-HINT` URI) is proxied through this local
  /// loopback server (`/hls.m3u8` / `/hls/seg`) with upstream Cookie/UA/Referer.
  /// When [adFilterConfig] is provided and enabled, runs the full [M3u8AdFilter]
  /// engine on media playlists prior to URI rewriting.
  static String rewriteM3u8Playlist(
    String content,
    Uri baseUri, {
    required String token,
    required int port,
    M3u8AdFilterConfig? adFilterConfig,
    bool proxySegments = true,
  }) {
    final effectiveConfig = adFilterConfig ?? M3u8AdFilterConfig.defaults;
    final filteredContent = effectiveConfig.enabled
        ? M3u8AdFilter.filter(
            content,
            config: effectiveConfig,
            baseUri: baseUri,
          ).filtered
        : (content.contains('\r') ? content.replaceAll('\r\n', '\n') : content);

    final encodedToken = Uri.encodeQueryComponent(token);
    final m3u8Prefix = 'http://127.0.0.1:$port/hls.m3u8?token=$encodedToken&u=';
    final segPrefix = 'http://127.0.0.1:$port/hls/seg?token=$encodedToken&u=';

    // Precompute fast RFC 3986 origin + directory base for common relative refs
    // to avoid thousands of `baseUri.resolve(...)` + `Uri` object allocations.
    final canFastResolve = baseUri.hasScheme &&
        baseUri.hasAuthority &&
        !baseUri.hasFragment &&
        (baseUri.scheme == 'http' || baseUri.scheme == 'https');
    final baseOrigin =
        canFastResolve ? '${baseUri.scheme}://${baseUri.authority}' : '';
    final String baseDirUrl;
    if (canFastResolve) {
      final p = baseUri.path;
      final slash = p.lastIndexOf('/');
      final dir = slash >= 0 ? p.substring(0, slash + 1) : '/';
      baseDirUrl = '$baseOrigin$dir';
    } else {
      baseDirUrl = '';
    }

    String buildLocalUrl(bool isPlaylist, String targetUrl) {
      final b64 = base64Url.encode(utf8.encode(targetUrl));
      final encodedU = b64.contains('=') ? b64.replaceAll('=', '%3D') : b64;
      return '${isPlaylist ? m3u8Prefix : segPrefix}$encodedU';
    }

    String resolveTarget(String rawRef) {
      final ref = rawRef.trim();
      if (ref.isEmpty) return baseUri.toString();
      if (canFastResolve) {
        if ((ref.startsWith('https://') || ref.startsWith('http://')) &&
            !ref.contains('/.')) {
          return ref;
        }
        if (!ref.startsWith('//') &&
            !ref.startsWith('.') &&
            !ref.startsWith('?') &&
            !ref.startsWith('#') &&
            !ref.contains('/.') &&
            !ref.contains('\\')) {
          final colon = ref.indexOf(':');
          final slash = ref.indexOf('/');
          final hasScheme = colon > 0 && (slash < 0 || colon < slash);
          if (!hasScheme) {
            return ref.startsWith('/') ? '$baseOrigin$ref' : '$baseDirUrl$ref';
          }
        }
      }
      return baseUri.resolve(ref).toString();
    }

    // Single-pass index-slicing rewrite into a `StringBuffer` (eliminates
    // `split('\n')` list allocation + intermediate `List<String>` + `join`).
    final out = StringBuffer();
    final len = filteredContent.length;
    var nextLineIsSubPlaylist = false;
    var pos = 0;
    var isFirstLine = true;

    while (pos <= len) {
      final nl = filteredContent.indexOf('\n', pos);
      final rawEnd = nl < 0 ? len : nl;
      if (!isFirstLine) {
        out.writeCharCode(0x0A);
      }
      isFirstLine = false;

      var trimStart = pos;
      var trimEnd = rawEnd;
      while (trimStart < trimEnd &&
          filteredContent.codeUnitAt(trimStart) <= 0x20) {
        trimStart++;
      }
      while (trimEnd > trimStart &&
          filteredContent.codeUnitAt(trimEnd - 1) <= 0x20) {
        trimEnd--;
      }

      if (trimStart == trimEnd) {
        if (rawEnd > pos) {
          out.write(filteredContent.substring(pos, rawEnd));
        }
        if (nl < 0) break;
        pos = nl + 1;
        continue;
      }

      final firstCu = filteredContent.codeUnitAt(trimStart);
      if (firstCu == 0x23) {
        // '#' tag or comment line
        if (filteredContent.startsWith('#EXT-X-STREAM-INF', trimStart)) {
          nextLineIsSubPlaylist = true;
          out.write(filteredContent.substring(pos, rawEnd));
        } else if (filteredContent.startsWith('#EXT-X-KEY', trimStart) ||
            filteredContent.startsWith('#EXT-X-SESSION-KEY', trimStart) ||
            filteredContent.startsWith('#EXT-X-MAP', trimStart) ||
            filteredContent.startsWith('#EXT-X-PART', trimStart) ||
            filteredContent.startsWith('#EXT-X-PRELOAD-HINT', trimStart) ||
            filteredContent.startsWith(
              '#EXT-X-I-FRAME-STREAM-INF',
              trimStart,
            ) ||
            filteredContent.startsWith('#EXT-X-MEDIA', trimStart)) {
          final line = filteredContent.substring(trimStart, trimEnd);
          if (!line.contains('URI="')) {
            out.write(filteredContent.substring(pos, rawEnd));
          } else {
            final isMediaPlaylistAttr = line.startsWith('#EXT-X-MEDIA') ||
                line.startsWith('#EXT-X-I-FRAME-STREAM-INF');
            final rewrittenTag = line.replaceAllMapped(
              _m3u8UriAttrRegex,
              (m) {
                final ref = m.group(1) ?? '';
                if (ref.isEmpty) return m.group(0)!;
                final abs = resolveTarget(ref);
                final isSubPlaylist = isMediaPlaylistAttr || isPlaylistUrl(abs);
                if (isSubPlaylist) {
                  return 'URI="${buildLocalUrl(true, abs)}"';
                }
                return proxySegments
                    ? 'URI="${buildLocalUrl(false, abs)}"'
                    : 'URI="$abs"';
              },
            );
            out.write(rewrittenTag);
          }
        } else {
          out.write(filteredContent.substring(pos, rawEnd));
        }
      } else {
        final line = filteredContent.substring(trimStart, trimEnd);
        final absUrl = resolveTarget(line);
        final isSubPlaylist = nextLineIsSubPlaylist || isPlaylistUrl(absUrl);
        nextLineIsSubPlaylist = false;
        if (isSubPlaylist) {
          out.write(buildLocalUrl(true, absUrl));
        } else {
          out.write(proxySegments ? buildLocalUrl(false, absUrl) : absUrl);
        }
      }

      if (nl < 0) break;
      pos = nl + 1;
    }

    return out.toString();
  }

  /// Builds an Apple `AVURLAsset`-friendly `.mp4` route on the running loopback
  /// proxy server (`/stream.mp4?token=<token>`).
  String? buildMp4StreamUrl(String? token) {
    final server = _server;
    if (server == null || token == null || token.isEmpty) return null;
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: '/stream.mp4',
      queryParameters: {'token': token},
    ).toString();
  }

  /// Detects whether [bytes] already starts with a valid video container or has
  /// a cloud-drive anti-censorship camouflage prefix (such as an 8-byte PNG
  /// header `\x89PNG\r\n\x1a\n` or small fake image) before the real MKV/MP4/
  /// FLV/AVI/TS stream.
  static DetectedMediaContainer detectCamouflageHeader(Uint8List bytes) {
    if (bytes.length < 12) {
      return const DetectedMediaContainer(headerOffset: 0, contentType: null);
    }

    // 1. If byte 0 already matches a valid video container, never strip anything.
    final directType = _matchDirectVideoMagicAtZero(bytes);
    if (directType != null) {
      return DetectedMediaContainer(headerOffset: 0, contentType: directType);
    }

    // 2. Scan for a strict double-verified container header inside the prefix.
    final limit = bytes.length - 12;
    for (var i = 1; i <= limit; i++) {
      // Matroska / WebM EBML header (`1A 45 DF A3`) + DocType (`matroska` / `webm`)
      if (bytes[i] == 0x1A &&
          bytes[i + 1] == 0x45 &&
          bytes[i + 2] == 0xDF &&
          bytes[i + 3] == 0xA3) {
        final docType = _matchEbmlDocType(bytes, i);
        if (docType != null) {
          return DetectedMediaContainer(headerOffset: i, contentType: docType);
        }
      }

      // MP4 / MOV ISO BMFF `ftyp` box: `[4B size][ftyp][4B major_brand]`
      if (i + 12 <= bytes.length &&
          bytes[i + 4] == 0x66 && // f
          bytes[i + 5] == 0x74 && // t
          bytes[i + 6] == 0x79 && // y
          bytes[i + 7] == 0x70) {
        // p
        final boxSize = (bytes[i] << 24) |
            (bytes[i + 1] << 16) |
            (bytes[i + 2] << 8) |
            bytes[i + 3];
        if (boxSize >= 16 && boxSize <= 256 && boxSize % 4 == 0) {
          final brand = String.fromCharCodes(bytes.sublist(i + 8, i + 12));
          if (_knownMp4Brands.contains(brand)) {
            return DetectedMediaContainer(
              headerOffset: i,
              contentType: 'video/mp4',
            );
          }
        }
      }

      // FLV (`FLV\x01`, valid type flags, 9-byte header length)
      if (i + 9 <= bytes.length &&
          bytes[i] == 0x46 &&
          bytes[i + 1] == 0x4C &&
          bytes[i + 2] == 0x56 &&
          bytes[i + 3] == 0x01 &&
          (bytes[i + 4] & 0xFA) == 0 &&
          bytes[i + 5] == 0 &&
          bytes[i + 6] == 0 &&
          bytes[i + 7] == 0 &&
          bytes[i + 8] == 9) {
        return DetectedMediaContainer(
          headerOffset: i,
          contentType: 'video/x-flv',
        );
      }

      // AVI (`RIFF....AVI `)
      if (i + 12 <= bytes.length &&
          bytes[i] == 0x52 &&
          bytes[i + 1] == 0x49 &&
          bytes[i + 2] == 0x46 &&
          bytes[i + 3] == 0x46 &&
          bytes[i + 8] == 0x41 &&
          bytes[i + 9] == 0x56 &&
          bytes[i + 10] == 0x49 &&
          bytes[i + 11] == 0x20) {
        return DetectedMediaContainer(
          headerOffset: i,
          contentType: 'video/x-msvideo',
        );
      }
    }

    // MPEG-TS: 4 consecutive 188-byte sync packets (`0x47`)
    if (bytes.length >= 188 * 4) {
      final tsLimit = min(bytes.length - 188 * 4, 4096);
      for (var i = 1; i <= tsLimit; i++) {
        if (bytes[i] == 0x47 &&
            bytes[i + 188] == 0x47 &&
            bytes[i + 376] == 0x47 &&
            bytes[i + 564] == 0x47) {
          return DetectedMediaContainer(
            headerOffset: i,
            contentType: 'video/mp2t',
          );
        }
      }
    }

    return const DetectedMediaContainer(headerOffset: 0, contentType: null);
  }

  static String? _matchDirectVideoMagicAtZero(Uint8List b) {
    // Matroska / WebM
    if (b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3) {
      return _matchEbmlDocType(b, 0) ?? 'video/x-matroska';
    }
    // MP4 / MOV (`ftyp`)
    if (b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70) {
      final size = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
      if ((size >= 8 && size <= 4096) || size == 1) {
        return 'video/mp4';
      }
    }
    // FLV
    if (b[0] == 0x46 && b[1] == 0x4C && b[2] == 0x56 && b[3] == 0x01) {
      return 'video/x-flv';
    }
    // AVI (`RIFF....AVI `)
    if (b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b[8] == 0x41 &&
        b[9] == 0x56 &&
        b[10] == 0x49 &&
        b[11] == 0x20) {
      return 'video/x-msvideo';
    }
    // MPEG-PS (`00 00 01 BA`)
    if (b[0] == 0x00 && b[1] == 0x00 && b[2] == 0x01 && b[3] == 0xBA) {
      return 'video/mpeg';
    }
    // Ogg (`OggS`)
    if (b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53) {
      return 'video/ogg';
    }
    // ASF / WMV
    if (b[0] == 0x30 &&
        b[1] == 0x26 &&
        b[2] == 0xB2 &&
        b[3] == 0x75 &&
        b[4] == 0x8E &&
        b[5] == 0x66 &&
        b[6] == 0xCF &&
        b[7] == 0x11) {
      return 'video/x-ms-asf';
    }
    // MPEG-TS (188-byte) or M2TS (192-byte)
    if (b.length >= 377 && b[0] == 0x47 && b[188] == 0x47 && b[376] == 0x47) {
      return 'video/mp2t';
    }
    if (b.length >= 389 && b[4] == 0x47 && b[196] == 0x47 && b[388] == 0x47) {
      return 'video/mp2t';
    }
    return null;
  }

  /// Scans an MP4 / MOV (`dvcC` / `dvvC` / `dvh1` / `dvhe`) or Matroska
  /// (`BlockAddIDExtraData` `0x41 0xED`) header chunk for Dolby Vision
  /// configuration records (`dv_version_major == 1 && dv_version_minor == 0`)
  /// and returns the detected Dolby Vision profile (e.g. `5`, `7`, `8`).
  static int? detectDoviProfileFromBytes(Uint8List bytes) {
    if (bytes.length < 16) return null;

    int? codecEntryFallback;

    // 1. Scan ISO BMFF `dvcC` / `dvvC` boxes and `dvh1` / `dvhe` sample entries.
    final boxLimit = bytes.length - 12;
    for (var i = 0; i <= boxLimit; i++) {
      final b4 = bytes[i + 4];
      final b5 = bytes[i + 5];
      final b6 = bytes[i + 6];
      final b7 = bytes[i + 7];

      // `dvcC` (0x64 76 63 43) or `dvvC` (0x64 76 76 43)
      if (b4 == 0x64 &&
          b5 == 0x76 &&
          (b6 == 0x63 || b6 == 0x76) &&
          b7 == 0x43) {
        final boxSize = (bytes[i] << 24) |
            (bytes[i + 1] << 16) |
            (bytes[i + 2] << 8) |
            bytes[i + 3];
        final payload = i + 8;
        if (boxSize >= 12 &&
            boxSize <= 64 &&
            payload + 4 <= bytes.length &&
            bytes[payload] == 1 &&
            bytes[payload + 1] == 0) {
          final profile = (bytes[payload + 2] >> 1) & 0x7F;
          if (profile >= 4 && profile <= 20) {
            return profile;
          }
        }
      }

      // `dvh1` (0x64 76 68 31) or `dvhe` (0x64 76 68 65) sample entry fallback
      if (codecEntryFallback == null &&
          b4 == 0x64 &&
          b5 == 0x76 &&
          b6 == 0x68 &&
          (b7 == 0x31 || b7 == 0x65)) {
        final boxSize = (bytes[i] << 24) |
            (bytes[i + 1] << 16) |
            (bytes[i + 2] << 8) |
            bytes[i + 3];
        if (boxSize >= 86 && boxSize <= 2048) {
          codecEntryFallback = 5;
        }
      }

      // 2. Matroska BlockAddIDExtraData (`0x41 0xED`) holding DOVIDecoderConfigurationRecord
      if (bytes[i] == 0x41 && bytes[i + 1] == 0xED && i + 8 <= bytes.length) {
        final vint = bytes[i + 2];
        if ((vint & 0x80) != 0) {
          final len = vint & 0x7F;
          final rec = i + 3;
          if (len >= 5 &&
              len <= 36 &&
              rec + 4 <= bytes.length &&
              bytes[rec] == 1 &&
              bytes[rec + 1] == 0) {
            final profile = (bytes[rec + 2] >> 1) & 0x7F;
            if (profile >= 4 && profile <= 20) {
              return profile;
            }
          }
        }
      }
    }

    return codecEntryFallback;
  }

  /// Identifies normalized container family (`'mp4'` or `'mkv'`) from the
  /// first 16 net stream bytes (after stripping any camouflage prefix).
  static String? detectContainerFromNetBytes(Uint8List netBytes) {
    if (netBytes.length >= 8 &&
        netBytes[4] == 0x66 && // f
        netBytes[5] == 0x74 && // t
        netBytes[6] == 0x79 && // y
        netBytes[7] == 0x70) {
      // p
      return 'mp4';
    }
    if (netBytes.length >= 4 &&
        netBytes[0] == 0x1A &&
        netBytes[1] == 0x45 &&
        netBytes[2] == 0xDF &&
        netBytes[3] == 0xA3) {
      return 'mkv';
    }
    return null;
  }

  static String? _matchEbmlDocType(Uint8List bytes, int start) {
    final scanEnd = min(bytes.length, start + 80);
    if (scanEnd - start < 12) return null;
    final snippet = String.fromCharCodes(
      bytes.sublist(start + 4, scanEnd).map((c) => (c >= 32 && c < 127) ? c : 0),
    ).toLowerCase();
    if (snippet.contains('matroska')) return 'video/x-matroska';
    if (snippet.contains('webm')) return 'video/webm';
    return null;
  }

  static bool _isErrorContentType(String? contentType) {
    if (contentType == null || contentType.trim().isEmpty) return false;
    final lower = contentType.split(';').first.trim().toLowerCase();
    return lower.startsWith('text/') ||
        lower == 'application/json' ||
        lower == 'application/problem+json' ||
        lower == 'application/xml' ||
        lower == 'application/xhtml+xml';
  }

  static String _pickSafeMediaFileName(String upstreamUrl, String? fileName) {
    String? extFrom(String? raw) {
      if (raw == null || raw.trim().isEmpty) return null;
      final clean = raw.split('?').first.split('#').first.trim();
      final dot = clean.lastIndexOf('.');
      if (dot < 0 || dot == clean.length - 1) return null;
      final ext = clean.substring(dot + 1).toLowerCase();
      return _knownVideoExtensions.contains(ext) ? ext : null;
    }

    final ext = extFrom(fileName) ?? extFrom(Uri.tryParse(upstreamUrl)?.path);
    return ext != null ? 'media.$ext' : 'media.mkv';
  }

  /// Lazily binds the loopback HTTP server on `127.0.0.1:0`.
  Future<HttpServer> ensureStarted() {
    if (_disposed) {
      throw StateError('LocalStreamProxy has already been disposed.');
    }
    final existing = _server;
    if (existing != null) return Future.value(existing);
    return _startFuture ??= _startServer();
  }

  Future<HttpServer> _startServer() async {
    final client = HttpClient()
      ..autoUncompress = false
      ..maxConnectionsPerHost =
          max(max(maxConcurrency, multiMirrorConcurrency) * 2, 32)
      ..connectionTimeout = connectTimeout
      ..idleTimeout = const Duration(seconds: 30);
    _client = client;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(
      (request) {
        unawaited(_handleRequest(request));
      },
      onError: (_) {
        // Ignore transient local socket errors.
      },
    );
    return server;
  }

  static bool _requiresHlsRewrite(
    String upstreamUrl,
    Map<String, String> headers, {
    bool enableAdFilter = false,
  }) =>
      enableAdFilter ||
      headers.isNotEmpty ||
      upstreamUrl.toLowerCase().contains('/api/streaming');

  /// Registers an upstream direct media URL (plus optional [mirrorUrls] CDN
  /// alternates for multi-mirror striped concurrency) or HLS playlist and its
  /// required HTTP headers.
  Future<Uri> registerStream({
    required String upstreamUrl,
    required Map<String, String> headers,
    String? fileName,
    List<String> mirrorUrls = const [],
    bool enableAdFilter = false,
    M3u8AdFilterConfig? adFilterConfig,
  }) async {
    final server = await ensureStarted();
    final token = _generateToken();
    final uniqueMirrors = <String>[];
    final seen = <String>{};
    void addMirror(String raw) {
      final t = raw.trim();
      if (t.isNotEmpty && seen.add(t)) uniqueMirrors.add(t);
    }

    addMirror(upstreamUrl);
    for (final m in mirrorUrls) {
      addMirror(m);
    }

    final lowerPrimary = upstreamUrl.toLowerCase();
    final isBaiduPcs = lowerPrimary.contains('baidupcs.com') ||
        lowerPrimary.contains('pcs.baidu.com');
    final isMultiMirror = uniqueMirrors.length > 1;
    final targetCap = (isMultiMirror || isBaiduPcs)
        ? max(maxConcurrency, multiMirrorConcurrency)
        : maxConcurrency;

    final effectiveAdFilter = enableAdFilter
        ? (adFilterConfig ?? M3u8AdFilterConfig.defaults)
        : adFilterConfig;
    final proxySegments =
        headers.isNotEmpty || lowerPrimary.contains('/api/streaming');

    _streams[token] = _RegisteredStream(
      token: token,
      upstreamUrl: upstreamUrl,
      mirrorUrls: uniqueMirrors,
      initialHeaders: headers,
      streamConcurrencyCap: targetCap,
      enableAdFilter: enableAdFilter,
      adFilterConfig: effectiveAdFilter,
      proxySegments: proxySegments,
    );
    if (isPlaylistUrl(upstreamUrl) &&
        _requiresHlsRewrite(
          upstreamUrl,
          headers,
          enableAdFilter: enableAdFilter,
        )) {
      return Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: '/hls.m3u8',
        queryParameters: {'token': token},
      );
    }
    final mediaFile = _pickSafeMediaFileName(upstreamUrl, fileName);
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: '/s/$token/$mediaFile',
    );
  }

  /// Ensures the loopback server is listening and wraps an upstream image URL
  /// behind `/img` so `CachedNetworkImage` transparently benefits from
  /// [dohResolver] Fake-IP/WAF bypass and custom Referer headers.
  Future<String> registerImageUrl(
    String upstreamUrl, {
    String? referer,
  }) async {
    final server = await ensureStarted();
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: '/img',
      queryParameters: {
        'url': upstreamUrl,
        if (referer != null && referer.trim().isNotEmpty) 'ref': referer.trim(),
      },
    ).toString();
  }

  /// Triggers upstream header/container probe for [token] (if not yet probed)
  /// and returns the resulting [ProxyStreamStats].
  Future<ProxyStreamStats> probeStream(String? token) async {
    if (token == null || token.isEmpty) return ProxyStreamStats.empty;
    final entry = _streams[token];
    if (entry == null || entry.disposed) return ProxyStreamStats.empty;
    try {
      await _probeUpstream(entry);
    } catch (_) {
      // Return best-effort stats if upstream probe fails transiently.
    }
    return getStats(token);
  }

  /// Returns live throughput and buffer stats for [token].
  ProxyStreamStats getStats(String? token) {
    if (token == null || token.isEmpty) return ProxyStreamStats.empty;
    final entry = _streams[token];
    if (entry == null) return ProxyStreamStats.empty;
    var activeWorkers = 0;
    var buffered = 0;
    for (final s in entry.sessions) {
      activeWorkers += s.inFlightCount;
      buffered += s.cachedBytes;
    }
    return ProxyStreamStats(
      bytesPerSecond: entry.speedMeter.bytesPerSecond(),
      activeWorkers: activeWorkers,
      bufferedBytes: buffered,
      totalBytes: entry.meta?.virtualContentLength ?? 0,
      strippedPrefixBytes: entry.meta?.headerOffset ?? 0,
      doviProfile: entry.doviProfile ?? entry.meta?.doviProfile,
      container: entry.container ?? entry.meta?.container,
    );
  }

  /// Unregisters [token], immediately aborting all in-flight upstream requests
  /// and releasing buffered chunk memory.
  Future<void> unregister(String? token) async {
    if (token == null || token.isEmpty) return;
    final entry = _streams.remove(token);
    if (entry == null) return;
    entry.dispose();
    _recomputeMemoryStats();
  }

  /// Convenience wrapper accepting a full proxy URL returned by [registerStream].
  Future<void> unregisterByUrl(String? proxyUrl) async {
    if (proxyUrl == null || proxyUrl.isEmpty) return;
    await unregister(tokenFromUrl(proxyUrl));
  }

  /// Shuts down all registered streams, upstream sockets, and the loopback server.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final entries = _streams.values.toList();
    _streams.clear();
    for (final entry in entries) {
      entry.dispose();
    }
    _recomputeMemoryStats();

    final client = _client;
    _client = null;
    client?.close(force: true);

    final server = _server;
    _server = null;
    _startFuture = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {
        // Ignore shutdown races.
      }
    }
  }

  void _recomputeMemoryStats() {
    var total = 0;
    for (final entry in _streams.values) {
      for (final session in entry.sessions) {
        total += session.cachedBytes;
      }
    }
    _currentBufferedBytes = total;
    if (total > _peakBufferedBytes) {
      _peakBufferedBytes = total;
    }
  }

  // ---------------------------------------------------------------------------
  // Request Routing
  // ---------------------------------------------------------------------------

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    response.bufferOutput = false;

    try {
      final segments = request.uri.pathSegments;
      if (segments.length == 1 && segments[0] == 'img') {
        await _handleImagePassthrough(request);
        return;
      }

      if (segments.length == 1 && segments[0] == 'hls.m3u8') {
        final token = (request.uri.queryParameters['token'] ?? '').trim();
        final entry = token.isEmpty ? null : _streams[token];
        if (entry == null || entry.disposed) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        final encodedTarget = (request.uri.queryParameters['u'] ?? '').trim();
        final targetUrl = encodedTarget.isNotEmpty
            ? _decodeBase64Url(encodedTarget)
            : entry.upstreamUrl;
        if (targetUrl == null) {
          response.statusCode = HttpStatus.badRequest;
          await response.close();
          return;
        }
        await _serveHlsPlaylist(request, entry, targetUrl);
        return;
      }

      if (segments.length == 2 && segments[0] == 'hls' && segments[1] == 'seg') {
        final token = (request.uri.queryParameters['token'] ?? '').trim();
        final entry = token.isEmpty ? null : _streams[token];
        final encodedSeg = (request.uri.queryParameters['u'] ?? '').trim();
        final segUrl = encodedSeg.isEmpty ? null : _decodeBase64Url(encodedSeg);
        if (entry == null || entry.disposed) {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        if (segUrl == null) {
          response.statusCode = HttpStatus.badRequest;
          await response.close();
          return;
        }
        await _servePassthrough(request, entry, targetUrlOverride: segUrl);
        return;
      }

      String? token;
      if (segments.length == 1 && segments[0] == 'stream.mp4') {
        token = (request.uri.queryParameters['token'] ?? '').trim();
      } else if (segments.length >= 2 &&
          segments.length <= 3 &&
          segments[0] == 's') {
        token = segments[1];
      }

      if (token == null || token.isEmpty) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final entry = _streams[token];
      if (entry == null || entry.disposed) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final method = request.method.toUpperCase();
      if (method != 'GET' && method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        await response.close();
        return;
      }

      final meta = await _probeUpstream(entry);
      if (entry.disposed) {
        response.statusCode = HttpStatus.serviceUnavailable;
        await response.close();
        return;
      }

      if (meta.probeErrorStatus != null) {
        response.statusCode = meta.probeErrorStatus!;
        await response.close();
        return;
      }

      if (method == 'HEAD') {
        response.statusCode = HttpStatus.ok;
        response.headers.set(HttpHeaders.contentTypeHeader, meta.contentType);
        if (meta.supportsRange) {
          response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        }
        if (meta.virtualContentLength != null &&
            meta.virtualContentLength! >= 0) {
          response.headers.set(
            HttpHeaders.contentLengthHeader,
            meta.virtualContentLength!.toString(),
          );
        }
        await response.close();
        return;
      }

      // Non-rangeable upstreams or playlists: never send into binary Range engine.
      if (meta.contentType.toLowerCase().contains('mpegurl') ||
          isPlaylistUrl(entry.upstreamUrl)) {
        await _serveHlsPlaylist(request, entry, entry.upstreamUrl);
        return;
      }
      if (!meta.supportsRange ||
          meta.virtualContentLength == null ||
          meta.virtualContentLength! <= 0) {
        await _servePassthrough(request, entry);
        return;
      }

      await _serveAcceleratedRange(request, entry, meta);
    } catch (_) {
      try {
        await response.close();
      } catch (_) {
        // Client already disconnected.
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Upstream Probe (Range: bytes=0-65535) + Camouflage Prefix Detection
  // ---------------------------------------------------------------------------

  Future<_UpstreamMeta> _probeUpstream(_RegisteredStream entry) {
    final cached = entry.meta;
    if (cached != null) return Future.value(cached);
    return entry.probeFuture ??= _doProbeUpstream(entry).then((meta) {
      // Only cache successful metadata; transient upstream errors should re-probe.
      if (meta.probeErrorStatus == null) {
        entry.meta = meta;
      }
      entry.probeFuture = null;
      return meta;
    }).catchError((Object err) {
      entry.probeFuture = null;
      throw err;
    });
  }

  Future<_UpstreamMeta> _doProbeUpstream(_RegisteredStream entry) async {
    if (isPlaylistUrl(entry.upstreamUrl)) {
      return const _UpstreamMeta(
        supportsRange: false,
        upstreamContentLength: null,
        headerOffset: 0,
        contentType: 'application/vnd.apple.mpegurl',
      );
    }

    final cancelToken = _CancellationToken();
    final activeReqs = <HttpClientRequest>{};
    entry.probeCancelToken = cancelToken;
    entry.probeRequests = activeReqs;

    try {
      final probeEnd = max(0, probeReadBytes - 1);
      final mirrorsToTry = entry.mirrors.isNotEmpty
          ? entry.mirrors
          : [_MirrorState(entry.upstreamUrl)];
      _UpstreamMeta? lastFailure;
      Object? lastError;

      for (var mIdx = 0; mIdx < mirrorsToTry.length; mIdx++) {
        final mirror = mirrorsToTry[mIdx];
        if (cancelToken.isCancelled || entry.disposed) {
          throw const _CancelledException();
        }
        try {
          final opened = await _openUpstreamWithRedirects(
            entry,
            extraHeaders: {'Range': 'bytes=0-$probeEnd'},
            cancelToken: cancelToken,
            activeRequests: activeReqs,
            targetUrlOverride: mirror.url,
          );
          final res = opened.response;
          final rawCt =
              res.headers.value(HttpHeaders.contentTypeHeader)?.trim() ??
                  'application/octet-stream';
          final lowerCt = rawCt.toLowerCase();

          if (lowerCt.contains('mpegurl') ||
              isPlaylistUrl(opened.finalUri.toString())) {
            _abortSilently(opened.request, res);
            return _UpstreamMeta(
              supportsRange: false,
              upstreamContentLength: null,
              headerOffset: 0,
              contentType: rawCt,
            );
          }

          // Reject text/html / application/json risk-control or error payloads cleanly.
          if (_isErrorContentType(rawCt)) {
            _abortSilently(opened.request, res);
            mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
            lastFailure = _UpstreamMeta(
              supportsRange: false,
              upstreamContentLength: null,
              headerOffset: 0,
              contentType: rawCt,
              probeErrorStatus: res.statusCode >= 400
                  ? res.statusCode
                  : HttpStatus.badGateway,
            );
            continue;
          }

          if (res.statusCode == HttpStatus.partialContent) {
            final contentRange =
                res.headers.value(HttpHeaders.contentRangeHeader);
            final total = _parseContentRangeTotal(contentRange);
            final sampleBytes = await _readUpTo(res, probeReadBytes);

            if (total != null && total > 0) {
              if (opened.finalUri.toString() != entry.upstreamUrl) {
                entry.resolvedUrl = opened.finalUri;
              }
              if (opened.finalUri.toString() != mirror.url) {
                mirror.resolvedUrl = opened.finalUri;
              }

              final detected = detectCamouflageHeader(sampleBytes);
              final safeOffset = (detected.headerOffset > 0 &&
                      total > detected.headerOffset + 1024)
                  ? detected.headerOffset
                  : 0;
              var effectiveCt = detected.contentType ??
                  (rawCt.toLowerCase().startsWith('image/')
                      ? 'application/octet-stream'
                      : rawCt);

              String? container;
              if (sampleBytes.length > safeOffset) {
                final netView = Uint8List.sublistView(sampleBytes, safeOffset);
                entry.headCache = Uint8List.fromList(netView);
                container = detectContainerFromNetBytes(netView);
              }
              if (container == 'mp4') {
                effectiveCt = 'video/mp4';
              } else if (container == 'mkv' &&
                  effectiveCt == 'application/octet-stream') {
                effectiveCt = 'video/x-matroska';
              }
              if (container != null) {
                entry.container ??= container;
              }

              final detectedDovi = detectDoviProfileFromBytes(sampleBytes);
              if (detectedDovi != null) {
                entry.doviProfile ??= detectedDovi;
              }

              return _UpstreamMeta(
                supportsRange: true,
                upstreamContentLength: total,
                headerOffset: safeOffset,
                contentType: effectiveCt,
                doviProfile: detectedDovi,
                container: container,
              );
            }

            return _UpstreamMeta(
              supportsRange: false,
              upstreamContentLength: null,
              headerOffset: 0,
              contentType: rawCt,
            );
          }

          if (res.statusCode == HttpStatus.ok) {
            final total = res.contentLength >= 0 ? res.contentLength : null;
            _abortSilently(opened.request, res);
            return _UpstreamMeta(
              supportsRange: false,
              upstreamContentLength: total,
              headerOffset: 0,
              contentType: rawCt,
            );
          }

          final status = res.statusCode;
          _abortSilently(opened.request, res);
          mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
          lastFailure = _UpstreamMeta(
            supportsRange: false,
            upstreamContentLength: null,
            headerOffset: 0,
            contentType: rawCt,
            probeErrorStatus: status,
          );
        } catch (err) {
          if (err is _CancelledException) rethrow;
          mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
          lastError = err;
        }
      }

      if (lastFailure != null) return lastFailure;
      if (lastError != null) throw lastError;
      return const _UpstreamMeta(
        supportsRange: false,
        upstreamContentLength: null,
        headerOffset: 0,
        contentType: 'application/octet-stream',
        probeErrorStatus: HttpStatus.badGateway,
      );
    } finally {
      entry.probeCancelToken = null;
      entry.probeRequests = null;
    }
  }

  Future<_OpenedUpstream> _openUpstreamWithRedirects(
    _RegisteredStream entry, {
    required Map<String, String> extraHeaders,
    required _CancellationToken cancelToken,
    required Set<HttpClientRequest> activeRequests,
    bool preferResolvedUrl = false,
    String? targetUrlOverride,
  }) async {
    final client = _client;
    if (client == null ||
        _disposed ||
        entry.disposed ||
        cancelToken.isCancelled) {
      throw const _CancelledException();
    }

    var currentUri = (targetUrlOverride != null && targetUrlOverride.isNotEmpty)
        ? Uri.parse(targetUrlOverride)
        : ((preferResolvedUrl && entry.resolvedUrl != null)
            ? entry.resolvedUrl!
            : Uri.parse(entry.upstreamUrl));

    for (var hop = 0; hop <= maxRedirects; hop++) {
      if (cancelToken.isCancelled || entry.disposed) {
        throw const _CancelledException();
      }

      final req = await client.getUrl(currentUri);
      req.followRedirects = false;
      activeRequests.add(req);

      if (cancelToken.isCancelled || entry.disposed) {
        activeRequests.remove(req);
        try {
          req.abort();
        } catch (_) {}
        throw const _CancelledException();
      }

      final headers = entry.buildUpstreamHeaders(extraHeaders);
      headers.forEach((key, value) {
        req.headers.set(key, value);
      });
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');

      HttpClientResponse res;
      try {
        res = await req.close().timeout(chunkTimeout);
      } catch (e) {
        activeRequests.remove(req);
        rethrow;
      }

      entry.absorbSetCookies(res.headers[HttpHeaders.setCookieHeader]);

      if (cancelToken.isCancelled || entry.disposed) {
        activeRequests.remove(req);
        _abortSilently(req, res);
        throw const _CancelledException();
      }

      if (_isRedirectStatus(res.statusCode)) {
        final location = res.headers.value(HttpHeaders.locationHeader);
        activeRequests.remove(req);
        _abortSilently(req, res);
        if (location == null ||
            location.trim().isEmpty ||
            hop == maxRedirects) {
          throw HttpException(
            'Redirect limit reached or missing Location ($currentUri)',
          );
        }
        currentUri = currentUri.resolve(location.trim());
        continue;
      }

      return _OpenedUpstream(
        request: req,
        response: res,
        finalUri: currentUri,
      );
    }

    throw const HttpException('Too many upstream redirects');
  }

  // ---------------------------------------------------------------------------
  // HLS Playlist Rewriting & Passthrough Mode (Non-Range / TS Segments)
  // ---------------------------------------------------------------------------

  static String? _decodeBase64Url(String encoded) {
    try {
      final norm = base64Url.normalize(encoded);
      final decoded = utf8.decode(base64Url.decode(norm)).trim();
      final uri = Uri.tryParse(decoded);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return null;
      }
      return decoded;
    } catch (_) {
      return null;
    }
  }

  Future<void> _serveHlsPlaylist(
    HttpRequest request,
    _RegisteredStream entry,
    String targetUrl,
  ) async {
    final response = request.response;
    final server = _server;
    if (server == null) {
      response.statusCode = HttpStatus.serviceUnavailable;
      await response.close();
      return;
    }

    final isHead = request.method.toUpperCase() == 'HEAD';

    // Serve static VOD `#EXT-X-ENDLIST` playlists from bounded per-stream LRU
    // cache when `libmpv`/`AVPlayer` re-polls or switches tracks.
    if (!isHead) {
      final cachedBytes = entry.readCachedVodPlaylist(targetUrl);
      if (cachedBytes != null) {
        response.statusCode = HttpStatus.ok;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl; charset=utf-8',
        );
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.headers.set(
          HttpHeaders.contentLengthHeader,
          cachedBytes.length.toString(),
        );
        response.add(cachedBytes);
        await response.flush();
        await response.close();
        return;
      }
    }

    final cancelToken = _CancellationToken();
    final activeReqs = <HttpClientRequest>{};
    void cancelAll() {
      if (cancelToken.isCancelled) return;
      cancelToken.cancel();
      for (final req in activeReqs.toList()) {
        try {
          req.abort();
        } catch (_) {}
      }
      activeReqs.clear();
    }

    entry.passthroughCancels.add(cancelAll);
    unawaited(response.done.catchError((_) {}).whenComplete(cancelAll));

    try {
      final opened = await _openUpstreamWithRedirects(
        entry,
        targetUrlOverride: targetUrl,
        extraHeaders: const {},
        cancelToken: cancelToken,
        activeRequests: activeReqs,
      );
      final upRes = opened.response;
      if (upRes.statusCode >= 400) {
        _abortSilently(opened.request, upRes);
        response.statusCode = upRes.statusCode;
        await response.close();
        return;
      }

      if (isHead) {
        _abortSilently(opened.request, upRes);
        response.statusCode = HttpStatus.ok;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl',
        );
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        await response.close();
        return;
      }

      final bytes = await _readUpTo(
        upRes,
        2 * 1024 * 1024,
        abortRequestOnTruncate: opened.request,
      );
      activeReqs.remove(opened.request);
      final body = utf8.decode(bytes, allowMalformed: true);
      if (!body.contains('#EXTM3U')) {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
        return;
      }

      final outputText = entry.needsHlsRewrite
          ? rewriteM3u8Playlist(
              body,
              opened.finalUri,
              token: entry.token,
              port: server.port,
              adFilterConfig: entry.adFilterConfig,
              proxySegments: entry.proxySegments,
            )
          : body;
      final outBytes = Uint8List.fromList(utf8.encode(outputText));
      if (body.contains('#EXT-X-ENDLIST')) {
        entry.storeCachedVodPlaylist(targetUrl, outBytes);
      }
      response.statusCode = HttpStatus.ok;
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/vnd.apple.mpegurl; charset=utf-8',
      );
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.headers.set(
        HttpHeaders.contentLengthHeader,
        outBytes.length.toString(),
      );
      response.add(outBytes);
      await response.flush();
      await response.close();
    } catch (_) {
      cancelAll();
      try {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
      } catch (_) {}
    } finally {
      entry.passthroughCancels.remove(cancelAll);
      cancelAll();
    }
  }

  static bool _isCacheableHlsKeyUrl(String? url) {
    if (url == null || url.isEmpty) return false;
    var end = url.length;
    final q = url.indexOf('?');
    if (q >= 0 && q < end) end = q;
    final h = url.indexOf('#');
    if (h >= 0 && h < end) end = h;
    if (end < 4) return false;
    return url.substring(end - 4, end).toLowerCase() == '.key';
  }

  Future<void> _servePassthrough(
    HttpRequest request,
    _RegisteredStream entry, {
    String? targetUrlOverride,
  }) async {
    final response = request.response;
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final isKeyCandidate = targetUrlOverride != null &&
        (rangeHeader == null || rangeHeader.trim().isEmpty) &&
        request.method.toUpperCase() == 'GET' &&
        _isCacheableHlsKeyUrl(targetUrlOverride);

    if (isKeyCandidate) {
      final cachedKey = entry.readCachedHlsKey(targetUrlOverride);
      if (cachedKey != null) {
        response.statusCode = HttpStatus.ok;
        if (cachedKey.contentType.isNotEmpty) {
          response.headers
              .set(HttpHeaders.contentTypeHeader, cachedKey.contentType);
        }
        response.headers.set(
          HttpHeaders.contentLengthHeader,
          cachedKey.bytes.length.toString(),
        );
        response.add(cachedKey.bytes);
        await response.flush();
        await response.close();
        return;
      }
    }

    final cancelToken = _CancellationToken();
    final activeReqs = <HttpClientRequest>{};
    StreamSubscription<List<int>>? sub;

    void cancelAll() {
      if (cancelToken.isCancelled) return;
      cancelToken.cancel();
      final s = sub;
      sub = null;
      if (s != null) {
        unawaited(s.cancel());
      }
      for (final req in activeReqs.toList()) {
        try {
          req.abort();
        } catch (_) {}
      }
      activeReqs.clear();
    }

    entry.passthroughCancels.add(cancelAll);
    unawaited(response.done.catchError((_) {}).whenComplete(cancelAll));

    try {
      final opened = await _openUpstreamWithRedirects(
        entry,
        targetUrlOverride: targetUrlOverride,
        extraHeaders: {
          if (rangeHeader != null && rangeHeader.trim().isNotEmpty)
            'Range': rangeHeader.trim(),
        },
        cancelToken: cancelToken,
        activeRequests: activeReqs,
      );
      final upRes = opened.response;
      response.statusCode = upRes.statusCode;

      final ct = upRes.headers.value(HttpHeaders.contentTypeHeader);
      if (ct != null && ct.isNotEmpty) {
        response.headers.set(HttpHeaders.contentTypeHeader, ct);
      }
      final cr = upRes.headers.value(HttpHeaders.contentRangeHeader);
      if (cr != null && cr.isNotEmpty) {
        response.headers.set(HttpHeaders.contentRangeHeader, cr);
      }
      final ar = upRes.headers.value(HttpHeaders.acceptRangesHeader);
      if (ar != null && ar.isNotEmpty) {
        response.headers.set(HttpHeaders.acceptRangesHeader, ar);
      }
      if (upRes.contentLength >= 0) {
        response.headers.set(
          HttpHeaders.contentLengthHeader,
          upRes.contentLength.toString(),
        );
      }

      if (request.method.toUpperCase() == 'HEAD') {
        _abortSilently(opened.request, upRes);
        activeReqs.remove(opened.request);
        await response.close();
        return;
      }

      final shouldCaptureKey = isKeyCandidate &&
          upRes.statusCode == HttpStatus.ok &&
          (upRes.contentLength < 0 ||
              upRes.contentLength <= _maxCacheableHlsKeyBytes);
      BytesBuilder? keyCapture =
          shouldCaptureKey ? BytesBuilder(copy: false) : null;

      // Backpressure-aware zero-accumulation chunked streaming: flushes and
      // pauses upstream socket reads whenever 256 KB is queued to the loopback
      // client, preventing multi-hundred-MB heap accumulation when paused, and
      // immediately aborts upstream socket on client disconnect/seek.
      final done = Completer<void>();
      var pendingFlushBytes = 0;
      var flushInFlight = false;
      var upstreamEnded = false;

      sub = upRes.listen(
        (chunk) {
          if (cancelToken.isCancelled || chunk.isEmpty) return;
          entry.speedMeter.record(chunk.length);
          if (keyCapture != null) {
            if (keyCapture!.length + chunk.length <= _maxCacheableHlsKeyBytes) {
              keyCapture!.add(chunk);
            } else {
              keyCapture = null;
            }
          }
          try {
            response.add(chunk);
            pendingFlushBytes += chunk.length;
            if (pendingFlushBytes >= _passthroughFlushThresholdBytes &&
                !flushInFlight) {
              pendingFlushBytes = 0;
              flushInFlight = true;
              sub?.pause();
              response.flush().then((_) {
                flushInFlight = false;
                if (!cancelToken.isCancelled) {
                  sub?.resume();
                  if (upstreamEnded && !done.isCompleted) {
                    done.complete();
                  }
                }
              }, onError: (_) {
                flushInFlight = false;
                cancelAll();
                if (!done.isCompleted) done.complete();
              });
            }
          } catch (_) {
            cancelAll();
            if (!done.isCompleted) done.complete();
          }
        },
        onDone: () {
          upstreamEnded = true;
          activeReqs.remove(opened.request);
          sub = null;
          if (!flushInFlight && !done.isCompleted) {
            done.complete();
          }
        },
        onError: (Object err) {
          if (!done.isCompleted) done.completeError(err);
        },
        cancelOnError: true,
      );
      await done.future;
      if (!cancelToken.isCancelled) {
        if (keyCapture != null &&
            keyCapture!.isNotEmpty &&
            targetUrlOverride != null) {
          entry.storeCachedHlsKey(
            targetUrlOverride,
            keyCapture!.takeBytes(),
            ct ?? 'application/octet-stream',
          );
        }
        await response.flush();
        await response.close();
      }
    } catch (_) {
      cancelAll();
      try {
        await response.close();
      } catch (_) {}
    } finally {
      entry.passthroughCancels.remove(cancelAll);
      cancelAll();
    }
  }

  // ---------------------------------------------------------------------------
  // Accelerated Multi-Connection Sliding-Window Range Streaming
  // ---------------------------------------------------------------------------

  Future<void> _serveAcceleratedRange(
    HttpRequest request,
    _RegisteredStream entry,
    _UpstreamMeta meta,
  ) async {
    final response = request.response;
    final virtualTotal = meta.virtualContentLength!;
    final rawRange = request.headers.value(HttpHeaders.rangeHeader);

    int reqStart = 0;
    int reqEnd = virtualTotal - 1;
    var isPartial = false;

    if (rawRange != null && rawRange.trim().isNotEmpty) {
      final parsed = _parseByteRange(rawRange, virtualTotal);
      if (parsed == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$virtualTotal',
        );
        await response.close();
        return;
      }
      reqStart = parsed.start;
      reqEnd = parsed.end;
      isPartial = true;
    }

    final requestedBytes = reqEnd - reqStart + 1;

    // Fast path: serve tiny header probes directly from `headCache` in <1ms.
    final headCache = entry.headCache;
    if (headCache != null && reqEnd < headCache.length) {
      response.statusCode = isPartial ? HttpStatus.partialContent : HttpStatus.ok;
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(HttpHeaders.contentTypeHeader, meta.contentType);
      response.headers.set(
        HttpHeaders.contentLengthHeader,
        requestedBytes.toString(),
      );
      if (isPartial) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $reqStart-$reqEnd/$virtualTotal',
        );
      }
      response.add(Uint8List.sublistView(headCache, reqStart, reqEnd + 1));
      await response.flush();
      await response.close();
      return;
    }

    final isOpenEndedStream = rawRange == null ||
        rawRange.trim().endsWith('-') ||
        requestedBytes > chunkSize * 2;

    // Allow up to 2 simultaneous open-ended sessions so concurrent header (0-)
    // + EOF moov/Cues probes never cancel each other; only evict stale excess
    // sessions if rapid seeking piles up >= 2 existing open-ended sessions.
    if (isOpenEndedStream) {
      final openEnded =
          entry.sessions.where((s) => s.isOpenEndedStream && !s.isCancelled).toList();
      while (openEnded.length >= 2) {
        final oldest = openEnded.removeAt(0);
        oldest.cancel();
      }
    }

    final session = _RangeSession(
      proxy: this,
      entry: entry,
      reqStart: reqStart,
      reqEnd: reqEnd,
      headerOffset: meta.headerOffset,
      isOpenEndedStream: isOpenEndedStream,
    );
    entry.sessions.add(session);

    // Cancel upstream workers immediately if the client socket drops.
    unawaited(response.done.catchError((_) {}).whenComplete(session.cancel));

    var headersCommitted = false;
    try {
      // Wait for chunk 0 to succeed and pass validation BEFORE committing
      // HTTP 200/206 headers, so upstream failures never send a 0-byte 200 OK.
      await session.ensureFirstChunkReady();
      if (session.isCancelled) {
        return;
      }

      response.statusCode = isPartial ? HttpStatus.partialContent : HttpStatus.ok;
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(HttpHeaders.contentTypeHeader, meta.contentType);
      response.headers.set(
        HttpHeaders.contentLengthHeader,
        requestedBytes.toString(),
      );
      if (isPartial) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $reqStart-$reqEnd/$virtualTotal',
        );
      }
      headersCommitted = true;

      await session.pipeTo(response);
      if (!session.isCancelled) {
        await response.close();
      }
    } catch (err) {
      session.cancel();
      if (!headersCommitted) {
        try {
          response.statusCode = (err is _NonRetryableUpstreamException)
              ? err.statusCode
              : HttpStatus.badGateway;
          await response.close();
        } catch (_) {}
      } else {
        try {
          await response.close();
        } catch (_) {}
      }
    } finally {
      session.cancel();
      entry.sessions.remove(session);
      _recomputeMemoryStats();
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  String _generateToken() {
    final buf = StringBuffer();
    for (var i = 0; i < 24; i++) {
      buf.write(_random.nextInt(16).toRadixString(16));
    }
    return buf.toString();
  }

  static bool _isRedirectStatus(int statusCode) =>
      statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;

  static int? _parseContentRangeTotal(String? header) {
    if (header == null || header.isEmpty) return null;
    final match = _contentRangeTotalRegex.firstMatch(header);
    if (match == null) return null;
    return int.tryParse(match.group(1) ?? '');
  }

  static int? _parseContentRangeStart(String? header) {
    if (header == null || header.isEmpty) return null;
    final match = _contentRangeStartRegex.firstMatch(header);
    if (match == null) return null;
    return int.tryParse(match.group(1) ?? '');
  }

  static ({int start, int end})? _parseByteRange(String header, int total) {
    final match = _byteRangeRegex.firstMatch(header);
    if (match == null) return null;
    final startStr = match.group(1) ?? '';
    final endStr = match.group(2) ?? '';

    if (startStr.isEmpty && endStr.isEmpty) return null;
    if (startStr.isEmpty) {
      final suffix = int.tryParse(endStr);
      if (suffix == null || suffix <= 0) return null;
      final start = max(0, total - suffix);
      return (start: start, end: total - 1);
    }

    final start = int.tryParse(startStr);
    if (start == null || start < 0 || start >= total) return null;
    if (endStr.isEmpty) {
      return (start: start, end: total - 1);
    }
    final rawEnd = int.tryParse(endStr);
    if (rawEnd == null || rawEnd < start) return null;
    return (start: start, end: min(rawEnd, total - 1));
  }

  static Future<Uint8List> _readUpTo(
    HttpClientResponse res,
    int maxBytes, {
    HttpClientRequest? abortRequestOnTruncate,
  }) async {
    final builder = BytesBuilder(copy: false);
    final done = Completer<void>();
    final expectsBoundedEof =
        res.contentLength >= 0 && res.contentLength <= maxBytes;
    var finishedNaturally = false;
    var truncatedEarly = false;
    late StreamSubscription<List<int>> sub;
    sub = res.listen(
      (chunk) {
        if (chunk.isEmpty) return;
        final remaining = maxBytes - builder.length;
        if (remaining <= 0) {
          if (!expectsBoundedEof && !done.isCompleted) {
            truncatedEarly = true;
            done.complete();
          }
          return;
        }
        if (chunk.length <= remaining) {
          builder.add(chunk);
        } else {
          builder.add(chunk.sublist(0, remaining));
          truncatedEarly = true;
        }
        // Only cut off early before `onDone` if upstream is streaming beyond
        // `maxBytes`; when `Content-Length <= maxBytes`, allowing `onDone` to
        // fire returns the warm TCP+TLS socket to `HttpClient`'s idle pool!
        if (builder.length >= maxBytes &&
            !expectsBoundedEof &&
            !done.isCompleted) {
          truncatedEarly = true;
          done.complete();
        }
      },
      onDone: () {
        finishedNaturally = true;
        if (!done.isCompleted) done.complete();
      },
      onError: (Object err) {
        if (!done.isCompleted) done.completeError(err);
      },
      cancelOnError: true,
    );
    try {
      await done.future;
    } finally {
      if (!finishedNaturally) {
        await sub.cancel();
        if (truncatedEarly && abortRequestOnTruncate != null) {
          try {
            abortRequestOnTruncate.abort();
          } catch (_) {}
        }
      }
    }
    return builder.takeBytes();
  }

  Future<void> _handleImagePassthrough(HttpRequest request) async {
    final response = request.response;
    final rawUrl = (request.uri.queryParameters['url'] ?? '').trim();
    final ref = (request.uri.queryParameters['ref'] ?? '').trim();
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      response.statusCode = HttpStatus.badRequest;
      await response.close();
      return;
    }
    try {
      final res = await dohResolver.getBytesWithBypass(
        rawUrl,
        headers: {
          if (ref.isNotEmpty) 'Referer': ref,
          'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
        },
        receiveTimeout: const Duration(seconds: 10),
      );
      response.statusCode = HttpStatus.ok;
      final ct = res.contentType.trim().isNotEmpty
          ? res.contentType
          : 'image/jpeg';
      response.headers.set(HttpHeaders.contentTypeHeader, ct);
      response.headers.set(HttpHeaders.cacheControlHeader, 'max-age=86400');
      response.headers.set(
        HttpHeaders.contentLengthHeader,
        res.bytes.length.toString(),
      );
      response.add(res.bytes);
      await response.close();
    } catch (_) {
      response.statusCode = HttpStatus.badGateway;
      await response.close();
    }
  }

  static void _abortSilently(HttpClientRequest req, HttpClientResponse? res) {
    try {
      req.abort();
    } catch (_) {}
    if (res != null) {
      try {
        final sub = res.listen((_) {}, onError: (_) {});
        unawaited(sub.cancel());
      } catch (_) {}
    }
  }
}

// =============================================================================
// Internal State & Sliding-Window Worker Engine
// =============================================================================

class _UpstreamMeta {
  const _UpstreamMeta({
    required this.supportsRange,
    required this.upstreamContentLength,
    required this.headerOffset,
    required this.contentType,
    this.probeErrorStatus,
    this.doviProfile,
    this.container,
  });

  final bool supportsRange;
  final int? upstreamContentLength;
  final int headerOffset;
  final String contentType;
  final int? probeErrorStatus;
  final int? doviProfile;
  final String? container;

  int? get virtualContentLength {
    final total = upstreamContentLength;
    if (total == null) return null;
    return max(0, total - headerOffset);
  }
}

class _OpenedUpstream {
  const _OpenedUpstream({
    required this.request,
    required this.response,
    required this.finalUri,
  });

  final HttpClientRequest request;
  final HttpClientResponse response;
  final Uri finalUri;
}

class _CancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

class _CancelledException implements Exception {
  const _CancelledException();
}

class _NonRetryableUpstreamException implements Exception {
  const _NonRetryableUpstreamException(this.statusCode);
  final int statusCode;

  @override
  String toString() => 'Upstream returned non-retryable HTTP $statusCode';
}

class _SpeedSample {
  const _SpeedSample(this.timestampMs, this.bytes);
  final int timestampMs;
  final int bytes;
}

class _RollingSpeedMeter {
  static const int _windowMs = 3000;
  final List<_SpeedSample> _samples = [];
  int _head = 0;
  int _windowBytes = 0;

  void record(int bytes) {
    if (bytes <= 0) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _samples.add(_SpeedSample(now, bytes));
    _windowBytes += bytes;
    _prune(now);
  }

  double bytesPerSecond() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _prune(now);
    if (_head >= _samples.length || _windowBytes <= 0) return 0;
    final spanMs = max(now - _samples[_head].timestampMs, 350);
    return _windowBytes * 1000.0 / spanMs;
  }

  void _prune(int now) {
    final cutoff = now - _windowMs;
    final len = _samples.length;
    while (_head < len && _samples[_head].timestampMs < cutoff) {
      _windowBytes -= _samples[_head].bytes;
      _head++;
    }
    if (_head >= len) {
      _samples.clear();
      _head = 0;
      _windowBytes = 0;
    } else if (_head >= 64 && _head * 2 >= len) {
      _samples.removeRange(0, _head);
      _head = 0;
    }
    if (_windowBytes < 0) _windowBytes = 0;
  }
}

class _MirrorState {
  _MirrorState(this.url)
      : host = (Uri.tryParse(url)?.host ?? '').toLowerCase();

  final String url;
  final String host;
  Uri? resolvedUrl;
  int inFlight = 0;
  int consecutiveFailures = 0;
  int cooldownUntilMs = 0;
  double ewmaLatencyMs = 0;

  bool isHealthyAt(int nowMs) => cooldownUntilMs <= nowMs;

  void markSuccess(int elapsedMs) {
    consecutiveFailures = 0;
    cooldownUntilMs = 0;
    final sample = elapsedMs.toDouble();
    ewmaLatencyMs = ewmaLatencyMs == 0 ? sample : (ewmaLatencyMs * 0.7 + sample * 0.3);
  }

  void markFailure(int nowMs) {
    consecutiveFailures++;
    final cooldownSec = consecutiveFailures == 1
        ? 6
        : (consecutiveFailures == 2 ? 15 : 30);
    cooldownUntilMs = nowMs + cooldownSec * 1000;
  }
}

class _RegisteredStream {
  _RegisteredStream({
    required this.token,
    required this.upstreamUrl,
    required List<String> mirrorUrls,
    required Map<String, String> initialHeaders,
    required this.streamConcurrencyCap,
    this.enableAdFilter = false,
    this.adFilterConfig,
    this.proxySegments = true,
  })  : mirrors = [
          for (final u in (mirrorUrls.isEmpty ? [upstreamUrl] : mirrorUrls))
            _MirrorState(u),
        ],
        _baseHeaders = Map<String, String>.from(initialHeaders),
        _cleanBaseHeaders = <String, String>{},
        effectiveConcurrency = streamConcurrencyCap {
    for (final entry in _baseHeaders.entries) {
      final lower = entry.key.toLowerCase();
      if (lower == 'cookie') {
        _cookie = entry.value;
      } else if (lower != 'range') {
        _cleanBaseHeaders[entry.key] = entry.value;
      }
    }
  }

  final String token;
  final String upstreamUrl;
  final List<_MirrorState> mirrors;
  final int streamConcurrencyCap;
  final bool enableAdFilter;
  final M3u8AdFilterConfig? adFilterConfig;
  final bool proxySegments;
  final Map<String, String> _baseHeaders;
  final Map<String, String> _cleanBaseHeaders;
  final _RollingSpeedMeter speedMeter = _RollingSpeedMeter();
  final List<_RangeSession> sessions = [];
  final Set<void Function()> passthroughCancels = {};

  final LinkedHashMap<String, ({Uint8List bytes, int expiresAtMs})>
      _vodPlaylistCache =
      LinkedHashMap<String, ({Uint8List bytes, int expiresAtMs})>();
  int _vodPlaylistCachedBytes = 0;

  final LinkedHashMap<
      String,
      ({
        Uint8List bytes,
        String contentType,
        int expiresAtMs,
      })> _hlsKeyCache = LinkedHashMap<
      String,
      ({
        Uint8List bytes,
        String contentType,
        int expiresAtMs,
      })>();

  Uint8List? readCachedVodPlaylist(String targetUrl) {
    final hit = _vodPlaylistCache.remove(targetUrl);
    if (hit == null) return null;
    if (hit.expiresAtMs <= DateTime.now().millisecondsSinceEpoch) {
      _vodPlaylistCachedBytes =
          max(0, _vodPlaylistCachedBytes - hit.bytes.length);
      return null;
    }
    _vodPlaylistCache[targetUrl] = hit;
    return hit.bytes;
  }

  void storeCachedVodPlaylist(String targetUrl, Uint8List bytes) {
    if (disposed ||
        bytes.isEmpty ||
        bytes.length > LocalStreamProxy._maxCachedVodPlaylistBytesPerStream) {
      return;
    }
    final prev = _vodPlaylistCache.remove(targetUrl);
    if (prev != null) {
      _vodPlaylistCachedBytes =
          max(0, _vodPlaylistCachedBytes - prev.bytes.length);
    }
    while (_vodPlaylistCache.isNotEmpty &&
        (_vodPlaylistCache.length >=
                LocalStreamProxy._maxCachedVodPlaylistsPerStream ||
            _vodPlaylistCachedBytes + bytes.length >
                LocalStreamProxy._maxCachedVodPlaylistBytesPerStream)) {
      final oldestKey = _vodPlaylistCache.keys.first;
      final removed = _vodPlaylistCache.remove(oldestKey);
      if (removed != null) {
        _vodPlaylistCachedBytes =
            max(0, _vodPlaylistCachedBytes - removed.bytes.length);
      }
    }
    _vodPlaylistCache[targetUrl] = (
      bytes: bytes,
      expiresAtMs: DateTime.now().millisecondsSinceEpoch +
          LocalStreamProxy._vodPlaylistCacheTtlMs,
    );
    _vodPlaylistCachedBytes += bytes.length;
  }

  ({Uint8List bytes, String contentType})? readCachedHlsKey(String keyUrl) {
    final hit = _hlsKeyCache.remove(keyUrl);
    if (hit == null) return null;
    if (hit.expiresAtMs <= DateTime.now().millisecondsSinceEpoch) {
      return null;
    }
    _hlsKeyCache[keyUrl] = hit;
    return (bytes: hit.bytes, contentType: hit.contentType);
  }

  void storeCachedHlsKey(
    String keyUrl,
    Uint8List bytes,
    String contentType,
  ) {
    if (disposed ||
        bytes.isEmpty ||
        bytes.length > LocalStreamProxy._maxCacheableHlsKeyBytes) {
      return;
    }
    _hlsKeyCache.remove(keyUrl);
    if (_hlsKeyCache.length >= LocalStreamProxy._maxCachedHlsKeysPerStream) {
      _hlsKeyCache.remove(_hlsKeyCache.keys.first);
    }
    _hlsKeyCache[keyUrl] = (
      bytes: bytes,
      contentType: contentType,
      expiresAtMs: DateTime.now().millisecondsSinceEpoch +
          LocalStreamProxy._hlsKeyCacheTtlMs,
    );
  }

  int _rrCursor = 0;
  int effectiveConcurrency;
  int? doviProfile;
  String? container;
  String _cookie = '';

  bool get hasMultipleMirrors => mirrors.length > 1;

  bool get hasHealthyAlternate {
    final now = DateTime.now().millisecondsSinceEpoch;
    var healthy = 0;
    for (final m in mirrors) {
      if (m.isHealthyAt(now)) healthy++;
    }
    return healthy > 0;
  }

  ({_MirrorState mirror, int index}) acquireMirrorForAttempt({
    Set<int>? avoidIndices,
  }) {
    if (mirrors.length == 1) {
      final only = mirrors.first;
      only.inFlight++;
      return (mirror: only, index: 0);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final n = mirrors.length;

    int? pickFrom({required bool respectCooldown, required bool respectAvoid}) {
      int? bestIdx;
      var bestScore = 1 << 30;
      for (var step = 0; step < n; step++) {
        final idx = (_rrCursor + step) % n;
        if (respectAvoid && avoidIndices != null && avoidIndices.contains(idx)) {
          continue;
        }
        final m = mirrors[idx];
        if (respectCooldown && !m.isHealthyAt(now)) continue;
        final score = m.inFlight;
        if (score < bestScore) {
          bestScore = score;
          bestIdx = idx;
          if (score == 0) break;
        }
      }
      return bestIdx;
    }

    var picked = pickFrom(respectCooldown: true, respectAvoid: true);
    picked ??= pickFrom(respectCooldown: true, respectAvoid: false);
    if (picked == null) {
      // Every mirror entered cooldown: clear cooldowns gracefully so playback recovers.
      for (final m in mirrors) {
        m.cooldownUntilMs = 0;
      }
      picked = pickFrom(respectCooldown: false, respectAvoid: true) ?? 0;
    }

    _rrCursor = (picked + 1) % n;
    final chosen = mirrors[picked];
    chosen.inFlight++;
    return (mirror: chosen, index: picked);
  }

  void releaseMirror(_MirrorState mirror) {
    if (mirror.inFlight > 0) mirror.inFlight--;
  }

  bool get needsHlsRewrite =>
      enableAdFilter ||
      _baseHeaders.isNotEmpty ||
      upstreamUrl.toLowerCase().contains('/api/streaming');
  Uri? resolvedUrl;
  Uint8List? headCache;
  _UpstreamMeta? meta;
  Future<_UpstreamMeta>? probeFuture;
  _CancellationToken? probeCancelToken;
  Set<HttpClientRequest>? probeRequests;
  bool disposed = false;

  void backOffConcurrency() {
    if (effectiveConcurrency > 1) {
      effectiveConcurrency = max(1, effectiveConcurrency ~/ 2);
    }
  }

  Map<String, String> buildUpstreamHeaders(Map<String, String> extra) {
    final out = Map<String, String>.of(_cleanBaseHeaders);
    if (_cookie.isNotEmpty) {
      out['Cookie'] = _cookie;
    }
    if (extra.isNotEmpty) {
      out.addAll(extra);
    }
    return out;
  }

  void absorbSetCookies(List<String>? setCookies) {
    if (setCookies == null || setCookies.isEmpty) return;
    final merged = kineo_http.HttpClient.mergeSetCookieHeaders(
      setCookies,
      existingCookie: _cookie,
    );
    if (merged.isNotEmpty) {
      _cookie = merged;
    }
  }

  void dispose() {
    if (disposed) return;
    disposed = true;
    headCache = null;
    _vodPlaylistCache.clear();
    _vodPlaylistCachedBytes = 0;
    _hlsKeyCache.clear();
    probeCancelToken?.cancel();
    if (probeRequests != null) {
      for (final req in probeRequests!.toList()) {
        try {
          req.abort();
        } catch (_) {}
      }
      probeRequests!.clear();
    }
    for (final cancel in passthroughCancels.toList()) {
      cancel();
    }
    passthroughCancels.clear();
    for (final session in sessions.toList()) {
      session.cancel();
    }
    sessions.clear();
  }
}

class _RangeSession {
  _RangeSession({
    required this.proxy,
    required this.entry,
    required this.reqStart,
    required this.reqEnd,
    required this.headerOffset,
    required this.isOpenEndedStream,
  }) {
    final totalLen = reqEnd - reqStart + 1;
    if (totalLen <= proxy.firstChunkSize) {
      _totalChunks = 1;
    } else {
      final remaining = totalLen - proxy.firstChunkSize;
      _totalChunks = 1 + ((remaining + proxy.chunkSize - 1) ~/ proxy.chunkSize);
    }
  }

  final LocalStreamProxy proxy;
  final _RegisteredStream entry;
  final int reqStart;
  final int reqEnd;
  final int headerOffset;
  final bool isOpenEndedStream;

  late final int _totalChunks;
  final _CancellationToken _cancelToken = _CancellationToken();
  final Set<HttpClientRequest> _activeRequests = {};
  final Set<StreamSubscription<List<int>>> _activeSubs = {};
  final Map<int, Uint8List> _completedChunks = {};

  int _nextWriteIndex = 0;
  int _nextScheduleIndex = 0;
  int inFlightCount = 0;
  int _inFlightBytes = 0;
  int cachedBytes = 0;
  Object? _fatalError;
  Completer<void>? _waiter;

  bool get isCancelled => _cancelToken.isCancelled;

  int _chunkStart(int index) {
    if (index == 0) return reqStart;
    return reqStart + proxy.firstChunkSize + (index - 1) * proxy.chunkSize;
  }

  int _chunkEnd(int index) {
    final start = _chunkStart(index);
    final size = index == 0 ? proxy.firstChunkSize : proxy.chunkSize;
    return min(start + size - 1, reqEnd);
  }

  /// Ensures chunk 0 is downloaded and validated before HTTP 200/206 response
  /// headers are committed to `libmpv`.
  Future<void> ensureFirstChunkReady() async {
    _pumpWorkers();
    while (!_cancelToken.isCancelled && !_completedChunks.containsKey(0)) {
      if (_fatalError != null) {
        throw _fatalError!;
      }
      _pumpWorkers();
      await _waitForSignal();
    }
    if (!_cancelToken.isCancelled && _fatalError != null) {
      throw _fatalError!;
    }
  }

  Future<void> pipeTo(HttpResponse response) async {
    _pumpWorkers();

    while (!_cancelToken.isCancelled && _nextWriteIndex < _totalChunks) {
      final chunk = _completedChunks.remove(_nextWriteIndex);
      if (chunk == null) {
        if (_fatalError != null) {
          throw _fatalError!;
        }
        _pumpWorkers();
        await _waitForSignal();
        continue;
      }

      cachedBytes -= chunk.length;
      if (cachedBytes < 0) cachedBytes = 0;
      proxy._recomputeMemoryStats();
      _nextWriteIndex++;

      // Refill sliding window immediately before flushing to client.
      _pumpWorkers();

      try {
        response.add(chunk);
        await response.flush();
      } catch (_) {
        cancel();
        return;
      }
    }

    if (!_cancelToken.isCancelled && _fatalError != null) {
      throw _fatalError!;
    }
  }

  void _pumpWorkers() {
    if (_cancelToken.isCancelled || entry.disposed || _fatalError != null) {
      return;
    }

    final allowedConcurrency =
        min(entry.streamConcurrencyCap, max(1, entry.effectiveConcurrency));
    final windowChunks = entry.hasMultipleMirrors
        ? max(proxy.maxBufferedChunks, allowedConcurrency + 4)
        : proxy.maxBufferedChunks;

    while (!_cancelToken.isCancelled &&
        _nextScheduleIndex < _totalChunks &&
        inFlightCount < allowedConcurrency &&
        _nextScheduleIndex < _nextWriteIndex + windowChunks) {
      final idx = _nextScheduleIndex;
      final vStart = _chunkStart(idx);
      final vEnd = _chunkEnd(idx);
      final len = vEnd - vStart + 1;

      final projected = proxy.currentBufferedBytes + _inFlightBytes + len;
      if (projected > proxy.maxMemoryBytes && idx > _nextWriteIndex) {
        break;
      }

      _nextScheduleIndex++;
      inFlightCount++;
      _inFlightBytes += len;
      unawaited(
        _downloadChunk(
          idx,
          vStart + headerOffset,
          vEnd + headerOffset,
          len,
        ),
      );
    }
  }

  Future<void> _downloadChunk(
    int index,
    int upstreamStart,
    int upstreamEnd,
    int expectedLen,
  ) async {
    try {
      final data =
          await _fetchChunkWithRetry(upstreamStart, upstreamEnd, expectedLen);
      inFlightCount--;
      _inFlightBytes = max(0, _inFlightBytes - expectedLen);

      if (_cancelToken.isCancelled || entry.disposed) return;

      if (entry.doviProfile == null) {
        final found = LocalStreamProxy.detectDoviProfileFromBytes(data);
        if (found != null) {
          entry.doviProfile = found;
        }
      }

      _completedChunks[index] = data;
      cachedBytes += data.length;
      proxy._recomputeMemoryStats();
      _signalWaiter();
      _pumpWorkers();
    } on _CancelledException {
      inFlightCount--;
      _inFlightBytes = max(0, _inFlightBytes - expectedLen);
    } catch (err) {
      inFlightCount--;
      _inFlightBytes = max(0, _inFlightBytes - expectedLen);
      if (!_cancelToken.isCancelled) {
        _fatalError ??= err;
        cancel();
      }
    }
  }

  Future<Uint8List> _fetchChunkWithRetry(
    int upstreamStart,
    int upstreamEnd,
    int expectedLen,
  ) async {
    Object? lastError;
    final avoidMirrors = <int>{};
    for (var attempt = 0; attempt <= proxy.maxChunkRetries; attempt++) {
      if (_cancelToken.isCancelled || entry.disposed) {
        throw const _CancelledException();
      }
      if (attempt > 0) {
        final hasHealthyAlt = entry.hasMultipleMirrors && entry.hasHealthyAlternate;
        // Immediate switch if another mirror CDN is healthy; exponential wait otherwise.
        final backoffMs = hasHealthyAlt
            ? min(250, 50 * attempt)
            : min(3000, 250 * (1 << (attempt - 1)));
        await Future<void>.delayed(Duration(milliseconds: backoffMs));
        if (_cancelToken.isCancelled || entry.disposed) {
          throw const _CancelledException();
        }
      }

      final lease = entry.acquireMirrorForAttempt(avoidIndices: avoidMirrors);
      final mirror = lease.mirror;
      final mirrorIdx = lease.index;
      final startedMs = DateTime.now().millisecondsSinceEpoch;
      HttpClientRequest? activeReq;
      StreamSubscription<List<int>>? sub;
      try {
        final targetOverride = (attempt == 0 && mirror.resolvedUrl != null)
            ? mirror.resolvedUrl.toString()
            : mirror.url;
        final opened = await proxy._openUpstreamWithRedirects(
          entry,
          extraHeaders: {'Range': 'bytes=$upstreamStart-$upstreamEnd'},
          cancelToken: _cancelToken,
          activeRequests: _activeRequests,
          preferResolvedUrl: attempt == 0 && entry.resolvedUrl != null,
          targetUrlOverride: targetOverride,
        );
        activeReq = opened.request;
        final res = opened.response;

        // Hard non-retryable auth / missing resource errors.
        if (res.statusCode == HttpStatus.notFound ||
            res.statusCode == HttpStatus.gone ||
            res.statusCode == HttpStatus.unauthorized) {
          LocalStreamProxy._abortSilently(activeReq, res);
          _activeRequests.remove(activeReq);
          if (mirror.resolvedUrl != null && attempt == 0) {
            mirror.resolvedUrl = null;
            continue;
          }
          if (entry.hasMultipleMirrors) {
            mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
            avoidMirrors.add(mirrorIdx);
            if (entry.hasHealthyAlternate) {
              lastError = _NonRetryableUpstreamException(res.statusCode);
              continue;
            }
          }
          throw _NonRetryableUpstreamException(res.statusCode);
        }

        // Concurrency throttle / risk-control responses (403 / 429 / 503 / 502):
        // isolate failing mirror immediately & back off concurrency when pool-wide.
        if (res.statusCode == HttpStatus.forbidden ||
            res.statusCode == HttpStatus.tooManyRequests ||
            res.statusCode == HttpStatus.serviceUnavailable ||
            res.statusCode == HttpStatus.badGateway) {
          final status = res.statusCode;
          LocalStreamProxy._abortSilently(activeReq, res);
          _activeRequests.remove(activeReq);
          mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
          avoidMirrors.add(mirrorIdx);
          if (mirror.resolvedUrl != null && status == HttpStatus.forbidden) {
            mirror.resolvedUrl = null;
          }
          if (!entry.hasMultipleMirrors || !entry.hasHealthyAlternate) {
            entry.backOffConcurrency();
          }
          lastError = _NonRetryableUpstreamException(status);
          continue;
        }

        if (res.statusCode != HttpStatus.partialContent &&
            !(res.statusCode == HttpStatus.ok && upstreamStart == 0)) {
          LocalStreamProxy._abortSilently(activeReq, res);
          _activeRequests.remove(activeReq);
          throw HttpException(
            'Unexpected status ${res.statusCode} for range $upstreamStart-$upstreamEnd',
          );
        }

        // Reject text/html or application/json error pages even if upstream returned 200/206.
        final respCt = res.headers.value(HttpHeaders.contentTypeHeader);
        if (LocalStreamProxy._isErrorContentType(respCt)) {
          LocalStreamProxy._abortSilently(activeReq, res);
          _activeRequests.remove(activeReq);
          mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
          avoidMirrors.add(mirrorIdx);
          if (!entry.hasMultipleMirrors || !entry.hasHealthyAlternate) {
            entry.backOffConcurrency();
          }
          throw HttpException(
            'Rejected non-media Content-Type ($respCt) for range $upstreamStart-$upstreamEnd',
          );
        }

        // Verify Content-Range start matches requested upstreamStart when 206.
        if (res.statusCode == HttpStatus.partialContent) {
          final crStart = LocalStreamProxy._parseContentRangeStart(
            res.headers.value(HttpHeaders.contentRangeHeader),
          );
          if (crStart != null && crStart != upstreamStart) {
            LocalStreamProxy._abortSilently(activeReq, res);
            _activeRequests.remove(activeReq);
            throw HttpException(
              'Mismatched Content-Range start $crStart != $upstreamStart',
            );
          }
        }

        if (opened.finalUri.toString() != mirror.url) {
          mirror.resolvedUrl = opened.finalUri;
        }

        final buffer = Uint8List(expectedLen);
        var offset = 0;
        final done = Completer<void>();
        // When upstream sends an exact bounded 206 `Content-Length == expectedLen`,
        // allow `onDone` to complete `done` instead of cancelling `sub` inside
        // `onData` so `dart:io` returns the warm TCP+TLS socket to `HttpClient`'s
        // keep-alive pool (eliminating 100% of per-chunk TCP/TLS handshakes!).
        final expectsExactEof =
            res.contentLength >= 0 && res.contentLength <= expectedLen;
        var finishedNaturally = false;

        sub = res.listen(
          (piece) {
            if (_cancelToken.isCancelled || entry.disposed) {
              if (!done.isCompleted) {
                done.completeError(const _CancelledException());
              }
              return;
            }
            if (piece.isEmpty) return;
            entry.speedMeter.record(piece.length);
            final remaining = expectedLen - offset;
            if (remaining <= 0) {
              if (!expectsExactEof && !done.isCompleted) done.complete();
              return;
            }
            final toCopy = piece.length <= remaining ? piece.length : remaining;
            buffer.setRange(offset, offset + toCopy, piece, 0);
            offset += toCopy;
            if (offset >= expectedLen &&
                !expectsExactEof &&
                !done.isCompleted) {
              done.complete();
            }
          },
          onDone: () {
            finishedNaturally = true;
            if (!done.isCompleted) done.complete();
          },
          onError: (Object e) {
            if (!done.isCompleted) done.completeError(e);
          },
          cancelOnError: true,
        );
        _activeSubs.add(sub);

        await done.future.timeout(proxy.chunkTimeout);

        _activeSubs.remove(sub);
        if (!finishedNaturally) {
          await sub.cancel();
          if (offset >= expectedLen) {
            // Oversized response (e.g. 200 OK full body on byte 0): abort tail.
            try {
              activeReq.abort();
            } catch (_) {}
          }
        }
        _activeRequests.remove(activeReq);

        if (offset < expectedLen) {
          mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
          avoidMirrors.add(mirrorIdx);
          throw HttpException(
            'Truncated chunk $upstreamStart-$upstreamEnd: got $offset/$expectedLen bytes',
          );
        }
        mirror.markSuccess(DateTime.now().millisecondsSinceEpoch - startedMs);
        return buffer;
      } on _CancelledException {
        if (sub != null) {
          _activeSubs.remove(sub);
          unawaited(sub.cancel());
        }
        if (activeReq != null) {
          _activeRequests.remove(activeReq);
          try {
            activeReq.abort();
          } catch (_) {}
        }
        rethrow;
      } on _NonRetryableUpstreamException {
        rethrow;
      } catch (e) {
        if (sub != null) {
          _activeSubs.remove(sub);
          unawaited(sub.cancel());
        }
        if (activeReq != null) {
          _activeRequests.remove(activeReq);
          try {
            activeReq.abort();
          } catch (_) {}
        }
        mirror.markFailure(DateTime.now().millisecondsSinceEpoch);
        avoidMirrors.add(mirrorIdx);
        lastError = e;
      } finally {
        entry.releaseMirror(mirror);
      }
    }

    throw lastError ?? const HttpException('Failed to download range chunk');
  }

  void cancel() {
    if (_cancelToken.isCancelled) return;
    _cancelToken.cancel();

    for (final sub in _activeSubs.toList()) {
      unawaited(sub.cancel());
    }
    _activeSubs.clear();

    for (final req in _activeRequests.toList()) {
      try {
        req.abort();
      } catch (_) {}
    }
    _activeRequests.clear();

    _completedChunks.clear();
    cachedBytes = 0;
    proxy._recomputeMemoryStats();
    _signalWaiter();
  }

  void _signalWaiter() {
    final w = _waiter;
    if (w != null && !w.isCompleted) {
      _waiter = null;
      w.complete();
    }
  }

  Future<void> _waitForSignal() {
    _waiter ??= Completer<void>();
    return _waiter!.future;
  }
}
