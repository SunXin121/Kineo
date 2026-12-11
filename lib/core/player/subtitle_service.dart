import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:html/parser.dart' as html_parser;

import '../cloud/cloud_subtitle_matcher.dart';
import '../models/playback_models.dart';
import '../storage/storage_service.dart';
import '../utils/http_client.dart' as kineo_http;

/// Candidate subtitle item returned by [SubtitleService.searchOnlineSubtitles].
class OnlineSubtitleItem {
  const OnlineSubtitleItem({
    required this.id,
    required this.title,
    required this.fileName,
    this.language = '',
    this.format = 'srt',
    required this.source,
    this.downloadUrl = '',
    this.detailUrl = '',
    this.downloads = 0,
    this.rating = 0.0,
    this.headers = const {},
  });

  final String id;
  final String title;
  final String fileName;
  final String language;
  final String format;
  final String source;
  final String downloadUrl;
  final String detailUrl;
  final int downloads;
  final double rating;
  final Map<String, String> headers;

  String get displayLabel {
    final ext = format.trim().toUpperCase();
    final lang = language.trim();
    final parts = <String>[
      if (lang.isNotEmpty) lang,
      if (ext.isNotEmpty) ext,
      source,
    ];
    return parts.join(' · ');
  }
}

/// Manages local subtitle import, custom HTTP(S) subtitle loading, and
/// multi-provider online subtitle search + download with automatic UTF-16/BOM
/// normalization and GZIP/ZIP unpacking.
class SubtitleService {
  SubtitleService({
    required this.storage,
    kineo_http.HttpClient? httpClient,
    this.searchTimeout = const Duration(seconds: 6),
    this.downloadTimeout = const Duration(seconds: 12),
    this.assrtToken = '',
  }) : _http = httpClient ?? kineo_http.HttpClient();

  static const int maxSubtitleBytes = 16 * 1024 * 1024; // 16 MB safety cap

  static const List<String> pickerExtensions = [
    'srt',
    'ass',
    'ssa',
    'vtt',
    'sup',
    'sub',
  ];

  final StorageService storage;
  final kineo_http.HttpClient _http;
  final Duration searchTimeout;
  final Duration downloadTimeout;
  final String assrtToken;

  // ---------------------------------------------------------------------------
  // 1. Local Subtitle Picker & Byte Import
  // ---------------------------------------------------------------------------

  /// Opens the native file picker for `.srt`, `.ass`, `.ssa`, `.vtt`, `.sup`,
  /// `.sub` subtitle files, normalizes UTF-16/UTF-8 BOM encoding, caches the
  /// normalized file locally, and returns a playable [SubtitleTrack].
  ///
  /// Returns `null` if the user cancels file selection.
  Future<SubtitleTrack?> pickLocalSubtitle({String? dialogTitle}) async {
    final isDesktop =
        Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    final picked = await FilePicker.pickFile(
      dialogTitle: dialogTitle ?? '选择本地字幕文件',
      type: isDesktop ? FileType.custom : FileType.any,
      allowedExtensions: isDesktop ? pickerExtensions : null,
    );
    if (picked == null) return null;

    final fileName = picked.name.trim().isNotEmpty
        ? picked.name.trim()
        : _fileNameFromUri(picked.uri);
    final ext = _extractSupportedExtension(fileName);
    if (ext.isEmpty) {
      throw FormatException(
        '不支持的字幕格式（仅支持 ${pickerExtensions.map((e) => '.$e').join(' / ')}）',
      );
    }

    Uint8List bytes;
    try {
      bytes = await picked.readAsBytes();
    } catch (_) {
      if (picked.uri.scheme == 'file') {
        bytes = await File(picked.uri.toFilePath()).readAsBytes();
      } else {
        rethrow;
      }
    }

    if (bytes.isEmpty) {
      throw const FormatException('所选字幕文件内容为空');
    }
    if (bytes.length > maxSubtitleBytes) {
      throw const FormatException('字幕文件超过 16 MB 大小限制');
    }

    return importSubtitleBytes(
      bytes: bytes,
      fileName: fileName,
    );
  }

