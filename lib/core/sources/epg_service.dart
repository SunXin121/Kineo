import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../models/live_models.dart';
import '../storage/storage_service.dart';
import '../utils/http_client.dart';

typedef EpgProgramMap = Map<String, List<EpgProgram>>;

/// XMLTV (plain `.xml` and GZIP `.xml.gz`) Electronic Program Guide service
/// with 6-hour RAM + disk caching and normalized/fuzzy Chinese IPTV channel
/// matching.
class EpgService {
  EpgService({
    required this.storage,
    HttpClient? httpClient,
  }) : _http = httpClient ?? HttpClient();

  static const int maxEpgBytes = 48 * 1024 * 1024;
  static const int maxMemoryFeeds = 4;
  static const int memoryTtlMs = 6 * 60 * 60 * 1000;
  static const String defaultIptvUa = 'AptvPlayer/1.4.10';

  final StorageService storage;
  final HttpClient _http;
  final Map<String, ({int fetchedAtMs, EpgProgramMap map})> _memCache = {};
  final Map<String, Future<EpgProgramMap>> _inFlight = {};

  static final RegExp _channelStripSuffixRegex = RegExp(
    r'(超清|高清|标清|蓝光|原画|频道|4k|8k|uhd|fhd|hd|sd|hevc|h265|h264|ipv6|ipv4|\[[^\]]*\]|\([^\)]*\)|（[^）]*）)',
    caseSensitive: false,
  );
  static final RegExp _channelNonWordRegex = RegExp(
    r'[\s\-_·•—–|:/\\+]+',
  );
  static final RegExp _bareAmpRegex = RegExp(
    r'&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[0-9A-Fa-f]+);)',
  );

  /// Normalizes channel names / `tvg-id`s so variants like `"CCTV-1 综合高清"`,
  /// `"CCTV1综合"`, and `"cctv-1"` resolve consistently.
  static String normalizeChannelKey(String raw) {
    final trimmed = raw.trim().toLowerCase();
    if (trimmed.isEmpty) return '';
    final stripped = trimmed
        .replaceAll(_channelStripSuffixRegex, '')
        .replaceAll(_channelNonWordRegex, '');
    return stripped.isNotEmpty
        ? stripped
        : trimmed.replaceAll(_channelNonWordRegex, '');
  }