  /// Normalizes [bytes] (stripping UTF-8 BOM / transcoding UTF-16LE & UTF-16BE
  /// to UTF-8 via [CloudSubtitleMatcher.normalizeSubtitleBytes]), persists the
  /// file into Kineo's local subtitle cache, and returns a [SubtitleTrack].
  Future<SubtitleTrack> importSubtitleBytes({
    required Uint8List bytes,
    required String fileName,
    String? title,
    String? cacheKeyOverride,
  }) async {
    if (bytes.isEmpty) {
      throw const FormatException('字幕内容为空');
    }
    if (bytes.length > maxSubtitleBytes) {
      throw const FormatException('字幕文件超过 16 MB 大小限制');
    }

    final cleanName = fileName.trim().isNotEmpty ? fileName.trim() : 'subtitle.srt';
    var ext = _extractSupportedExtension(cleanName);
    if (ext.isEmpty) {
      ext = _sniffTextSubtitleExtension(bytes);
    }
    final effectiveFileName =
        cleanName.toLowerCase().endsWith(ext) ? cleanName : '$cleanName$ext';

    final normalized = CloudSubtitleMatcher.normalizeSubtitleBytes(
      bytes,
      effectiveFileName,
    );

    final cacheKey = cacheKeyOverride ??
        'local::$effectiveFileName::${normalized.length}::${_fnv1a64(normalized)}';
    final cachedFile = await storage.writeCachedSubtitleFile(
      cacheKey,
      ext,
      normalized,
    );

    final format = ext.startsWith('.') ? ext.substring(1) : ext;
    final displayTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : CloudSubtitleMatcher.buildDisplayLabel(effectiveFileName);

    return SubtitleTrack(
      title: displayTitle,
      url: cachedFile.path,
      language: CloudSubtitleMatcher.inferLanguageCode(effectiveFileName),
      format: format,
      isExternal: true,
    );
  }

  // ---------------------------------------------------------------------------
  // 2. Load Subtitle From Custom HTTP(S) URL
  // ---------------------------------------------------------------------------

  /// Downloads a subtitle file from a custom HTTP(S) [url], transparently
  /// unpacks GZIP/ZIP payloads when needed, normalizes encoding, caches locally,
  /// and returns a usable [SubtitleTrack].
  Future<SubtitleTrack> loadSubtitleFromUrl(
    String url, {
    String? title,
    String? fileNameHint,
    Map<String, String>? headers,
  }) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const FormatException('请输入有效的 http:// 或 https:// 字幕链接');
    }

    final rawBytes = await _http.getBytes(
      trimmed,
      headers: headers,
      receiveTimeout: downloadTimeout,
      maxBytes: maxSubtitleBytes,
    );
    if (rawBytes.isEmpty) {
      throw const FormatException('远程字幕内容为空');
    }

    final unpacked = unpackSubtitlePayload(
      rawBytes,
      fileNameHint: fileNameHint ?? _fileNameFromUri(uri),
    );

    return importSubtitleBytes(
      bytes: unpacked.bytes,
      fileName: unpacked.fileName,
      title: title,
      cacheKeyOverride: 'url::$trimmed',
    );
  }

  // ---------------------------------------------------------------------------
  // 3. Multi-Provider Online Subtitle Search & Download
  // ---------------------------------------------------------------------------

  /// Searches public online subtitle databases (OpenSubtitles REST, Assrt,
  /// SubHD) concurrently with strict timeouts and graceful error handling.
  /// Never throws on upstream outage; returns ranked, deduplicated results.
  Future<List<OnlineSubtitleItem>> searchOnlineSubtitles(
    String query, {
    String language = 'zh',
    int limit = 25,
  }) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return const [];

    final futures = <Future<List<OnlineSubtitleItem>>>[
      _searchOpenSubtitles(cleaned, language: language)
          .timeout(searchTimeout, onTimeout: () => const []),
      _searchAssrt(cleaned).timeout(searchTimeout, onTimeout: () => const []),
      _searchSubHd(cleaned).timeout(searchTimeout, onTimeout: () => const []),
    ];

    final batches = await Future.wait(
      futures.map((f) => f.catchError((_) => const <OnlineSubtitleItem>[])),
    );

    final merged = <OnlineSubtitleItem>[];
    final seen = <String>{};
    for (final batch in batches) {
      for (final item in batch) {
        final dedupKey =
            '${item.source}::${item.downloadUrl.isNotEmpty ? item.downloadUrl : item.id}::${item.fileName.toLowerCase()}';
        if (seen.add(dedupKey)) {
          merged.add(item);
        }
      }
    }

    merged.sort((a, b) {
      final scoreCmp =
          _rankOnlineSubtitle(b, language).compareTo(_rankOnlineSubtitle(a, language));
      if (scoreCmp != 0) return scoreCmp;
      return b.downloads.compareTo(a.downloads);
    });

    if (merged.length > limit) {
      return List<OnlineSubtitleItem>.unmodifiable(merged.take(limit));
    }
    return List<OnlineSubtitleItem>.unmodifiable(merged);
  }

  /// Downloads, unpacks, normalizes, and caches an [OnlineSubtitleItem]
  /// selected from [searchOnlineSubtitles], returning a playable [SubtitleTrack].
  Future<SubtitleTrack> downloadOnlineSubtitle(OnlineSubtitleItem item) async {
    var downloadUrl = item.downloadUrl.trim();
    var fileName = item.fileName.trim();

    if (downloadUrl.isEmpty && item.detailUrl.trim().isNotEmpty) {
      final resolved = await _resolveDetailDownloadUrl(item);
      if (resolved != null) {
        downloadUrl = resolved.downloadUrl;
        if (resolved.fileName.isNotEmpty) {
          fileName = resolved.fileName;
        }
      }
    }

    if (downloadUrl.isEmpty) {
      throw FormatException(
        '该字幕来自 ${item.source}，暂未获取到直链下载地址（可能需要网页验证）',
      );
    }

    final displayTitle = item.title.trim().isNotEmpty
        ? '${item.title.trim()} (${item.format.toUpperCase()})'
        : null;

    return loadSubtitleFromUrl(
      downloadUrl,
      title: displayTitle,
      fileNameHint: fileName.isNotEmpty ? fileName : 'subtitle.${item.format}',
      headers: item.headers.isNotEmpty ? item.headers : null,
    );
  }

  // ---------------------------------------------------------------------------
  // Provider Adapters
  // ---------------------------------------------------------------------------

  Future<List<OnlineSubtitleItem>> _searchOpenSubtitles(
    String query, {
    required String language,
  }) async {
    final encoded = Uri.encodeComponent(query);
    final langCodes =
        language.toLowerCase().startsWith('en') ? 'eng,chi' : 'chi,zht,zhe,eng';
    final url =
        'https://rest.opensubtitles.org/search/query-$encoded/sublanguageid-$langCodes';
    final raw = await _http.getJson(
      url,
      headers: const {
        'X-User-Agent': 'TemporaryUserAgent',
        'Accept': 'application/json',
      },
      receiveTimeout: searchTimeout,
    );
    return parseOpenSubtitlesJson(raw);
  }

  Future<List<OnlineSubtitleItem>> _searchAssrt(String query) async {
    if (assrtToken.trim().isNotEmpty) {
      final url = 'https://api.assrt.net/v1/sub/search';
      final raw = await _http.getJson(
        url,
        queryParameters: {
          'token': assrtToken.trim(),
          'q': query,
          'cnt': 15,
          'pos': 0,
        },
        receiveTimeout: searchTimeout,
      );
      return parseAssrtSearchJson(raw);
    }

    final encoded = Uri.encodeQueryComponent(query);
    final html = await _http.getText(
      'https://secure.assrt.net/sub/?searchword=$encoded',
      receiveTimeout: searchTimeout,
    );
    return parseAssrtSearchHtml(html);
  }

  Future<List<OnlineSubtitleItem>> _searchSubHd(String query) async {
    final encoded = Uri.encodeComponent(query);
    final html = await _http.getText(
      'https://subhd.tv/search/$encoded',
      headers: const {'Referer': 'https://subhd.tv/'},
      receiveTimeout: searchTimeout,
    );
    return parseSubHdSearchHtml(html);
  }

  Future<({String downloadUrl, String fileName})?> _resolveDetailDownloadUrl(
    OnlineSubtitleItem item,
  ) async {
    final detailUrl = item.detailUrl.trim();
    if (detailUrl.isEmpty) return null;

    // Assrt API detail lookup if token is present.
    if (item.source == 'Assrt' && assrtToken.trim().isNotEmpty) {
      final id = item.id.replaceFirst('assrt_', '');
      final raw = await _http.getJson(
        'https://api.assrt.net/v1/sub/detail',
        queryParameters: {'token': assrtToken.trim(), 'id': id},
        receiveTimeout: searchTimeout,
      );
      if (raw is Map && raw['sub'] is Map) {
        final subs = (raw['sub'] as Map)['subs'];
        if (subs is List && subs.isNotEmpty && subs.first is Map) {
          final first = subs.first as Map;
          final direct = (first['url'] ?? '').toString().trim();
          final fn = (first['filename'] ?? '').toString().trim();
          if (direct.isNotEmpty) {
            return (downloadUrl: direct, fileName: fn);
          }
        }
      }
      return null;
    }

    // Generic HTML detail page inspection for direct subtitle links.
    final html = await _http.getText(
      detailUrl,
      headers: item.headers.isNotEmpty ? item.headers : null,
      receiveTimeout: searchTimeout,
    );
    final doc = html_parser.parse(html);
    final baseUri = Uri.parse(detailUrl);
    for (final anchor in doc.querySelectorAll('a[href]')) {
      final href = (anchor.attributes['href'] ?? '').trim();
      if (href.isEmpty) continue;
      final lower = href.toLowerCase();
      if (lower.contains('.srt') ||
          lower.contains('.ass') ||
          lower.contains('.ssa') ||
          lower.contains('.vtt') ||
          lower.contains('.zip') ||
          lower.contains('/download/')) {
        final resolved = baseUri.resolve(href);
        return (
          downloadUrl: resolved.toString(),
          fileName: _fileNameFromUri(resolved),
        );
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Pure Parsers & Archive Unpackers (Unit-Testable)
  // ---------------------------------------------------------------------------

  /// Parses OpenSubtitles REST search JSON array into [OnlineSubtitleItem]s.
  static List<OnlineSubtitleItem> parseOpenSubtitlesJson(dynamic decoded) {
    if (decoded is! List) return const [];
    final out = <OnlineSubtitleItem>[];
    for (final entry in decoded) {
      if (entry is! Map) continue;
      final m = Map<String, dynamic>.from(entry);
      final fileName = (m['SubFileName'] ?? '').toString().trim();
      final dlUrl = (m['SubDownloadLink'] ?? '').toString().trim();
      if (fileName.isEmpty || dlUrl.isEmpty) continue;
      final format = (m['SubFormat'] ?? '').toString().trim().toLowerCase();
      final effectiveFmt = format.isNotEmpty
          ? format
          : _extractSupportedExtension(fileName).replaceFirst('.', '');
      if (effectiveFmt.isEmpty) continue;
      final title = (m['MovieReleaseName'] ?? m['MovieName'] ?? fileName)
          .toString()
          .trim();
      final lang = (m['LanguageName'] ?? m['ISO639'] ?? '').toString().trim();
      final downloads = int.tryParse((m['SubDownloadsCnt'] ?? '0').toString()) ?? 0;
      final rating = double.tryParse((m['SubRating'] ?? '0').toString()) ?? 0.0;
      final id = (m['IDSubtitleFile'] ?? m['IDSubtitle'] ?? dlUrl).toString();
      out.add(
        OnlineSubtitleItem(
          id: 'os_$id',
          title: title.isNotEmpty ? title : fileName,
          fileName: fileName,
          language: lang,
          format: effectiveFmt,
          source: 'OpenSubtitles',
          downloadUrl: dlUrl,
          downloads: downloads,
          rating: rating,
        ),
      );
    }
    return out;
  }

  /// Parses Assrt v1 `/sub/search` JSON response into [OnlineSubtitleItem]s.
  static List<OnlineSubtitleItem> parseAssrtSearchJson(dynamic decoded) {
    if (decoded is! Map) return const [];
    final subObj = decoded['sub'];
    if (subObj is! Map) return const [];
    final subs = subObj['subs'];
    if (subs is! List) return const [];
    final out = <OnlineSubtitleItem>[];
    for (final raw in subs) {
      if (raw is! Map) continue;
      final m = Map<String, dynamic>.from(raw);
      final id = (m['id'] ?? '').toString().trim();
      final nativeName = (m['native_name'] ?? '').toString().trim();
      final videoName = (m['videoname'] ?? '').toString().trim();
      final title = nativeName.isNotEmpty ? nativeName : videoName;
      if (id.isEmpty || title.isEmpty) continue;
      final subtype = (m['subtype'] ?? 'srt').toString().trim().toLowerCase();
      final fmt = subtype.contains('ass')
          ? 'ass'
          : (subtype.contains('vtt') ? 'vtt' : 'srt');
      String lang = '中文';
      if (m['lang'] is Map) {
        final desc = (m['lang'] as Map)['desc']?.toString().trim() ?? '';
        if (desc.isNotEmpty) lang = desc;
      }
      final directUrl = (m['url'] ?? '').toString().trim();
      out.add(
        OnlineSubtitleItem(
          id: 'assrt_$id',
          title: title,
          fileName: '$title.$fmt',
          language: lang,
          format: fmt,
          source: 'Assrt',
          downloadUrl: directUrl,
          detailUrl: 'https://secure.assrt.net/xml/sub/${id.length >= 3 ? id.substring(0, 3) : id}/$id.xml',
          rating: (m['vote_score'] is num)
              ? (m['vote_score'] as num).toDouble()
              : 0.0,
        ),
      );
    }
    return out;
  }

  /// Parses Assrt web search HTML fallback into [OnlineSubtitleItem]s.
  static List<OnlineSubtitleItem> parseAssrtSearchHtml(String html) {
    if (html.trim().isEmpty) return const [];
    final doc = html_parser.parse(html);
    final out = <OnlineSubtitleItem>[];
    final anchors = doc.querySelectorAll('a.introtitle[href]');
    for (var i = 0; i < anchors.length && out.length < 15; i++) {
      final a = anchors[i];
      final title = (a.attributes['title'] ?? a.text).trim();
      final href = (a.attributes['href'] ?? '').trim();
      if (title.isEmpty || href.isEmpty) continue;
      final detailUrl = Uri.parse('https://secure.assrt.net/').resolve(href);
      final lower = title.toLowerCase();
      final fmt = lower.contains('ass')
          ? 'ass'
          : (lower.contains('vtt') ? 'vtt' : 'srt');
      out.add(
        OnlineSubtitleItem(
          id: 'assrt_web_$i',
          title: title,
          fileName: '$title.$fmt',
          language: '中文',
          format: fmt,
          source: 'Assrt',
          detailUrl: detailUrl.toString(),
          headers: const {'Referer': 'https://secure.assrt.net/'},
        ),
      );
    }
    return out;
  }

  /// Parses SubHD web search HTML into [OnlineSubtitleItem]s.
  static List<OnlineSubtitleItem> parseSubHdSearchHtml(String html) {
    if (html.trim().isEmpty) return const [];
    final doc = html_parser.parse(html);
    final out = <OnlineSubtitleItem>[];
    final anchors = doc.querySelectorAll('a[href^="/a/"]');
    final seen = <String>{};
    for (final a in anchors) {
      if (out.length >= 15) break;
      final href = (a.attributes['href'] ?? '').trim();
      final title = (a.attributes['title'] ?? a.text).trim();
      if (href.isEmpty || title.isEmpty || !seen.add(href)) continue;
      final detailUrl = Uri.parse('https://subhd.tv/').resolve(href);
      final lower = title.toLowerCase();
      final fmt = lower.contains('ass')
          ? 'ass'
          : (lower.contains('vtt') ? 'vtt' : 'srt');
      out.add(
        OnlineSubtitleItem(
          id: 'subhd_${href.replaceAll('/', '_')}',
          title: title,
          fileName: '$title.$fmt',
          language: '中文',
          format: fmt,
          source: 'SubHD',
          detailUrl: detailUrl.toString(),
          headers: const {'Referer': 'https://subhd.tv/'},
        ),
      );
    }
    return out;
  }

  /// Transparently unpacks GZIP (`.gz`) or standard ZIP (`.zip`, stored or
  /// DEFLATE) subtitle payloads into raw subtitle bytes and filename.
  static ({Uint8List bytes, String fileName}) unpackSubtitlePayload(
    Uint8List raw, {
    required String fileNameHint,
  }) {
    if (raw.length >= 2 && raw[0] == 0x1F && raw[1] == 0x8B) {
      final decoded = Uint8List.fromList(gzip.decode(raw));
      final strippedName = fileNameHint.toLowerCase().endsWith('.gz')
          ? fileNameHint.substring(0, fileNameHint.length - 3)
          : fileNameHint;
      return (bytes: decoded, fileName: strippedName);
    }
    if (raw.length >= 4 &&
        raw[0] == 0x50 &&
        raw[1] == 0x4B &&
        raw[2] == 0x03 &&
        raw[3] == 0x04) {
      final extracted = extractSubtitleFromZipBytes(raw);
      if (extracted != null) {
        return extracted;
      }
      throw const FormatException('压缩包中未找到可用的字幕文件 (.srt/.ass/.vtt)');
    }
    return (bytes: raw, fileName: fileNameHint);
  }

  /// Pure-Dart ZIP reader supporting stored (method 0) and raw DEFLATE
  /// (method 8) entries. Picks the highest-priority subtitle file inside a ZIP.
  static ({Uint8List bytes, String fileName})? extractSubtitleFromZipBytes(
    Uint8List zipBytes,
  ) {
    final bd = ByteData.sublistView(zipBytes);
    // Find End of Central Directory (EOCD) signature 0x06054b50 from tail.
    var eocdOffset = -1;
    final minSearch = zipBytes.length > 65557 ? zipBytes.length - 65557 : 0;
    for (var i = zipBytes.length - 22; i >= minSearch; i--) {
      if (bd.getUint32(i, Endian.little) == 0x06054b50) {
        eocdOffset = i;
        break;
      }
    }

    final candidates = <({String name, int score, Uint8List bytes})>[];

    if (eocdOffset >= 0) {
      final totalEntries = bd.getUint16(eocdOffset + 10, Endian.little);
      var cdPos = bd.getUint32(eocdOffset + 16, Endian.little);
      for (var i = 0; i < totalEntries && cdPos + 46 <= zipBytes.length; i++) {
        if (bd.getUint32(cdPos, Endian.little) != 0x02014b50) break;
        final method = bd.getUint16(cdPos + 10, Endian.little);
        final compSize = bd.getUint32(cdPos + 20, Endian.little);
        final nameLen = bd.getUint16(cdPos + 28, Endian.little);
        final extraLen = bd.getUint16(cdPos + 30, Endian.little);
        final commentLen = bd.getUint16(cdPos + 32, Endian.little);
        final localHeaderOffset = bd.getUint32(cdPos + 42, Endian.little);

        if (cdPos + 46 + nameLen > zipBytes.length) break;
        final entryName = utf8.decode(
          zipBytes.sublist(cdPos + 46, cdPos + 46 + nameLen),
          allowMalformed: true,
        );
        cdPos += 46 + nameLen + extraLen + commentLen;

        if (entryName.endsWith('/') ||
            entryName.startsWith('__MACOSX/') ||
            !CloudSubtitleMatcher.isSubtitleFileName(entryName)) {
          continue;
        }
        if (localHeaderOffset + 30 > zipBytes.length) continue;
        if (bd.getUint32(localHeaderOffset, Endian.little) != 0x04034b50) {
          continue;
        }
        final lhNameLen = bd.getUint16(localHeaderOffset + 26, Endian.little);
        final lhExtraLen = bd.getUint16(localHeaderOffset + 28, Endian.little);
        final dataStart = localHeaderOffset + 30 + lhNameLen + lhExtraLen;
        final dataEnd = dataStart + compSize;
        if (dataEnd > zipBytes.length || dataEnd < dataStart) continue;

        final compSlice = Uint8List.sublistView(zipBytes, dataStart, dataEnd);
        Uint8List? content;
        try {
          if (method == 0) {
            content = Uint8List.fromList(compSlice);
          } else if (method == 8) {
            content = Uint8List.fromList(ZLibDecoder(raw: true).convert(compSlice));
          }
        } catch (_) {
          continue;
        }
        if (content != null && content.isNotEmpty) {
          final baseName = entryName.split(RegExp(r'[/\\]')).last;
          candidates.add((
            name: baseName,
            score: CloudSubtitleMatcher.subtitlePriorityScore(baseName),
            bytes: content,
          ));
        }
      }
    }

    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => b.score.compareTo(a.score));
    final best = candidates.first;
    return (bytes: best.bytes, fileName: best.name);
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  static int _rankOnlineSubtitle(OnlineSubtitleItem item, String preferredLang) {
    var score = CloudSubtitleMatcher.subtitlePriorityScore(item.fileName);
    final langLower = item.language.toLowerCase();
    final wantZh = !preferredLang.toLowerCase().startsWith('en');
    if (wantZh) {
      if (langLower.contains('chi') ||
          langLower.contains('zh') ||
          langLower.contains('中') ||
          langLower.contains('简') ||
          langLower.contains('双语')) {
        score += 120;
      }
    } else if (langLower.contains('en')) {
      score += 120;
    }
    if (item.downloadUrl.isNotEmpty) {
      score += 60;
    }
    return score;
  }

  static String _extractSupportedExtension(String fileName) {
    final ext = CloudSubtitleMatcher.subtitleExtension(fileName);
    if (ext.isEmpty) return '';
    return CloudSubtitleMatcher.isSubtitleFileName(fileName) ? ext : '';
  }

  static String _sniffTextSubtitleExtension(Uint8List bytes) {
    final previewLen = bytes.length > 512 ? 512 : bytes.length;
    final sample = utf8.decode(
      bytes.sublist(0, previewLen),
      allowMalformed: true,
    );
    if (sample.contains('WEBVTT')) return '.vtt';
    if (sample.contains('[Script Info]') || sample.contains('Dialogue:')) {
      return '.ass';
    }
    return '.srt';
  }

  static String _fileNameFromUri(Uri uri) {
    if (uri.pathSegments.isNotEmpty) {
      final last = uri.pathSegments.last.trim();
      if (last.isNotEmpty) return last;
    }
    return 'subtitle.srt';
  }

  static String _fnv1a64(Uint8List data) {
    var hash = 0xcbf29ce484222325;
    final step = data.length > 8192 ? (data.length ~/ 4096) : 1;
    for (var i = 0; i < data.length; i += step) {
      hash ^= data[i];
      hash = (hash * 0x100000001b3) & 0x7FFFFFFFFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }
}