  /// Decodes raw bytes as GZIP (detected via magic bytes `0x1F 0x8B` or `.gz`
  /// URL suffix) or plain UTF-8 text.
  static String decodeMaybeGzip(Uint8List bytes, {String url = ''}) {
    if (bytes.isEmpty) return '';
    final hasGzipMagic =
        bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B;
    final lowerUrl = url.trim().toLowerCase();
    final isGzUrl = lowerUrl.endsWith('.gz') || lowerUrl.contains('.gz?');

    if (hasGzipMagic || isGzUrl) {
      try {
        final decoded = gzip.decode(bytes);
        return utf8.decode(decoded, allowMalformed: true);
      } catch (e) {
        if (hasGzipMagic) {
          throw FormatException('解压 GZIP EPG 文件失败：$e');
        }
        // Fallback to plain UTF-8 if server served uncompressed XML at a `.gz` URL.
      }
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Parses XMLTV timestamps like `"20261207190000 +0800"` (defaulting to
  /// `+0800` CST when timezone offset is omitted, matching Chinese IPTV feeds).
  static ({String formatted, int epochSec}) parseXmltvTime(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length < 14) {
      return (formatted: trimmed, epochSec: 0);
    }
    final year = int.tryParse(trimmed.substring(0, 4));
    final month = int.tryParse(trimmed.substring(4, 6));
    final day = int.tryParse(trimmed.substring(6, 8));
    final hour = int.tryParse(trimmed.substring(8, 10));
    final minute = int.tryParse(trimmed.substring(10, 12));
    final second = int.tryParse(trimmed.substring(12, 14));
    if (year == null ||
        month == null ||
        day == null ||
        hour == null ||
        minute == null ||
        second == null) {
      return (formatted: trimmed, epochSec: 0);
    }

    var offsetSec = 8 * 3600; // Default CST (+0800)
    final tzPart = trimmed.substring(14).trim();
    if (tzPart.length >= 5 &&
        (tzPart.startsWith('+') || tzPart.startsWith('-'))) {
      final sign = tzPart.startsWith('-') ? -1 : 1;
      final tzH = int.tryParse(tzPart.substring(1, 3)) ?? 8;
      final tzM = int.tryParse(tzPart.substring(3, 5)) ?? 0;
      offsetSec = sign * (tzH * 3600 + tzM * 60);
    } else if (tzPart.toUpperCase() == 'Z' || tzPart.toUpperCase() == 'UTC') {
      offsetSec = 0;
    }

    final naiveUtc = DateTime.utc(year, month, day, hour, minute, second);
    final epochSec = (naiveUtc.millisecondsSinceEpoch ~/ 1000) - offsetSec;

    String two(int n) => n.toString().padLeft(2, '0');
    final formatted =
        '${year.toString().padLeft(4, '0')}-${two(month)}-${two(day)} ${two(hour)}:${two(minute)}';
    return (formatted: formatted, epochSec: epochSec);
  }

  /// Parses an XMLTV XML document into a map keyed by normalized channel IDs
  /// and display names.
  static EpgProgramMap parseXmltv(String xmlText) {
    var cleaned = xmlText;
    if (cleaned.startsWith('\uFEFF')) {
      cleaned = cleaned.substring(1);
    }
    final tvStart = cleaned.indexOf('<tv');
    if (tvStart > 0) {
      cleaned = cleaned.substring(tvStart);
    } else {
      final xmlStart = cleaned.indexOf('<?xml');
      if (xmlStart > 0) cleaned = cleaned.substring(xmlStart);
    }
    cleaned = cleaned.trim();
    if (cleaned.isEmpty) return const {};

    XmlDocument? doc;
    try {
      doc = XmlDocument.parse(cleaned);
    } catch (_) {
      try {
        final escaped = cleaned.replaceAll(_bareAmpRegex, '&amp;');
        doc = XmlDocument.parse(escaped);
      } catch (_) {
        return const {};
      }
    }

    final idToNames = <String, List<String>>{};
    for (final chEl in doc.findAllElements('channel')) {
      final cid = (chEl.getAttribute('id') ?? '').trim();
      if (cid.isEmpty) continue;
      final names = idToNames.putIfAbsent(cid, () => <String>[]);
      for (final dn in chEl.findElements('display-name')) {
        final text = dn.innerText.trim();
        if (text.isNotEmpty) names.add(text);
      }
    }

    final programs = <String, List<EpgProgram>>{};
    for (final progEl in doc.findAllElements('programme')) {
      final chAttr = (progEl.getAttribute('channel') ?? '').trim();
      if (chAttr.isEmpty) continue;
      final startRaw = (progEl.getAttribute('start') ?? '').trim();
      final stopRaw =
          (progEl.getAttribute('stop') ?? progEl.getAttribute('end') ?? '')
              .trim();
      final titleEl = progEl.findElements('title').firstOrNull;
      final title = titleEl?.innerText.trim() ?? '';
      if (title.isEmpty) continue;
      final descEl = progEl.findElements('desc').firstOrNull;
      final desc = descEl?.innerText.trim() ?? '';

      final startParsed = parseXmltvTime(startRaw);
      final stopParsed = parseXmltvTime(stopRaw);
      final prog = EpgProgram(
        title: title,
        desc: desc,
        start: startParsed.formatted,
        end: stopParsed.formatted,
        startTs: startParsed.epochSec,
        endTs: stopParsed.epochSec,
      );

      final keys = <String>{};
      void addKey(String raw) {
        final low = raw.trim().toLowerCase();
        if (low.isNotEmpty) keys.add(low);
        final norm = normalizeChannelKey(raw);
        if (norm.isNotEmpty) keys.add(norm);
      }

      addKey(chAttr);
      final mappedNames = idToNames[chAttr];
      if (mappedNames != null) {
        for (final n in mappedNames) {
          addKey(n);
        }
      }

      for (final k in keys) {
        programs.putIfAbsent(k, () => <EpgProgram>[]).add(prog);
      }
    }

    programs.forEach((_, list) {
      list.sort((a, b) => a.startTs.compareTo(b.startTs));
    });
    return programs;
  }

  /// Synchronously queries an already-loaded [EpgProgramMap] for a channel's
  /// schedule (exact `tvg-id` -> normalized `tvg-id` -> exact name ->
  /// normalized name -> substring fuzzy fallback).
  static EpgChannelSchedule queryChannelFromMap(
    EpgProgramMap map, {
    required String channelName,
    String tvgId = '',
    String epgUrl = '',
    DateTime? now,
    String? dateYmd,
  }) {
    final displayChannel =
        channelName.trim().isNotEmpty ? channelName.trim() : tvgId.trim();
    if (map.isEmpty || displayChannel.isEmpty) {
      return EpgChannelSchedule(channel: displayChannel, epgUrl: epgUrl);
    }

    final candidates = <String>[
      tvgId.trim().toLowerCase(),
      normalizeChannelKey(tvgId),
      channelName.trim().toLowerCase(),
      normalizeChannelKey(channelName),
    ];

    List<EpgProgram>? matched;
    for (final key in candidates) {
      if (key.isEmpty) continue;
      final list = map[key];
      if (list != null && list.isNotEmpty) {
        matched = list;
        break;
      }
    }

    // Fuzzy substring fallback (e.g., "CCTV-1 综合" <-> "cctv1").
    if (matched == null) {
      final norm = normalizeChannelKey(channelName);
      if (norm.length >= 3) {
        for (final entry in map.entries) {
          final k = entry.key;
          if (k.length < 3) continue;
          if (k == norm || k.contains(norm) || norm.contains(k)) {
            matched = entry.value;
            break;
          }
        }
      }
    }

    if (matched == null || matched.isEmpty) {
      return EpgChannelSchedule(channel: displayChannel, epgUrl: epgUrl);
    }

    var filtered = List<EpgProgram>.from(matched);
    if (dateYmd != null && dateYmd.trim().isNotEmpty) {
      final clean = dateYmd.replaceAll('-', '').trim();
      if (clean.length == 8) {
        final dashed =
            '${clean.substring(0, 4)}-${clean.substring(4, 6)}-${clean.substring(6, 8)}';
        filtered = filtered
            .where((p) => p.start.startsWith(dashed) || p.start.startsWith(clean))
            .toList();
      }
    }
    filtered.sort((a, b) => a.startTs.compareTo(b.startTs));

    final nowSec = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    int? nowIdx;
    for (var i = 0; i < filtered.length; i++) {
      if (filtered[i].isPlayingAt(nowSec)) {
        nowIdx = i;
        break;
      }
    }

    return EpgChannelSchedule(
      channel: displayChannel,
      epgUrl: epgUrl,
      programs: filtered,
      nowIndex: nowIdx,
    );
  }

  /// Loads and caches an XMLTV / `.xml.gz` EPG feed from [epgUrl] (supporting
  /// both HTTP(S) URLs and local file paths).
  Future<EpgProgramMap> loadFeed(
    String epgUrl, {
    bool forceRefresh = false,
  }) async {
    final trimmed = epgUrl.trim();
    if (trimmed.isEmpty) return const {};

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!forceRefresh) {
      final cached = _memCache[trimmed];
      if (cached != null && (nowMs - cached.fetchedAtMs) < memoryTtlMs) {
        return cached.map;
      }
    }

    if (!forceRefresh && _inFlight.containsKey(trimmed)) {
      return _inFlight[trimmed]!;
    }

    final future = _loadFeedInternal(trimmed, forceRefresh: forceRefresh);
    _inFlight[trimmed] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[trimmed], future)) {
        _inFlight.remove(trimmed);
      }
    }
  }

  Future<EpgProgramMap> _loadFeedInternal(
    String url, {
    required bool forceRefresh,
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    if (!forceRefresh && storage.isInitialized) {
      final diskRaw = await storage.readEpgCacheJson(url);
      if (diskRaw != null && diskRaw.isNotEmpty) {
        try {
          final parsed = _decodeCachedMap(diskRaw);
          if (parsed.isNotEmpty) {
            _putMemCache(url, nowMs, parsed);
            return parsed;
          }
        } catch (_) {
          // Corrupt disk cache: fall through to fresh download.
        }
      }
    }

    final Uint8List bytes;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      bytes = await _http.getBytes(
        url,
        headers: const {'User-Agent': defaultIptvUa},
        receiveTimeout: const Duration(seconds: 25),
        maxBytes: maxEpgBytes,
      );
    } else {
      final file = File(url);
      if (!file.existsSync()) {
        throw FileSystemException('本地 EPG 文件不存在', url);
      }
      final raw = await file.readAsBytes();
      if (raw.length > maxEpgBytes) {
        throw const FormatException('EPG 文件超过 48MB 限制');
      }
      bytes = raw;
    }

    final xmlText = decodeMaybeGzip(bytes, url: url);
    final map = parseXmltv(xmlText);
    _putMemCache(url, nowMs, map);

    if (storage.isInitialized && map.isNotEmpty) {
      try {
        await storage.writeEpgCacheJson(url, _encodeCachedMap(map));
      } catch (_) {
        // Non-fatal disk cache write failure.
      }
    }
    return map;
  }

  Future<EpgChannelSchedule> queryChannel({
    required String epgUrl,
    required String channelName,
    String tvgId = '',
    DateTime? now,
    String? dateYmd,
    bool forceRefresh = false,
  }) async {
    final map = await loadFeed(epgUrl, forceRefresh: forceRefresh);
    return queryChannelFromMap(
      map,
      channelName: channelName,
      tvgId: tvgId,
      epgUrl: epgUrl,
      now: now,
      dateYmd: dateYmd,
    );
  }

  void clearMemoryCache() {
    _memCache.clear();
  }

  void _putMemCache(String url, int nowMs, EpgProgramMap map) {
    while (_memCache.length >= maxMemoryFeeds && !_memCache.containsKey(url)) {
      String? oldestKey;
      var oldestTs = 1 << 62;
      _memCache.forEach((k, v) {
        if (v.fetchedAtMs < oldestTs) {
          oldestTs = v.fetchedAtMs;
          oldestKey = k;
        }
      });
      if (oldestKey == null) break;
      _memCache.remove(oldestKey);
    }
    _memCache[url] = (fetchedAtMs: nowMs, map: map);
  }

  static String _encodeCachedMap(EpgProgramMap map) {
    final raw = <String, dynamic>{};
    map.forEach((k, list) {
      raw[k] = list.map((p) => p.toJson()).toList();
    });
    return jsonEncode(raw);
  }

  static EpgProgramMap _decodeCachedMap(String jsonText) {
    final decoded = jsonDecode(jsonText);
    if (decoded is! Map) return const {};
    final out = <String, List<EpgProgram>>{};
    decoded.forEach((k, v) {
      if (v is List) {
        out[k.toString()] = v
            .whereType<Map>()
            .map((e) => EpgProgram.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    });
    return out;
  }
}
